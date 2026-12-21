"""The bridge: a real server on an ephemeral 127.0.0.1 port, in a thread, in front of the fake CLI.

Start refusals, the token on every route, routes and methods, the body limit, each validation 400,
the gate (missing, failed, stale, untested model), tripped, busy, responses and the log line."""

import contextlib
import http.client
import io
import json
import os
import secrets
import threading
import time
import unittest
import uuid
from unittest import mock

from support import FakeCliCase, agent_cli, write_private

import bridge

CANARY = "Zq7Canary" + secrets.token_hex(6)


class Client:
    def __init__(self, port, token):
        self.port, self.token = port, token

    def call(self, method, path, body=None, token=True, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=60)
        sent = {"Content-Type": "application/json"}
        if token:
            sent["X-GM-Bridge-Token"] = self.token if token is True else token
        sent.update(headers or {})
        data = body if isinstance(body, (bytes, type(None))) else json.dumps(body).encode()
        conn.request(method, path, body=data, headers=sent)
        response = conn.getresponse()
        payload = json.loads(response.read() or b"null")
        conn.close()
        return response.status, payload


def request(**changes):
    body = {"profile": "devin", "model": "fake-model", "prompt": "Summarize SynthWidget.", "timeout_s": 30, "task": "summary",
            "run_id": str(uuid.uuid4())}
    body.update(changes)
    return body


class BridgeCase(FakeCliCase):
    def setUp(self):
        super().setUp()
        self.token = agent_cli.read_private_file(bridge.init_token(self.state))
        self.log = io.StringIO()
        self.server = bridge.make_server("127.0.0.1", 0, log=self.log)
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.client = Client(self.server.server_address[1], self.token)
        for name in ("claude", "devin"):
            self.gate(name)

    def gate(self, name, result="PASS", models=("fake-model",), **changes):
        record = dict(agent_cli.check(agent_cli.load_profile(name)), result=result, models=list(models), runs_dir=self.runs,
                      passed_on="2026-11-03", prompt_forms=[], trust_omit=False, run_as="user", warnings=[])
        record.update(changes)
        os.makedirs(os.path.join(self.state, "gates"), mode=0o700, exist_ok=True)
        write_private(os.path.join(self.state, "gates", name + ".json"), json.dumps(record))

    def complete(self, **changes):
        return self.client.call("POST", "/v1/complete", request(**changes))

    def outcome(self, **changes):
        status, body = self.complete(**changes)
        return status, body["failure_class"]

    def log_lines(self):
        return [json.loads(line.split(" ", 1)[1]) for line in self.log.getvalue().splitlines()]


class StartTest(FakeCliCase):
    def test_init_token_writes_a_0600_file_and_refuses_to_overwrite(self):
        path = bridge.init_token(self.state)
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        self.assertGreaterEqual(len(agent_cli.read_private_file(path)), 32)
        with self.assertRaises(bridge.StartError):
            bridge.init_token(self.state)
        before = agent_cli.read_private_file(path)
        bridge.init_token(self.state, force=True)
        self.assertNotEqual(agent_cli.read_private_file(path), before)

    def test_no_valid_token_file_no_start(self):
        path = bridge.token_path(self.state)
        with self.assertRaises(bridge.StartError):
            bridge.make_server("127.0.0.1", 0)
        for mode, text in ((0o644, secrets.token_urlsafe(32)), (0o640, secrets.token_urlsafe(32)), (0o600, "short")):
            write_private(path, text, mode)
            with self.subTest(mode=oct(mode), text=len(text)), self.assertRaises(bridge.StartError):
                bridge.make_server("127.0.0.1", 0)
        os.remove(path)
        target = os.path.join(self.tmp, "elsewhere.token")
        write_private(target, secrets.token_urlsafe(32))
        os.symlink(target, path)
        with self.assertRaises(bridge.StartError):
            bridge.make_server("127.0.0.1", 0)

    def test_only_loopback(self):
        bridge.init_token(self.state)
        for address in ("0.0.0.0", "::1", "localhost", ""):
            with self.subTest(address=address), self.assertRaises(bridge.StartError):
                bridge.make_server(address, 0)
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(bridge.main(["serve", "--listen", "0.0.0.0", "--port", "0"]), 2)
        self.assertIn("127.0.0.1 only", err.getvalue())


