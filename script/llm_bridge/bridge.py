#!/usr/bin/env python3
"""The host bridge (graph_mem ``script/llm_bridge/``, agent-CLI train PR3): a small HTTP server on
127.0.0.1 that takes a masked prompt from graph_mem, runs one agent CLI through ``agent_cli.run_cli``
and returns the raw answer with a failure class.

    python3 bridge.py init-token            # writes $AGENT_CLI_STATE/bridge.token (0600), prints its path
    python3 bridge.py serve [--port 8765]   # 127.0.0.1 only

    python3 bridge.py check --profile devin --models <model>[,<model>]   # would it serve them? exit 0 if so

Every route needs ``X-GM-Bridge-Token``. A profile is served only while its lockdown gate says PASS
for the CLI path and wrapper found now, the CLI's help still lists every lockdown flag (the feature
lock: an auto-updated CLI needs no new gate), and not after a run used a tool (tripped). The
bridge never takes a path, flag or URL from a request, never returns stderr, never retries, and
logs one line per request (with the milliseconds it waited for a busy profile) without the prompt, the answer, stderr, the token or any env value.
Python 3.9+ standard library only; the Rails app never loads this file.
"""

from __future__ import annotations

import argparse
import hmac
import json
import os
import secrets
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Dict, Optional, Tuple

import agent_cli

BRIDGE_VERSION = "1.0.0"
LISTEN = "127.0.0.1"
DEFAULT_PORT = 8765
MAX_BODY = 1024 * 1024
ROTATE_BYTES = 1024 * 1024  # hook.log moves to hook.log.1 (one generation) past this
# A request that finds its profile busy waits for the lock at most this long, and only while at least
# RUN_FLOOR_S of its own timeout would be left for the run. The wait comes off the CLI's timeout, so wait
# plus run never exceeds what the app allowed (its read timeout is that timeout plus a margin). Five seconds
# is about what a CLI needs to start and answer a short batch: with less, the run would mostly time out,
# holding the lock for nothing, so the request is refused at once (bridge_busy) and the app falls back.
WAIT_MAX_S = 10
RUN_FLOOR_S = 5
TOKEN_MIN_BYTES = 32
KEYS = {"profile", "model", "prompt", "timeout_s", "task", "run_id"}
TASKS = ("summary", "scan", "judge", "consolidation")
STATUS = {"ok": 200, "bridge_bad_request": 400, "bridge_unauthorized": 401, "bridge_not_found": 404,
          "bridge_method_not_allowed": 405, "prompt_too_long": 413, "bridge_busy": 429, "cli_missing": 503,
          "gate_missing": 503, "gate_failed": 503, "gate_stale": 503, "features_missing": 503, "tripped": 503, "bridge_error": 500}
ROUTES = {"/v1/health": "GET", "/v1/complete": "POST"}


class StartError(RuntimeError):
    """The bridge refuses to start (bad listen address, token file or profile); the message is safe to print."""


def token_path(state: str) -> str:
    """Return ``<state>/bridge.token``."""
    return os.path.join(state, "bridge.token")


