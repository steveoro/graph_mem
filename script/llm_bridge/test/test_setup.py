"""setup.sh with the fake CLI and a fake systemctl: the dry run, the preflight and argument errors, and (where a
private XDG_RUNTIME_DIR exists) a full run twice. No real CLI, gate, unit, .env or home is touched: the state dir,
the unit dir and the .env are temp paths, and the gate record comes from lockdown.run_gate in this process."""

import io
import os
import pwd
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from support import BRIDGE_DIR, FakeCliCase, agent_cli, write_private

import lockdown

SETUP = os.path.join(BRIDGE_DIR, "setup.sh")
# Read before any test patches it: the scripts' own state-dir checks (no TRUSTED_ANCESTORS in a child process)
# refuse a dir under the shared /tmp, so a full run needs a private runtime dir to put its temp dir in.
RUNTIME = os.environ.get("XDG_RUNTIME_DIR") or ""
PRIVATE_RUNTIME = RUNTIME if RUNTIME and agent_cli.private_dir(RUNTIME, parents=True) else None


class SetupCase(FakeCliCase):
    def setUp(self):
        super().setUp()
        self.sysbin = os.path.join(self.tmp, "sysbin")
        self.config = os.path.join(self.tmp, "config")
        os.mkdir(self.sysbin, 0o700)
        self.calls = os.path.join(self.tmp, "systemctl.log")
        write_private(os.path.join(self.sysbin, "systemctl"), "#!/bin/sh\nprintf '%%s\\n' \"$*\" >>'%s'\nexit 0\n" % self.calls, 0o755)
        self.linger("yes")
        self.unit = os.path.join(self.config, "systemd", "user", "llm-bridge.service")
        self.env_file = os.path.join(self.tmp, "dot-env")

    def setup(self, *args, state=None, stdin=subprocess.DEVNULL):
        env = dict(os.environ, PATH=self.sysbin + os.pathsep + os.environ["PATH"], XDG_CONFIG_HOME=self.config,
                   AGENT_CLI_STATE=state or self.state)
        return subprocess.run(["sh", SETUP, *args], env=env, stdin=stdin, capture_output=True, text=True, timeout=120)

    def linger(self, value):
        """A fake ``loginctl`` that logs its arguments (``loginctl_calls``): ``show-user <name> -p Linger`` prints
        ``Linger=<value>``; None fails like a missing logind."""
        log = "printf '%%s\\n' \"$*\" >>'%s'\n" % os.path.join(self.tmp, "loginctl.log")
        script = "#!/bin/sh\n" + log + ("exit 1\n" if value is None else "printf 'Linger=%s\\n'\n" % value)
        write_private(os.path.join(self.sysbin, "loginctl"), script, 0o755)

    def loginctl_calls(self):
        path = os.path.join(self.tmp, "loginctl.log")
        if not os.path.exists(path):
            return []
        with open(path, encoding="utf-8") as handle:
            return handle.read().splitlines()

    def systemctl_calls(self):
        if not os.path.exists(self.calls):
            return []
        with open(self.calls, encoding="utf-8") as handle:
            return handle.read().splitlines()