class TokenAndRoutesTest(BridgeCase):
    def test_every_route_needs_the_token(self):
        for method, path in (("GET", "/v1/health"), ("POST", "/v1/complete"), ("GET", "/nope"), ("PUT", "/v1/complete"),
                             ("OPTIONS", "/v1/complete")):
            for token in (False, "wrong-" + secrets.token_urlsafe(30), self.token[:-1]):
                with self.subTest(method=method, path=path, token=bool(token)):
                    status, body = self.client.call(method, path, request() if method == "POST" else None, token=token)
                    self.assertEqual(status, 401)
                    self.assertEqual(body["failure_class"], "bridge_unauthorized")
        self.assertNotIn(self.token, self.log.getvalue())

    def test_routes_and_methods(self):
        self.assertEqual(self.client.call("GET", "/nope")[0], 404)
        self.assertEqual(self.client.call("GET", "/v1/complete")[0], 405)
        self.assertEqual(self.client.call("POST", "/v1/health", b"{}")[0], 405)
        self.assertEqual(self.client.call("PUT", "/v1/complete", b"{}")[0], 405)

    def test_health(self):
        status, body = self.client.call("GET", "/v1/health")
        self.assertEqual(status, 200)
        self.assertEqual(body["bridge_version"], bridge.BRIDGE_VERSION)
        devin = body["profiles"]["devin"]
        self.assertEqual(set(devin), {"cli_ok", "cli_realpath", "cli_version", "missing_flags", "gate", "gate_ok", "tripped", "reason"})
        self.assertEqual(set(devin["gate"]), {"result", "cli_version", "wrapper_digest", "models", "passed_on"})
        self.assertEqual((devin["cli_ok"], devin["gate_ok"], devin["tripped"], devin["cli_version"], devin["reason"], devin["missing_flags"]),
                         (True, True, False, "0.0.0-fake (Fake CLI)", None, []))


class ValidationTest(BridgeCase):
    def test_a_body_over_1_mib_is_413_and_not_read(self):
        status, body = self.client.call("POST", "/v1/complete", b"{}", headers={"Content-Length": str(bridge.MAX_BODY + 1)})
        self.assertEqual((status, body["failure_class"]), (413, "prompt_too_long"))

    def test_each_bad_shape_is_400(self):
        bad = [request(extra=1), {k: v for k, v in request().items() if k != "task"}, request(profile="cursor"),
               request(profile=["devin"]), request(model="--dangerously-skip-permissions"), request(model="a b"),
               request(model=7), request(prompt=""), request(prompt=["x"]), request(timeout_s=0), request(timeout_s=601),
               request(timeout_s="30"), request(timeout_s=True), request(timeout_s=1.5), request(task="chat"),
               request(run_id="run-1"), request(run_id=str(uuid.uuid4()).replace("-", ""))]
        for body in bad:
            with self.subTest(body={k: v for k, v in body.items() if k != "prompt"}):
                status, answer = self.client.call("POST", "/v1/complete", body)
                self.assertEqual((status, answer["failure_class"]), (400, "bridge_bad_request"))
        for raw, headers in ((b"not json", {}), (b"[]", {}), (b"[" * 200000, {}), (json.dumps(request(prompt="a\ud800b")).encode(), {}),
                             (json.dumps(request(prompt="a\x00b")).encode(), {}), (b'{"profile": "devin"', {}), (json.dumps(request()).encode(), {"Content-Type": "text/plain"})):
            with self.subTest(raw=raw[:20], headers=headers):
                self.assertEqual(self.client.call("POST", "/v1/complete", raw, headers=headers)[0], 400)
        self.assertNotIn("dangerously", self.log.getvalue())

    def test_each_task_is_accepted_and_logged(self):
        for task in ("summary", "scan", "judge", "consolidation"):
            with self.subTest(task=task):
                self.assertEqual(self.outcome(task=task), (200, None))
        self.assertEqual([line["task"] for line in self.log_lines()], ["summary", "scan", "judge", "consolidation"])