def init_token(state: str, force: bool = False) -> str:
    """Write a new random token (0600) and return its path; refuse to overwrite one unless ``force``."""
    path = token_path(state)
    if os.path.lexists(path) and not force:
        raise StartError("%s exists (pass --force to replace it)" % path)
    fresh = path + ".new"
    if os.path.lexists(fresh):
        os.remove(fresh)
    handle = os.open(fresh, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    with os.fdopen(handle, "w", encoding="utf-8") as out:
        out.write(secrets.token_urlsafe(32) + "\n")
    os.replace(fresh, path)
    return path


def load_token(state: str) -> str:
    """Return the token, or raise StartError unless the file is the user's own regular 0600 file of 32+ bytes."""
    token = agent_cli.read_private_file(token_path(state))
    if token is None or len(token.encode("utf-8")) < TOKEN_MIN_BYTES:
        raise StartError("%s must exist, be a regular file you own, mode 0600, with at least %d bytes (bridge.py init-token)"
                         % (token_path(state), TOKEN_MIN_BYTES))
    return token


def _private_json(path: str) -> Optional[dict]:
    text = agent_cli.read_private_file(path)
    try:
        doc = json.loads(text) if text else None
    except ValueError:
        return None
    return doc if isinstance(doc, dict) else None


def gate_record(state: str, name: str) -> Optional[dict]:
    """The profile's ``gates/<name>.json`` (only if it is the user's 0600 file)."""
    return _private_json(os.path.join(state, "gates", name + ".json"))


def gate_check(state: str, profile: agent_cli.Profile, model: Optional[str] = None) -> Tuple[Optional[str], dict]:
    """``(failure class or None, what was found)``. The gate record must be a PASS for the CLI path found now (the
    launcher on PATH, or ``AGENT_CLI_<NAME>_PATH``), this wrapper digest and this runs dir (the parents the gate
    checked), else ``gate_stale``. The feature lock (2026-12-03) replaced the version and realpath comparison: a CLI
    that updated itself is served while its help still lists every lockdown flag (``features_missing`` otherwise),
    so the build that passed (``cli_version``, ``cli_realpath``) is only reported. Then the model must be one the
    gate tested (``gate_missing``). ``passed_on`` is never compared to anything."""
    found = agent_cli.resolve_cli(profile)
    info = {"cli_ok": bool(found), "cli_realpath": found[1] if found else None, "cli_version": None, "missing_flags": []}
    if not found:
        return "cli_missing", info
    info["cli_version"] = agent_cli.cli_version(profile, found)
    record = gate_record(state, profile.name)
    if record is None:
        return "gate_missing", info
    if record.get("result") != "PASS":
        return "gate_failed", info
    current = (found[0], agent_cli.wrapper_digest(profile), agent_cli.runs_dir(state))
    if current != tuple(record.get(key) for key in ("cli_path", "wrapper_digest", "runs_dir")):
        return "gate_stale", info
    info["missing_flags"] = agent_cli.missing_flags(profile, found)
    if info["missing_flags"]:
        return "features_missing", info
    if model is not None and model not in (record.get("models") or []):
        return "gate_missing", info
    return None, info


def offline_check(state: str, profile: agent_cli.Profile, models) -> dict:
    """``bridge.py check``: whether the bridge would serve each model now (no server, no model call)."""
    tripped = os.path.lexists(os.path.join(state, "tripped", profile.name + ".json"))
    problems = {model: gate_check(state, profile, model)[0] for model in models} if models else {}
    problem, info = gate_check(state, profile)
    reason = "tripped" if tripped else problem or next((p for p in problems.values() if p), None)
    record = gate_record(state, profile.name) or {}
    return dict(info, profile=profile.name, ok=reason is None, reason=reason, models=problems,
                gate_cli_version=record.get("cli_version"))


class Bridge:
    """The bridge's state: the token, the validated profiles, a lock per profile (one run at a time, and at most
    one request waiting for it)."""

    def __init__(self, token: str, state: str, profiles: Dict[str, agent_cli.Profile], log=None):
        self.token, self.state, self.profiles = token, state, profiles
        self.locks = {name: threading.Lock() for name in profiles}
        self.waiting = {name: False for name in profiles}
        self.waiting_guard = threading.Lock()
        self.log_stream = log or sys.stderr

    def authorized(self, header: Optional[str]) -> bool:
        """Compare the request's token in constant time."""
        return bool(header) and hmac.compare_digest(header.encode("utf-8"), self.token.encode("utf-8"))

    def gate_record(self, name: str) -> Optional[dict]:
        """The profile's ``gates/<name>.json`` (only if it is the user's 0600 file)."""
        return gate_record(self.state, name)

    def tripped(self, name: str) -> bool:
        """Whether ``tripped/<name>.json`` exists (a run used a tool; cleared by a lockdown PASS)."""
        return os.path.lexists(os.path.join(self.state, "tripped", name + ".json"))

    def trip(self, name: str, run_id: str):
        """Record a tool-use run (run id and class only, no content)."""
        folder = os.path.join(self.state, "tripped")
        os.makedirs(folder, mode=0o700, exist_ok=True)
        path = os.path.join(folder, name + ".json")
        handle = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0), 0o600)
        with os.fdopen(handle, "w", encoding="utf-8") as out:
            json.dump({"profile": name, "run_id": run_id, "failure_class": "cli_tool_use"}, out)

    def gate_check(self, name: str, model: Optional[str] = None) -> Tuple[Optional[str], dict]:
        """``(failure class or None, what was found)``: see the module's ``gate_check``."""
        return gate_check(self.state, self.profiles[name], model)

    def health(self) -> dict:
        """``GET /v1/health``: per profile, the CLI found, its gate record and whether it can serve."""
        profiles = {}
        for name in self.profiles:
            problem, info = self.gate_check(name)
            record = self.gate_record(name)
            gate = {key: record.get(key) for key in ("result", "cli_version", "wrapper_digest", "models", "passed_on")} if record else None
            tripped = self.tripped(name)
            reason = "tripped" if tripped else problem
            profiles[name] = dict(info, gate=gate, gate_ok=problem is None, tripped=tripped, reason=reason)
        return {"bridge_version": BRIDGE_VERSION, "profiles": profiles}

    def validate(self, body: bytes) -> Optional[dict]:
        """The request as a dict if it has exactly the allowed keys with allowed values, else None."""
        try:
            request = json.loads(body.decode("utf-8"))
        except (UnicodeDecodeError, ValueError, RecursionError):  # RecursionError: very deep nesting
            return None
        if not isinstance(request, dict) or set(request) != KEYS:
            return None
        profile = self.profiles.get(request["profile"]) if isinstance(request["profile"], str) else None
        model, timeout = request["model"], request["timeout_s"]
        checks = [
            profile is not None,
            isinstance(model, str) and not model.startswith("-") and bool(profile and profile.model_re.fullmatch(model)),
            isinstance(request["prompt"], str) and request["prompt"] != "" and _plain_text(request["prompt"]),
            isinstance(timeout, int) and not isinstance(timeout, bool) and 1 <= timeout <= 600,
            request["task"] in TASKS,
            isinstance(request["run_id"], str) and _is_uuid(request["run_id"]),
        ]
        return request if all(checks) else None

    def acquire(self, name: str, timeout_s: int) -> Tuple[bool, int]:
        """Take the profile's lock: ``(got it, milliseconds waited)``. A free lock is taken at once. A busy one
        is waited for, at most WAIT_MAX_S and never so long that less than RUN_FLOOR_S of ``timeout_s`` is left,
        and by one request at a time: a second waiter, or a request with no time to spare, is refused at once."""
        lock = self.locks[name]
        if lock.acquire(blocking=False):
            return True, 0
        bound = min(WAIT_MAX_S, timeout_s - RUN_FLOOR_S)
        if bound <= 0:
            return False, 0
        with self.waiting_guard:
            if self.waiting[name]:
                return False, 0
            self.waiting[name] = True
        started = time.monotonic()
        try:
            got = lock.acquire(timeout=bound)
        finally:
            with self.waiting_guard:
                self.waiting[name] = False
        return got, int((time.monotonic() - started) * 1000)

    def complete(self, request: dict) -> Tuple[str, dict]:
        """Run one validated request under its profile's lock: ``(class, response body)``. The body also has
        ``wait_ms`` (an int: the time waited for the lock), which the log line takes and the response never
        carries. The CLI's timeout is the request's, less the wait."""
        name = request["profile"]
        got, wait_ms = self.acquire(name, request["timeout_s"])
        if not got:
            return "bridge_busy", {"wait_ms": wait_ms}
        try:
            run_timeout = int(request["timeout_s"] - wait_ms / 1000.0)
            if wait_ms and run_timeout < RUN_FLOOR_S:  # the lock came too late for a useful run
                return "bridge_busy", {"wait_ms": wait_ms}
            self.rotate_hook_log(name)
            if self.tripped(name):
                return "tripped", {"wait_ms": wait_ms}
            problem, info = self.gate_check(name, request["model"])
            if problem:
                return problem, {"cli_version": info["cli_version"], "wait_ms": wait_ms}
            result, _raw = agent_cli.run_cli(self.profiles[name], request["prompt"], request["model"],
                                             run_timeout, request["run_id"])
            if result["failure_class"] == "cli_tool_use":
                self.trip(name, request["run_id"])
            return result["failure_class"] or "ok", dict(result, cli_version=info["cli_version"], wait_ms=wait_ms)
        finally:
            self.locks[name].release()

    def rotate_hook_log(self, held: str) -> bool:
        """Move ``hook.log`` past ROTATE_BYTES to ``hook.log.1`` (one generation, 0600), only when every other
        profile's lock is free too, so no bridge run is reading it. A run outside the bridge (the gate) that
        sees it move fails closed (``tool_trace.hook_lines``). True when it rotated."""
        path = os.path.join(self.state, "hook.log")
        try:
            if os.lstat(path).st_size <= ROTATE_BYTES:
                return False
        except OSError:
            return False
        taken = []
        try:
            for other, lock in self.locks.items():
                if other != held:
                    if not lock.acquire(blocking=False):
                        return False
                    taken.append(lock)
            os.replace(path, path + ".1")
            os.chmod(path + ".1", 0o600)
            return True
        except OSError:
            return False
        finally:
            for lock in taken:
                lock.release()

    def log(self, fields: dict):
        """One line per request (validated fields only; never the prompt, answer, stderr, token or env)."""
        self.log_stream.write("[llm_bridge] %s\n" % json.dumps(fields, sort_keys=False))
        self.log_stream.flush()