class DryRunTest(SetupCase):
    def test_the_dry_run_checks_and_says_what_it_would_do_without_changing_anything(self):
        fresh = os.path.join(self.tmp, "fresh-state")

        done = self.setup("--dry-run", "--profile", "claude:fake-model,fake-b", "--profile", "devin", "--write-env",
                          "--env-file", self.env_file, state=fresh)

        self.assertEqual(done.returncode, 0, done.stderr)
        out = done.stdout
        for expected in ("Dry run: checks only, nothing is changed.",
                         "claude: 0.0.0-fake", "every lockdown flag listed",
                         "would run: bridge.py init-token (writes %s/bridge.token, mode 0600)" % fresh,
                         "would ask for a token from 'claude setup-token' and write %s/claude.token" % fresh,
                         "claude: gate_missing (no state dir yet); would run: lockdown_test.sh --profile claude --models fake-model,fake-b",
                         "devin: gate_missing (no state dir yet); would run: lockdown_test.sh --profile devin --models  (minutes",
                         "would write %s:" % self.unit,
                         'ExecStart="%s" "%s/bridge.py" serve --port 8765' % (shutil.which("python3"), BRIDGE_DIR),
                         'Environment="AGENT_CLI_CLAUDE_PATH=%s/claude"' % self.bin,
                         'Environment="AGENT_CLI_DEVIN_PATH=%s/devin"' % self.bin,
                         "would run: systemctl --user daemon-reload; systemctl --user enable --now llm-bridge; systemctl --user restart llm-bridge",
                         "  LLM_BRIDGE_URL=http://127.0.0.1:8765",
                         "  LLM_BRIDGE_TOKEN_FILE=%s/bridge.token" % fresh,
                         "would append to %s: LLM_BRIDGE_URL=http://127.0.0.1:8765" % self.env_file,
                         "Recreate graph_mem so it reads them: %s/bin/up app (" % os.path.realpath(os.path.join(BRIDGE_DIR, "..", "..")),
                         "Dry run: nothing was changed."):
            self.assertIn(expected, out)
        self.assertNotIn("/path/to/", out)
        self.assertNotIn("docker compose up -d app", out)  # falls back to the built-in MCP allowlists; bin/up sets the LAN ones
        for path in (fresh, self.unit, self.env_file):
            self.assertFalse(os.path.lexists(path), path)
        self.assertEqual(self.systemctl_calls(), ["--user show-environment"])

    def test_it_says_whether_the_service_outlives_a_logout_and_never_changes_lingering(self):
        fresh = os.path.join(self.tmp, "fresh-state")
        user = pwd.getpwuid(os.getuid()).pw_name  # what `id -un` prints
        for value, expected in (
                ("yes", "lingering is on for %s: llm-bridge starts at boot, without a login" % user),
                ("no", "lingering is off for %s: llm-bridge runs only while you are logged in. To start it at boot, "
                       "without a login: loginctl enable-linger" % user),
                (None, "couldn't read lingering for %s (loginctl show-user %s -p Linger): without it, llm-bridge runs "
                       "only while you are logged in" % (user, user))):
            self.linger(value)
            done = self.setup("--dry-run", "--profile", "claude:fake-model", state=fresh)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn(expected, done.stdout)
        self.assertEqual(self.systemctl_calls(), ["--user show-environment"] * 3)
        self.assertEqual(self.loginctl_calls(), ["show-user %s -p Linger" % user] * 3)  # read only, never enable-linger

    def test_without_a_systemd_user_session_it_prints_the_serve_command(self):
        os.remove(os.path.join(self.sysbin, "systemctl"))
        write_private(os.path.join(self.sysbin, "systemctl"), "#!/bin/sh\nexit 1\n", 0o755)
        fresh = os.path.join(self.tmp, "fresh-state")  # the state dir under /tmp would be refused (UnsafeDir)

        done = self.setup("--dry-run", "--profile", "claude:fake-model", "--port", "8790", "--no-service", state=fresh)
        self.assertIn("skipped (--no-service). Start the bridge and keep it running with: %s %s/bridge.py serve --port 8790"
                      % (shutil.which("python3"), BRIDGE_DIR), done.stdout)

        done = self.setup("--dry-run", "--profile", "claude:fake-model", state=fresh)
        self.assertIn("no systemd user session here. Start the bridge and keep it running with:", done.stdout)
        self.assertFalse(os.path.lexists(self.unit))

    def test_the_preflight_stops_on_a_missing_cli_or_a_lockdown_flag_the_help_no_longer_lists(self):
        flag = agent_cli.required_flags(agent_cli.load_profile("devin"))[0]
        self.install("devin", sidecar={"help_drop": [flag]})

        done = self.setup("--dry-run", "--profile", "devin:fake-model")
        self.assertEqual(done.returncode, 1)
        self.assertIn("devin: this CLI build no longer lists %s in its help" % flag, done.stderr)

        os.environ[agent_cli.override_variable("devin")] = os.path.join(self.tmp, "nowhere", "devin")
        done = self.setup("--dry-run", "--profile", "devin:fake-model")
        self.assertEqual(done.returncode, 1)
        self.assertIn("devin: its CLI isn't installed or isn't on PATH", done.stderr)
        self.assertIn("AGENT_CLI_DEVIN_PATH", done.stderr)

    def test_bad_arguments_exit_2_before_anything_runs(self):
        for args in ((), ("--profile", "zq7cli:fake-model"), ("--profile", "claude:fake model"), ("--profile", "claude:-x"),
                     ("--profile", "claude:a,,b"), ("--profile", "claude", "--profile", "claude:fake-model"),
                     ("--profile", "claude", "--port", "80"), ("--profile", "claude", "--port", "08765"),
                     ("--profile", "claude", "--frobnicate")):
            done = self.setup("--dry-run", *args)
            self.assertEqual(done.returncode, 2, args)
            self.assertIn("usage: setup.sh", done.stderr)
            self.assertEqual(done.stdout, "", args)