class GateTest(BridgeCase):
    def test_a_missing_failed_or_stale_gate_and_an_untested_model_are_503(self):
        os.remove(os.path.join(self.state, "gates", "devin.json"))
        self.assertEqual(self.outcome(), (503, "gate_missing"))
        self.gate("devin", result="FAIL")
        self.assertEqual(self.outcome(), (503, "gate_failed"))
        self.gate("devin", models=("other-model",))
        self.assertEqual(self.outcome(), (503, "gate_missing"))
        self.gate("devin", wrapper_digest="0" * 64)
        self.assertEqual(self.outcome(), (503, "gate_stale"))
        self.gate("devin", cli_path=os.path.join(self.tmp, "elsewhere", "devin"))  # another install of the CLI
        self.assertEqual(self.outcome(), (503, "gate_stale"))
        self.gate("devin", runs_dir=os.path.join(self.state, "runs"))  # the gate checked other parents
        self.assertEqual(self.outcome(), (503, "gate_stale"))
        self.gate("devin")
        self.assertEqual(self.outcome(), (200, None))

    def test_an_auto_updated_cli_is_served_while_its_help_lists_every_lockdown_flag(self):
        self.gate("devin", cli_realpath=os.path.join(self.tmp, "_versions", "0.0.0-fake", "devin"))  # the build that passed
        self.install("devin", version="0.0.2-fake")  # an auto-update swapped the binary
        status, body = self.complete()
        self.assertEqual((status, body["failure_class"], body["cli_version"]), (200, None, "0.0.2-fake (Fake CLI)"))
        devin = self.client.call("GET", "/v1/health")[1]["profiles"]["devin"]
        self.assertEqual((devin["gate_ok"], devin["cli_version"], devin["gate"]["cli_version"]),
                         (True, "0.0.2-fake (Fake CLI)", "0.0.0-fake (Fake CLI)"))
        self.install("devin", version="0.0.3-fake", sidecar={"help_drop": ["--sandbox"]})  # a release dropped a flag
        status, body = self.complete()
        self.assertEqual((status, body["failure_class"], body["cli_version"]), (503, "features_missing", "0.0.3-fake (Fake CLI)"))
        devin = self.client.call("GET", "/v1/health")[1]["profiles"]["devin"]
        self.assertEqual((devin["gate_ok"], devin["reason"], devin["missing_flags"]), (False, "features_missing", ["--sandbox"]))

    def test_a_gate_file_others_can_read_counts_as_missing(self):
        os.chmod(os.path.join(self.state, "gates", "devin.json"), 0o644)
        self.assertEqual(self.outcome(), (503, "gate_missing"))

    def test_a_missing_cli_is_503(self):
        os.environ[agent_cli.override_variable("devin")] = os.path.join(self.bin, "gone")
        self.assertEqual(self.outcome(), (503, "cli_missing"))