def _plain_text(value: str) -> bool:
    """Encodable as UTF-8 (no lone surrogate) and without NUL (which can't go into argv)."""
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        return False
    return "\x00" not in value


def _is_uuid(value: str) -> bool:
    try:
        return str(uuid.UUID(value)) == value.lower()
    except ValueError:
        return False


def response_body(cls: str, extra: dict) -> dict:
    """The response shape for every request: ``ok, text, failure_class, model_used, cli_version, latency_ms``."""
    body = {"ok": cls == "ok", "text": None, "failure_class": None if cls == "ok" else cls, "model_used": None,
            "cli_version": None, "latency_ms": None}
    body.update({key: value for key, value in extra.items() if key in body})
    return body


class Handler(BaseHTTPRequestHandler):
    """Routes, the token check, the body limit and the log line; the work is in Bridge."""

    server_version = "graph_mem-llm-bridge"
    sys_version = ""
    protocol_version = "HTTP/1.1"
    timeout = 30

    def log_message(self, format, *args):  # noqa: A002 (the base class's name); the default access log is off
        pass

    def _send(self, status: int, payload: dict):
        data = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def _route(self, method: str):
        started = time.monotonic()
        bridge = self.server.bridge
        fields = {"run_id": None, "profile": None, "model": None, "task": None, "prompt_bytes": None, "wait_ms": None}
        if not bridge.authorized(self.headers.get("X-GM-Bridge-Token")):
            cls, payload = "bridge_unauthorized", response_body("bridge_unauthorized", {})
        elif self.path not in ROUTES:
            cls, payload = "bridge_not_found", response_body("bridge_not_found", {})
        elif ROUTES[self.path] != method:
            cls, payload = "bridge_method_not_allowed", response_body("bridge_method_not_allowed", {})
        elif self.path == "/v1/health":
            cls, payload = "ok", bridge.health()
        else:
            cls, payload = self._complete(bridge, fields)
        status = STATUS.get(cls, 200)
        if payload.get("latency_ms", 0) is None:
            payload["latency_ms"] = round((time.monotonic() - started) * 1000, 1)
        if status >= 400 and status != 413:
            self.close_connection = True
        # Logged before the answer goes out, so the line exists once the client has it (or hangs up).
        bridge.log(dict(fields, status=status, failure_class=None if cls == "ok" else cls,
                        latency_ms=round((time.monotonic() - started) * 1000, 1)))
        self._send(status, payload)

    def _complete(self, bridge: Bridge, fields: dict):
        content_type = (self.headers.get("Content-Type") or "").split(";")[0].strip().lower()
        length = self.headers.get("Content-Length")
        if content_type != "application/json" or length is None or not length.isdigit():
            return "bridge_bad_request", response_body("bridge_bad_request", {})
        if int(length) > MAX_BODY:  # not read past the limit
            self.close_connection = True
            return "prompt_too_long", response_body("prompt_too_long", {})
        request = bridge.validate(self.rfile.read(int(length)))
        if request is None:
            return "bridge_bad_request", response_body("bridge_bad_request", {})
        fields.update({key: request[key] for key in ("run_id", "profile", "model", "task")},
                      prompt_bytes=len(request["prompt"].encode("utf-8")))
        try:
            cls, extra = bridge.complete(request)
        except Exception:  # noqa: BLE001: never a traceback, an exception text or a path in the answer or the log
            cls, extra = "bridge_error", {}
        wait_ms = extra.get("wait_ms")
        fields["wait_ms"] = wait_ms if isinstance(wait_ms, int) and not isinstance(wait_ms, bool) else None
        return cls, response_body(cls, dict(extra, model_used=extra.get("model_used", request["model"])))

    def do_GET(self):  # noqa: N802 (http.server's naming)
        """Serve GET."""
        self._route("GET")

    def do_POST(self):  # noqa: N802
        """Serve POST."""
        self._route("POST")

    def do_PUT(self):  # noqa: N802
        """Refuse PUT (after the token check)."""
        self._route("PUT")

    def do_DELETE(self):  # noqa: N802
        """Refuse DELETE (after the token check)."""
        self._route("DELETE")

    def do_PATCH(self):  # noqa: N802
        """Refuse PATCH (after the token check)."""
        self._route("PATCH")

    def do_OPTIONS(self):  # noqa: N802
        """Refuse OPTIONS: no CORS headers, so a browser page can't send the token header."""
        self._route("OPTIONS")