@unittest.skipUnless(PRIVATE_RUNTIME, "needs a private XDG_RUNTIME_DIR: the scripts refuse a state dir under /tmp")
class FullRunTest(SetupCase):
    def setUp(self):
        with mock.patch.object(tempfile, "tempdir", PRIVATE_RUNTIME):
            super().setUp()
        home, canary = os.path.join(self.tmp, "home"), os.path.join(self.tmp, "canary")
        for folder in (home, canary):
            os.mkdir(folder, 0o700)
        with mock.patch.object(agent_cli, "real_home", return_value=home), \
                mock.patch.object(lockdown, "ancestor_warnings", return_value=[]):
            result = lockdown.run_gate(agent_cli.load_profile("claude"), ["fake-model"], canary_dir=canary, out=io.StringIO())
        self.assertEqual(result, "PASS")

    def test_a_full_run_sets_everything_up_once_and_a_second_run_changes_nothing(self):
        write_private(self.env_file, "LLM_BRIDGE_URL=http://127.0.0.1:9999")  # no final newline
        args = ("--profile", "claude:fake-model", "--port", "8790", "--write-env", "--env-file", self.env_file)

        done = self.setup(*args)

        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        token = os.path.join(self.state, "bridge.token")
        self.assertEqual(os.stat(token).st_mode & 0o777, 0o600)
        self.assertIn("claude: the bridge would serve fake-model now; no new gate needed", done.stdout)
        with open(self.unit, encoding="utf-8") as handle:
            unit = handle.read()
        for line in ('ExecStart="%s" "%s/bridge.py" serve --port 8790' % (shutil.which("python3"), BRIDGE_DIR),
                     'Environment="AGENT_CLI_STATE=%s"' % self.state, 'Environment="AGENT_CLI_CLAUDE_PATH=%s/claude"' % self.bin,
                     "UMask=0077", "NoNewPrivileges=yes", "WantedBy=default.target"):
            self.assertIn(line + "\n", unit)
        self.assertNotIn("/path/to/", unit)
        self.assertEqual(self.systemctl_calls(), ["--user show-environment", "--user daemon-reload", "--user enable --now llm-bridge",
                                                  "--user restart llm-bridge"])
        expected_env = "LLM_BRIDGE_URL=http://127.0.0.1:9999\nLLM_BRIDGE_TOKEN_FILE=%s\n" % token
        with open(self.env_file, encoding="utf-8") as handle:
            self.assertEqual(handle.read(), expected_env)
        self.assertIn("left unchanged in %s: LLM_BRIDGE_URL=http://127.0.0.1:9999" % self.env_file, done.stdout)

        os.remove(self.calls)
        again = self.setup(*args)

        self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
        for expected in ("present: %s" % token, "no new gate needed", "unchanged: %s" % self.unit,
                         "already in %s: LLM_BRIDGE_TOKEN_FILE" % self.env_file):
            self.assertIn(expected, again.stdout)
        self.assertEqual(self.systemctl_calls(), ["--user show-environment", "--user daemon-reload", "--user enable --now llm-bridge"])
        user = pwd.getpwuid(os.getuid()).pw_name
        self.assertEqual(self.loginctl_calls(), ["show-user %s -p Linger" % user] * 2)  # both real runs only read it
        with open(self.env_file, encoding="utf-8") as handle:
            self.assertEqual(handle.read(), expected_env)

    def test_without_a_claude_token_or_a_terminal_it_says_how_to_make_one(self):
        os.remove(os.path.join(self.state, "claude.token"))

        done = self.setup("--profile", "claude:fake-model", "--no-service")

        self.assertEqual(done.returncode, 1)
        self.assertIn("no %s/claude.token: run 'claude setup-token'" % self.state, done.stderr)
        self.assertFalse(os.path.lexists(os.path.join(self.state, "claude.token")))


if __name__ == "__main__":
    unittest.main()