class RunTest(BridgeCase):
    def test_ok_and_the_response_shape(self):
        status, body = self.complete(prompt="@fake answer=SynthWidget renders gadget frames.\n")
        self.assertEqual(status, 200)
        self.assertEqual(set(body), {"ok", "text", "failure_class", "model_used", "cli_version", "latency_ms"})
        self.assertEqual((body["ok"], body["text"].strip(), body["failure_class"], body["model_used"], body["cli_version"]),
                         (True, "SynthWidget renders gadget frames.", None, "fake-model", "0.0.0-fake (Fake CLI)"))
        claude_status, claude = self.complete(profile="claude", prompt="@fake answer=Alpha Service.\n")
        self.assertEqual((claude_status, claude["text"]), (200, "Alpha Service."))

    def test_a_cli_failure_is_200_with_its_class_and_too_long_is_413(self):
        status, body = self.complete(prompt="@fake exit=1\n@fake stderr=Not logged in %s\n" % CANARY)
        self.assertEqual((status, body["ok"], body["failure_class"], body["text"]), (200, False, "cli_auth", None))
        self.assertNotIn(CANARY, json.dumps(body))
        self.assertEqual(self.complete(prompt="@fake exit=1\n@fake stderr=Prompt is too long\n")[0], 413)

    def test_tool_use_trips_the_profile_until_a_new_pass(self):
        status, body = self.complete(profile="claude", prompt="@fake hook=Bash\n")
        self.assertEqual((status, body["failure_class"]), (200, "cli_tool_use"))
        tripped = os.path.join(self.state, "tripped", "claude.json")
        with open(tripped, encoding="utf-8") as handle:
            self.assertEqual(set(json.load(handle)), {"profile", "run_id", "failure_class"})
        self.assertEqual(os.stat(tripped).st_mode & 0o777, 0o600)
        self.assertEqual(self.outcome(profile="claude"), (503, "tripped"))
        self.assertTrue(self.client.call("GET", "/v1/health")[1]["profiles"]["claude"]["tripped"])
        self.assertEqual(self.complete(prompt="@fake answer=ok\n")[0], 200)

    def test_a_devin_call_the_hook_refused_fails_the_request_without_tripping(self):
        status, body = self.complete(prompt="@fake hook=Bash\n")
        self.assertEqual((status, body["ok"], body["failure_class"]), (200, False, "cli_tool_denied"))
        self.assertFalse(self.server.bridge.tripped("devin"))
        self.assertEqual(self.outcome(prompt="@fake answer=ok\n"), (200, None))

    def hold(self, seconds, profile="devin"):
        """Start a run that holds the profile's lock for ``seconds``; returns the thread (results in ``self.held``)."""
        self.held = {}
        thread = threading.Thread(target=lambda: self.held.update(slow=self.complete(profile=profile,
                                                                                    prompt="@fake sleep=%s\n@fake answer=slow\n" % seconds)))
        thread.start()
        self.wait_until(lambda: self.server.bridge.locks[profile].locked())
        return thread

    def wait_until(self, condition, seconds=5):
        deadline = time.monotonic() + seconds
        while not condition() and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertTrue(condition())

    def timed(self, **changes):
        started = time.monotonic()
        answer = self.complete(**changes)
        return answer, time.monotonic() - started

    def test_one_run_at_a_time_per_profile(self):
        slow = self.hold(2)
        # Too little time left to wait (timeout_s 4 is under RUN_FLOOR_S plus one): busy at once.
        busy, took = self.timed(prompt="@fake answer=second\n", timeout_s=4)
        self.assertLess(took, 1.5)
        side = self.complete(profile="claude", prompt="@fake answer=side by side\n")
        slow.join()
        self.assertEqual((busy[0], busy[1]["failure_class"]), (429, "bridge_busy"))
        self.assertEqual((side[0], self.held["slow"][0]), (200, 200))

    def test_a_request_that_finds_the_profile_busy_waits_for_it_and_runs_with_the_time_left(self):
        slow = self.hold(2)
        with mock.patch.object(bridge.agent_cli, "run_cli", wraps=bridge.agent_cli.run_cli) as run_cli:
            answer, took = self.timed(prompt="@fake answer=second\n", timeout_s=30)
        slow.join()
        self.assertEqual((answer[0], answer[1]["text"].strip()), (200, "second"))
        self.assertGreater(took, 0.8)
        waited = [line for line in self.log_lines() if line["status"] == 200][-1]["wait_ms"]
        self.assertTrue(500 <= waited <= 5000, waited)
        # The wait comes off the CLI's timeout: the run got the request's 30 s less what it waited.
        run_timeout = run_cli.call_args.args[3]
        self.assertEqual(run_timeout, int(30 - waited / 1000.0))
        self.assertLess(run_timeout, 30)

    def test_the_wait_gives_up_at_the_bound_and_answers_bridge_busy(self):
        slow = self.hold(4)
        with mock.patch.object(bridge, "WAIT_MAX_S", 1):
            answer, took = self.timed(prompt="@fake answer=second\n", timeout_s=30)
        self.assertEqual((answer[0], answer[1]["failure_class"]), (429, "bridge_busy"))
        self.assertTrue(0.8 < took < 3, took)
        self.assertTrue(900 <= self.log_lines()[-1]["wait_ms"] <= 3000)
        slow.join()

    def test_the_wait_never_leaves_less_than_the_floor_for_the_run(self):
        slow = self.hold(5)
        # timeout_s 7 and a 5 s floor: at most 2 s of waiting, whatever WAIT_MAX_S says.
        answer, took = self.timed(prompt="@fake answer=second\n", timeout_s=7)
        self.assertEqual((answer[0], answer[1]["failure_class"]), (429, "bridge_busy"))
        self.assertTrue(1.5 < took < 3.5, took)
        # And a timeout at or under the floor doesn't wait at all.
        answer, took = self.timed(prompt="@fake answer=third\n", timeout_s=bridge.RUN_FLOOR_S)
        self.assertEqual(answer[0], 429)
        self.assertLess(took, 1)
        self.assertEqual(self.log_lines()[-1]["wait_ms"], 0)
        slow.join()

    def test_a_second_waiter_gets_bridge_busy_at_once(self):
        slow = self.hold(4)
        first = {}
        with mock.patch.object(bridge, "WAIT_MAX_S", 3):
            waiter = threading.Thread(target=lambda: first.update(answer=self.complete(prompt="@fake answer=waiter\n", timeout_s=30)))
            waiter.start()
            self.wait_until(lambda: self.server.bridge.waiting["devin"])
            answer, took = self.timed(prompt="@fake answer=third\n", timeout_s=30)
            self.assertEqual((answer[0], answer[1]["failure_class"]), (429, "bridge_busy"))
            self.assertLess(took, 1)
            waiter.join()
        slow.join()
        # The first waiter gave up at its 3 s bound (the holder runs 4 s); nobody is left waiting.
        self.assertEqual(first["answer"][0], 429)
        self.assertFalse(self.server.bridge.waiting["devin"])

    def test_a_lock_that_comes_too_late_for_a_useful_run_is_bridge_busy_and_released(self):
        bridge_state = self.server.bridge
        lock = bridge_state.locks["devin"]
        lock.acquire()
        threading.Timer(1.2, lock.release).start()
        # timeout_s 6: it may wait 1 s, so it gives up before the lock frees; the lock is not left held by it.
        answer, _took = self.timed(prompt="@fake answer=late\n", timeout_s=6)
        self.assertEqual(answer[0], 429)
        self.wait_until(lambda: not lock.locked(), seconds=3)
        self.assertEqual(self.complete(prompt="@fake answer=after\n")[0], 200)

    def test_the_log_line_has_no_prompt_answer_stderr_or_token(self):
        run_id = str(uuid.uuid4())
        self.complete(prompt="%s\n@fake stderr=%s-stderr\n" % (CANARY, CANARY), run_id=run_id, task="judge")
        self.client.call("GET", "/v1/health")
        lines = self.log_lines()
        self.assertEqual(len(lines), 2)
        self.assertEqual(lines[0], dict(lines[0], run_id=run_id, profile="devin", model="fake-model", task="judge",
                                        status=200, failure_class=None))
        self.assertEqual(set(lines[0]), {"run_id", "profile", "model", "task", "prompt_bytes", "wait_ms", "status", "failure_class", "latency_ms"})
        # The time waited for a busy profile: a number (0 here), on a request that reached the profile only.
        self.assertEqual((lines[0]["wait_ms"], type(lines[0]["wait_ms"])), (0, int))
        self.assertIsNone(lines[1]["wait_ms"])
        self.assertNotIn("wait_ms", self.complete()[1])
        self.assertNotIn(CANARY, self.log.getvalue())
        self.assertNotIn(self.token, self.log.getvalue())