class BridgeServer(ThreadingHTTPServer):
    """ThreadingHTTPServer whose error report is one fixed line (the default prints a traceback)."""

    daemon_threads = True

    def handle_error(self, request, client_address):
        """Log that a connection failed, nothing about it."""
        self.bridge.log({"status": None, "failure_class": "bridge_error"})


def make_server(listen: str = LISTEN, port: int = DEFAULT_PORT, log=None) -> BridgeServer:
    """Build the server after every start check (listen address, token file, profiles); raise StartError."""
    if listen != LISTEN:
        raise StartError("the bridge listens on %s only" % LISTEN)
    if not isinstance(port, int) or not 0 <= port <= 65535:
        raise StartError("bad port")
    try:
        state = agent_cli.state_dir()
        agent_cli.runs_dir(state)
    except agent_cli.UnsafeDir as error:
        raise StartError(str(error)) from None
    token = load_token(state)
    try:
        profiles = {name: agent_cli.load_profile(name) for name in agent_cli.shipped_profiles()}
    except agent_cli.ProfileError as error:
        raise StartError("profile: %s" % error) from None
    server = BridgeServer((LISTEN, port), Handler)
    server.bridge = Bridge(token, state, profiles, log)
    return server


def main(argv=None) -> int:
    """Command line: ``serve [--listen 127.0.0.1] [--port 8765]``, ``init-token [--force]`` and
    ``check --profile <name> [--models a,b]``."""
    parser = argparse.ArgumentParser(prog="bridge.py", description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve", help="serve /v1/health and /v1/complete on 127.0.0.1")
    serve.add_argument("--listen", default=LISTEN)
    serve.add_argument("--port", type=int, default=DEFAULT_PORT)
    init = commands.add_parser("init-token", help="write a new bridge token (0600) and print its path")
    init.add_argument("--force", action="store_true")
    check = commands.add_parser("check", help="say whether the bridge would serve a profile's models now (exit 0 if so)")
    check.add_argument("--profile", required=True)
    check.add_argument("--models", default="")
    args = parser.parse_args(argv)
    try:
        if args.command == "init-token":
            print(init_token(agent_cli.state_dir(), args.force))
            return 0
        if args.command == "check":
            report = offline_check(agent_cli.state_dir(), agent_cli.load_profile(args.profile),
                                   [model for model in args.models.split(",") if model])
            print(json.dumps(report, indent=2))
            return 0 if report["ok"] else 1
        server = make_server(args.listen, args.port)
    except (StartError, agent_cli.ProfileError, agent_cli.UnsafeDir) as error:
        print("bridge: %s" % error, file=sys.stderr)
        return 2
    print("bridge: listening on %s:%d" % server.server_address[:2], file=sys.stderr)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