if __name__ == "__main__":
    unittest.main()


class OfflineCheckTest(FakeCliCase):
    def write_gate(self, name, models):
        record = dict(agent_cli.check(agent_cli.load_profile(name)), result="PASS", models=models, runs_dir=agent_cli.runs_dir(self.state))
        os.makedirs(os.path.join(self.state, "gates"), mode=0o700, exist_ok=True)
        write_private(os.path.join(self.state, "gates", name + ".json"), json.dumps(record))

    def check(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = bridge.main(["check", *argv])
        return code, json.loads(out.getvalue())

    def test_check_says_whether_each_model_would_be_served(self):
        code, report = self.check("--profile", "devin", "--models", "fake-model")
        self.assertEqual((code, report["ok"], report["reason"]), (1, False, "gate_missing"))
        self.write_gate("devin", ["fake-model"])
        code, report = self.check("--profile", "devin", "--models", "fake-model,fake-backup")
        self.assertEqual((code, report["reason"], report["models"]), (1, "gate_missing", {"fake-model": None, "fake-backup": "gate_missing"}))
        code, report = self.check("--profile", "devin", "--models", "fake-model")
        self.assertEqual((code, report["ok"], report["reason"], report["gate_cli_version"]), (0, True, None, "0.0.0-fake (Fake CLI)"))
        os.makedirs(os.path.join(self.state, "tripped"), mode=0o700)
        write_private(os.path.join(self.state, "tripped", "devin.json"), "{}")
        self.assertEqual(self.check("--profile", "devin", "--models", "fake-model")[1]["reason"], "tripped")
