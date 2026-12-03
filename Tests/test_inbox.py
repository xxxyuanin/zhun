import http.client
import json
import os
import queue as std_queue
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest import mock
from urllib.parse import urlsplit

BRIDGE_DIR = Path(__file__).resolve().parent.parent / "Bridge"
if str(BRIDGE_DIR) not in sys.path:
    sys.path.insert(0, str(BRIDGE_DIR))

import agents
import inbox


class QueueAndPayloadTests(unittest.TestCase):
    def test_expired_item(self):
        queue = inbox.Queue()
        queue.pending["expired"] = dict(deadline=time.monotonic() - 1, decision=None)
        self.assertEqual(queue.cards(), [])
        self.assertFalse(queue.decide("expired", "allow"))

    def test_truncation(self):
        big = "A" * 10000
        trimmed, truncated = inbox.truncate_value({"content": big, "ok": "short"}, limit=100)
        self.assertTrue(truncated)
        self.assertIn("已截断", trimmed["content"])
        self.assertEqual(trimmed["ok"], "short")

    def test_history_and_clear(self):
        queue = inbox.Queue()
        events = []
        queue.add_listener(lambda: events.append(len(queue.cards())))
        card = {
            "id": "k1",
            "source": "Claude Code",
            "agent": "claude",
            "session_id": "s1",
            "cwd": "/tmp",
            "tool_name": "Bash",
            "tool_input": {"command": "ls -la"},
        }
        import threading

        queue.add("k1", dict(card=card, deadline=time.monotonic() + 30, decision=None, recorded=False, wake=threading.Event()))
        self.assertTrue(queue.decide("k1", "deny", reason="先别删"))
        history = queue.history_items()
        self.assertEqual(len(history), 1)
        self.assertEqual(history[0]["outcome"], "deny")
        self.assertEqual(history[0]["reason"], "先别删")
        self.assertEqual(history[0]["summary"], "ls -la")
        queue.clear_history()
        self.assertEqual(queue.history_items(), [])
        self.assertGreaterEqual(len(events), 3)

    def test_readonly_command_safety_classifier(self):
        self.assertTrue(inbox.is_safe_readonly_command("git status"))
        self.assertTrue(inbox.is_safe_readonly_command("git diff --stat"))
        self.assertTrue(inbox.is_safe_readonly_command("ls -la /tmp"))
        self.assertTrue(inbox.is_safe_readonly_command("pwd"))
        self.assertTrue(inbox.is_safe_readonly_command("find . -maxdepth 2 -name '*.swift'"))
        self.assertTrue(inbox.is_safe_readonly_command("swiftc --version"))
        # Must reject chaining, pipes, redirections, destructive git flags, find -exec, custom keywords
        self.assertFalse(inbox.is_safe_readonly_command("ls && rm -rf /tmp/x"))
        self.assertFalse(inbox.is_safe_readonly_command("cat a.txt > b.txt"))
        self.assertFalse(inbox.is_safe_readonly_command("git status | sh"))
        self.assertFalse(inbox.is_safe_readonly_command("git branch -D main"))
        self.assertFalse(inbox.is_safe_readonly_command("find . -delete"))
        self.assertFalse(inbox.is_safe_readonly_command("cat prod.env", custom_danger_keywords=["prod"]))


class AgentManagerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir="/private/tmp")
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.runtime = self.home / "Library" / "Application Support" / "Zhun"

    def _patched_env(self):
        env = dict(os.environ, HOME=str(self.home))
        for k in ("AGY_CONFIG_DIR", "CURSOR_CONFIG_DIR", "GEMINI_CLI_HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR", "WORKBUDDY_CONFIG_DIR", "XDG_CONFIG_HOME"):
            env.pop(k, None)
        return env

    def _run_agents(self, fn, *args, **kwargs):
        with mock.patch.dict(os.environ, self._patched_env(), clear=True), \
             mock.patch.object(inbox, "RUNTIME", self.runtime), \
             mock.patch.object(inbox, "SOCKET", self.runtime / "zhun.sock"), \
             mock.patch.object(Path, "home", return_value=self.home):
            return fn(*args, **kwargs)

    def test_connect_idempotent_and_disconnect_json_agents(self):
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["codex"]["status"], "not_connected")
        self.assertEqual(statuses["workbuddy"]["status"], "not_connected")

        # Pre-seed an unrelated user hook and empty settings file
        claude_cfg = self.home / ".claude" / "settings.json"
        claude_cfg.parent.mkdir(parents=True, exist_ok=True)
        claude_cfg.write_text("", encoding="utf-8")

        self._run_agents(agents.connect, "claude", inbox.HERE)
        self._run_agents(agents.connect, "claude", inbox.HERE)  # idempotent
        data = json.loads(claude_cfg.read_text(encoding="utf-8"))
        self.assertEqual(len(data["hooks"]["PermissionRequest"]), 1)

        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["claude"]["status"], "connected")

        # WorkBuddy sets matcher "*"
        self._run_agents(agents.connect, "workbuddy", inbox.HERE)
        wb_cfg = self.home / ".workbuddy-ai" / "settings.json"
        wb_data = json.loads(wb_cfg.read_text(encoding="utf-8"))
        self.assertEqual(wb_data["hooks"]["PermissionRequest"][0]["matcher"], "*")

        # Disconnect cleanly
        self._run_agents(agents.disconnect, "claude")
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["claude"]["status"], "not_connected")

    def test_legacy_migration_and_preserves_other_hooks(self):
        codex_cfg = self.home / ".codex" / "hooks.json"
        codex_cfg.parent.mkdir(parents=True, exist_ok=True)
        codex_cfg.write_text(
            json.dumps(
                {
                    "hooks": {
                        "PermissionRequest": [
                            {"hooks": [{"type": "command", "command": "/usr/bin/python3 -I -B '/Users/me/Applications/审批台.app/Contents/Resources/inbox.py' hook"}]},
                            {"hooks": [{"type": "command", "command": "/usr/local/bin/my-other-guard"}]},
                        ]
                    }
                }
            ),
            encoding="utf-8",
        )
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["codex"]["status"], "needs_update")

        self._run_agents(agents.connect, "codex", inbox.HERE)
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["codex"]["status"], "connected")

        migrated = json.loads(codex_cfg.read_text(encoding="utf-8"))
        cmds = [h["command"] for e in migrated["hooks"]["PermissionRequest"] for h in e["hooks"]]
        self.assertEqual(len(cmds), 2)
        self.assertIn("/usr/local/bin/my-other-guard", cmds)
        self.assertTrue(any("Library/Application Support/Zhun/bridge/inbox.py" in c for c in cmds))

    def test_symlink_rejected(self):
        target = self.home / "real.json"
        target.write_text("{}", encoding="utf-8")
        qwen_dir = self.home / ".qwen"
        qwen_dir.mkdir(parents=True, exist_ok=True)
        (qwen_dir / "settings.json").symlink_to(target)
        with self.assertRaises(ValueError):
            self._run_agents(agents.connect, "qwen", inbox.HERE)

    def test_opencode_install_update_legacy_cleanup_and_disconnect(self):
        plugins_dir = self.home / ".config" / "opencode" / "plugins"
        plugins_dir.mkdir(parents=True, exist_ok=True)
        legacy = plugins_dir / "approval-desk.js"
        legacy.write_text("// Official OpenCode 1.x server plugin\nexport const ApprovalDesk = async () => {}\n", encoding="utf-8")
        legacy_ack = plugins_dir / "ack.js"
        legacy_ack.write_text("// Legacy Ack OpenCode plugin\nexport const AckPlugin = async () => {}\n", encoding="utf-8")

        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["opencode"]["status"], "needs_update")

        self._run_agents(agents.connect, "opencode", inbox.HERE)
        self.assertFalse(legacy.exists())
        self.assertFalse(legacy_ack.exists())
        zhun_plugin = plugins_dir / "zhun.js"
        self.assertTrue(zhun_plugin.exists())
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["opencode"]["status"], "connected")

        # Modify plugin to simulate older version -> should detect needs_update and overwrite cleanly
        zhun_plugin.write_text("// ZhunPlugin old\n", encoding="utf-8")
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["opencode"]["status"], "needs_update")
        self._run_agents(agents.connect, "opencode", inbox.HERE)
        self.assertEqual(zhun_plugin.read_bytes(), (inbox.HERE / "zhun.js").read_bytes())

        self._run_agents(agents.disconnect, "opencode")
        self.assertFalse(zhun_plugin.exists())

    def test_antigravity_connect_preserve_other_hooks_and_disconnect(self):
        agy_cfg = self.home / ".gemini" / "config" / "hooks.json"
        agy_cfg.parent.mkdir(parents=True, exist_ok=True)
        agy_cfg.write_text(
            json.dumps(
                {
                    "custom-linter": {
                        "PostToolUse": [
                            {"matcher": "run_command", "hooks": [{"type": "command", "command": "./lint.sh"}]}
                        ]
                    },
                    "ack": {
                        "enabled": True,
                        "PreToolUse": [
                            {
                                "matcher": "run_command",
                                "hooks": [{"type": "command", "command": "/usr/bin/python3 -I -B '/Users/me/Library/Application Support/Ack/bridge/inbox.py' hook --agent antigravity"}],
                            }
                        ],
                    },
                }
            ),
            encoding="utf-8",
        )
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "needs_update")

        self._run_agents(agents.connect, "antigravity", inbox.HERE)
        self._run_agents(agents.connect, "antigravity", inbox.HERE)  # idempotent
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "connected")
        self.assertEqual(statuses["antigravity"]["mode"], "standard")

        # First-time edit must preserve a one-time .zhun.bak backup of the original file
        backup = agy_cfg.with_name("hooks.json.zhun.bak")
        self.assertTrue(backup.exists())
        backup_data = json.loads(backup.read_text(encoding="utf-8"))
        self.assertIn("custom-linter", backup_data)
        self.assertNotIn("zhun", backup_data)

        data = json.loads(agy_cfg.read_text(encoding="utf-8"))
        self.assertIn("custom-linter", data)
        self.assertNotIn("ack", data)
        self.assertIn("zhun", data)
        self.assertTrue(data["zhun"].get("enabled"))
        self.assertEqual(data["zhun"]["PreToolUse"][0]["matcher"], agents.ANTIGRAVITY_MODES["standard"])

        # Switch to sandbox_only and strict modes cleanly
        self._run_agents(agents.connect, "antigravity", inbox.HERE, mode="sandbox_only")
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "connected")
        self.assertEqual(statuses["antigravity"]["mode"], "sandbox_only")
        data = json.loads(agy_cfg.read_text(encoding="utf-8"))
        self.assertIn("--agy-mode sandbox_only", data["zhun"]["PreToolUse"][0]["hooks"][0]["command"])

        # Legacy Ack bridge script (if present) should be automatically refreshed to forward to Zhun
        legacy_ack_bridge = self.home / "Library" / "Application Support" / "Ack" / "bridge" / "inbox.py"
        legacy_ack_bridge.parent.mkdir(parents=True, exist_ok=True)
        legacy_ack_bridge.write_text("# old Ack bridge pointing to ack.sock\n", encoding="utf-8")

        self._run_agents(agents.connect, "antigravity", inbox.HERE, mode="strict")
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "connected")
        self.assertEqual(statuses["antigravity"]["mode"], "strict")
        data = json.loads(agy_cfg.read_text(encoding="utf-8"))
        self.assertEqual(data["zhun"]["PreToolUse"][0]["matcher"], "*")
        self.assertIn("--agy-mode strict", data["zhun"]["PreToolUse"][0]["hooks"][0]["command"])
        self.assertEqual(legacy_ack_bridge.read_bytes(), (inbox.HERE / "inbox.py").read_bytes())

        # Backup must remain the original untouched snapshot
        self.assertEqual(json.loads(backup.read_text(encoding="utf-8")), backup_data)

        # Older matcher ("run_command" only) should be flagged as needs_update and upgraded cleanly
        data = json.loads(agy_cfg.read_text(encoding="utf-8"))
        data["zhun"]["PreToolUse"][0]["matcher"] = "run_command"
        agy_cfg.write_text(json.dumps(data), encoding="utf-8")
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "needs_update")
        self._run_agents(agents.connect, "antigravity", inbox.HERE)
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "connected")

        # Disabled hook should be flagged as needs_update and restored cleanly on connect
        data = json.loads(agy_cfg.read_text(encoding="utf-8"))
        data["zhun"]["enabled"] = False
        agy_cfg.write_text(json.dumps(data), encoding="utf-8")
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "needs_update")
        self._run_agents(agents.connect, "antigravity", inbox.HERE)
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "connected")

        # disconnect_all cleanly removes all connected agents
        self._run_agents(agents.connect, "claude", inbox.HERE)
        res_all = self._run_agents(agents.disconnect_all, inbox.HERE)
        self.assertEqual(res_all["count"], 2)
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["antigravity"]["status"], "not_connected")
        self.assertEqual(statuses["claude"]["status"], "not_connected")
        after = json.loads(agy_cfg.read_text(encoding="utf-8"))
        self.assertIn("custom-linter", after)
        self.assertNotIn("zhun", after)

    def test_cursor_and_gemini_connect_and_disconnect(self):
        cursor_cfg = self.home / ".cursor" / "hooks.json"
        gemini_cfg = self.home / ".gemini" / "settings.json"
        cursor_cfg.parent.mkdir(parents=True, exist_ok=True)
        gemini_cfg.parent.mkdir(parents=True, exist_ok=True)
        cursor_cfg.write_text(json.dumps({"version": 1, "hooks": {"beforeShellExecution": [{"command": "./user-guard.sh"}]}}), encoding="utf-8")
        gemini_cfg.write_text(json.dumps({"theme": "dark"}), encoding="utf-8")

        self._run_agents(agents.connect, "cursor", inbox.HERE)
        self._run_agents(agents.connect, "gemini", inbox.HERE)
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["cursor"]["status"], "connected")
        self.assertEqual(statuses["gemini"]["status"], "connected")
        self.assertTrue(cursor_cfg.with_name("hooks.json.zhun.bak").exists())
        self.assertTrue(gemini_cfg.with_name("settings.json.zhun.bak").exists())

        c_data = json.loads(cursor_cfg.read_text(encoding="utf-8"))
        self.assertEqual(len(c_data["hooks"]["beforeShellExecution"]), 2)
        self.assertEqual(len(c_data["hooks"]["beforeMCPExecution"]), 1)

        g_data = json.loads(gemini_cfg.read_text(encoding="utf-8"))
        self.assertEqual(g_data["theme"], "dark")
        self.assertEqual(g_data["hooks"]["BeforeTool"][0]["hooks"][0]["timeout"], (inbox.WAIT + 12) * 1000)

        self._run_agents(agents.disconnect, "cursor")
        self._run_agents(agents.disconnect, "gemini")
        statuses = {a["id"]: a for a in self._run_agents(agents.status_all, inbox.HERE)}
        self.assertEqual(statuses["cursor"]["status"], "not_connected")
        self.assertEqual(statuses["gemini"]["status"], "not_connected")
        self.assertEqual(len(json.loads(cursor_cfg.read_text(encoding="utf-8"))["hooks"]["beforeShellExecution"]), 1)


class RoundTrip(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir="/private/tmp")
        self.addCleanup(self.temp.cleanup)
        self.env = dict(os.environ, HOME=self.temp.name)
        self.server = subprocess.Popen(
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "serve"],
            env=self.env,
            stdout=subprocess.PIPE,
            text=True,
        )
        self.addCleanup(self.stop_server)
        url = urlsplit(self.server.stdout.readline().strip().split()[-1])
        self.host, self.token = url.netloc, url.fragment
        self.pool = ThreadPoolExecutor(4)
        self.addCleanup(self.pool.shutdown, False)

    def stop_server(self):
        self.server.terminate()
        self.server.wait(5)
        self.server.stdout.close()

    def api(self, path, method="GET", origin=None, token=None, body=None):
        conn = http.client.HTTPConnection(self.host, timeout=3)
        try:
            hdrs = {
                "Authorization": "Bearer " + (self.token if token is None else token),
                "Origin": origin or ("http://" + self.host),
            }
            payload = None
            if body is not None:
                payload = json.dumps(body).encode("utf-8")
                hdrs["Content-Type"] = "application/json"
            conn.request(method, path, body=payload, headers=hdrs)
            res = conn.getresponse()
            return res.status, json.loads(res.read())
        finally:
            conn.close()

    def submit(self, session, agent=None, payload_override=None):
        payload = dict(inbox.sample(), session_id=session)
        if payload_override:
            payload.update(payload_override)
        cmd = [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook"]
        if agent:
            cmd += ["--agent", agent]
        return self.pool.submit(
            subprocess.run,
            cmd,
            env=self.env,
            input=json.dumps(payload),
            capture_output=True,
            text=True,
            timeout=8,
        )

    def cards(self, count):
        for _ in range(80):
            rows = self.api("/requests")[1]
            if len(rows) == count:
                return {r["session_id"]: r for r in rows}
            time.sleep(0.025)
        self.fail("unexpected pending request count")

    def test_concurrent_and_replay(self):
        first, second = self.submit("one"), self.submit("two")
        cards = self.cards(2)
        self.assertGreater(cards["one"]["expires_at"], cards["one"]["created_at"])
        for session, expected, future in [("two", "deny", second), ("one", "allow", first)]:
            path = "/requests/" + cards[session]["id"] + "/" + expected
            self.assertEqual(self.api(path, "POST", origin="https://example.org")[0], 403)
            self.assertEqual(self.api(path, "POST", token="invalid")[0], 403)
            body = {"reason": "太危险"} if expected == "deny" else None
            self.assertEqual(self.api(path, "POST", body=body)[0], 200)
            out = json.loads(future.result().stdout)["hookSpecificOutput"]["decision"]
            self.assertEqual(out["behavior"], expected)
            if expected == "deny":
                self.assertEqual(out["message"], "太危险")
            self.assertEqual(self.api(path, "POST")[0], 409)
        self.cards(0)
        history = self.api("/history")[1]
        self.assertEqual(len(history), 2)

    def test_pass_falls_back_immediately(self):
        fut = self.submit("pass-session", agent="claude")
        cards = self.cards(1)
        cid = cards["pass-session"]["id"]
        self.assertEqual(self.api("/requests/" + cid + "/pass", "POST")[0], 200)
        self.assertEqual(fut.result().stdout, "")
        self.cards(0)
        history = self.api("/history")[1]
        self.assertEqual(history[0]["outcome"], "pass")

    def test_mixed_agent_decisions(self):
        claude = self.submit("shared", agent="claude", payload_override={"agent": "codex"})
        qwen = self.submit("shared", agent="qwen", payload_override={"agent": "codex"})
        workbuddy = self.submit("shared", agent="workbuddy", payload_override={"agent": "codex"})
        for _ in range(80):
            rows = self.api("/requests")[1]
            if len(rows) == 3:
                break
            time.sleep(0.025)
        by_source = {row["source"]: row["id"] for row in rows}
        self.assertEqual(set(by_source), {"Claude Code", "Qwen Code", "WorkBuddy"})
        for source, choice, future in [
            ("Qwen Code", "deny", qwen),
            ("Claude Code", "allow", claude),
            ("WorkBuddy", "deny", workbuddy),
        ]:
            self.assertEqual(self.api("/requests/" + by_source[source] + "/" + choice, "POST")[0], 200)
            output = json.loads(future.result().stdout)["hookSpecificOutput"]
            self.assertEqual(output["decision"], {"behavior": choice})
            if source != "Qwen Code":
                self.assertEqual(output["hookEventName"], "PermissionRequest")
        self.cards(0)

    def test_oversized_and_sparse_payloads(self):
        fut1 = self.submit("big", agent="claude", payload_override={"tool_input": {"content": "x" * 300000}})
        fut2 = self.submit("sparse", agent="codex", payload_override={"tool_input": None, "session_id": ""})
        for _ in range(80):
            rows = self.api("/requests")[1]
            if len(rows) == 2:
                break
            time.sleep(0.025)
        self.assertEqual(len(rows), 2)
        by_sid = {r["session_id"]: r for r in rows}
        self.assertTrue(by_sid["big"]["truncated"])
        self.assertIn("default", by_sid)
        for card in rows:
            self.assertEqual(self.api("/requests/" + card["id"] + "/allow", "POST")[0], 200)
        self.assertEqual(json.loads(fut1.result().stdout)["hookSpecificOutput"]["decision"]["behavior"], "allow")
        self.assertEqual(json.loads(fut2.result().stdout)["hookSpecificOutput"]["decision"]["behavior"], "allow")

    def test_cancelled_hook(self):
        path = Path(self.temp.name) / "Library/Application Support/Zhun/zhun.sock"
        with socket.socket(socket.AF_UNIX) as conn:
            conn.connect(str(path))
            conn.sendall(inbox.encode(inbox.sample()) + b"\n")
            key = next(iter(self.cards(1).values()))["id"]
        self.cards(0)
        self.assertEqual(self.api("/requests/" + key + "/allow", "POST")[0], 409)
        history = self.api("/history")[1]
        self.assertEqual(history[0]["outcome"], "cancelled")

    def test_unavailable_falls_back(self):
        env = dict(self.env, HOME=self.temp.name + "/other")
        result = subprocess.run(
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook"],
            env=env,
            input=json.dumps(inbox.sample()),
            text=True,
            capture_output=True,
            check=True,
        )
        self.assertEqual(result.stdout, "")

    def test_antigravity_pre_tool_use_roundtrip(self):
        def submit_agy(conv_id, tool_name, args):
            payload = {
                "hookEventName": "PreToolUse",
                "conversationId": conv_id,
                "cwd": "/Users/demo/project",
                "stepIdx": 7,
                "toolCall": {
                    "id": "call_1",
                    "name": tool_name,
                    "args": args,
                },
            }
            return self.pool.submit(
                subprocess.run,
                [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "antigravity"],
                env=self.env,
                input=json.dumps(payload),
                capture_output=True,
                text=True,
                timeout=8,
            )

        f_allow = submit_agy("conv-a", "run_command", {"CommandLine": "npm test", "BypassSandbox": True})
        f_deny = submit_agy("conv-b", "run_command", {"CommandLine": "rm -rf ./dist"})
        f_pass = submit_agy("conv-c", "edit_file", {"Path": "README.md", "Replacement": "hi"})
        f_always = submit_agy("conv-d", "run_command", {"CommandLine": "git status"})
        cards = self.cards(4)
        self.assertEqual(cards["conv-a"]["source"], "Antigravity")
        self.assertEqual(cards["conv-a"]["tool_name"], "run_command")
        self.assertEqual(cards["conv-c"]["tool_name"], "edit_file")

        self.assertEqual(self.api("/requests/" + cards["conv-a"]["id"] + "/allow", "POST")[0], 200)
        self.assertEqual(self.api("/requests/" + cards["conv-b"]["id"] + "/deny", "POST", body={"reason": "不要删 dist"})[0], 200)
        self.assertEqual(self.api("/requests/" + cards["conv-c"]["id"] + "/pass", "POST")[0], 200)
        self.assertEqual(self.api("/requests/" + cards["conv-d"]["id"] + "/allow_always", "POST")[0], 200)

        self.assertEqual(json.loads(f_allow.result().stdout), {"decision": "allow"})
        self.assertEqual(json.loads(f_deny.result().stdout), {"decision": "deny", "reason": "不要删 dist"})
        self.assertEqual(json.loads(f_pass.result().stdout)["decision"], "ask")
        self.assertEqual(
            json.loads(f_always.result().stdout),
            {"decision": "allow", "permissionOverrides": ["command(git status)"]},
        )
        self.cards(0)

        # Claude Code allow_always forwards permission_suggestions as updatedPermissions
        suggestions = [{"type": "setMode", "mode": "acceptEdits", "destination": "session"}]
        fut_claude = self.submit(
            "claude-sug",
            agent="claude",
            payload_override={"tool_name": "Edit", "tool_input": {"file_path": "a.py"}, "permission_suggestions": suggestions},
        )
        c_cards = self.cards(1)
        self.assertEqual(c_cards["claude-sug"]["permission_suggestions"], suggestions)
        self.assertEqual(self.api("/requests/" + c_cards["claude-sug"]["id"] + "/allow_always", "POST")[0], 200)
        c_out = json.loads(fut_claude.result().stdout)["hookSpecificOutput"]["decision"]
        self.assertEqual(c_out["behavior"], "allow")
        self.assertEqual(c_out["updatedPermissions"], suggestions)
        self.cards(0)

        # Unavailable Zhun service must safely return {"decision": "ask"} for Antigravity
        env = dict(self.env, HOME=self.temp.name + "/missing-zhun")
        res = subprocess.run(
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "antigravity"],
            env=env,
            input=json.dumps({
                "hookEventName": "PreToolUse",
                "conversationId": "conv-offline",
                "toolCall": {"name": "run_command", "args": {"CommandLine": "ls"}},
            }),
            text=True,
            capture_output=True,
            check=True,
        )
        self.assertEqual(json.loads(res.stdout), {"decision": "ask"})

    def test_interactive_question_answers_and_plan_feedback(self):
        # 1. Claude Code AskUserQuestion -> updatedInput.answers
        q_payload = {
            "tool_name": "AskUserQuestion",
            "tool_input": {
                "questions": [
                    {
                        "question": "Which target?",
                        "options": [{"label": "Staging"}, {"label": "Production"}],
                        "multiSelect": False,
                    }
                ]
            },
        }
        fut_claude = self.submit("q-claude", agent="claude", payload_override=q_payload)
        cards = self.cards(1)
        self.assertEqual(
            self.api(
                "/requests/" + cards["q-claude"]["id"] + "/allow",
                "POST",
                body={"answers": {"Which target?": "Staging（补充建议：先跑 smoke test）"}},
            )[0],
            200,
        )
        out = json.loads(fut_claude.result().stdout)["hookSpecificOutput"]["decision"]
        self.assertEqual(out["behavior"], "allow")
        self.assertEqual(out["updatedInput"]["answers"], {"Which target?": "Staging（补充建议：先跑 smoke test）"})
        self.assertEqual(len(out["updatedInput"]["questions"]), 1)
        self.cards(0)

        # 2. Antigravity ask_question -> direct answer feedback to model
        agy_payload = {
            "hookEventName": "PreToolUse",
            "conversationId": "q-agy",
            "cwd": "/tmp",
            "toolCall": {
                "name": "ask_question",
                "args": {
                    "questions": [{"question": "部署方式？", "options": ["立即安装", "仅打包"]}]
                },
            },
        }
        fut_agy = self.pool.submit(
            subprocess.run,
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "antigravity"],
            env=self.env,
            input=json.dumps(agy_payload),
            capture_output=True,
            text=True,
            timeout=8,
        )
        cards = self.cards(1)
        self.assertEqual(
            self.api(
                "/requests/" + cards["q-agy"]["id"] + "/allow",
                "POST",
                body={"answers": {"部署方式？": "立即安装"}, "reason": "顺便跑完单测"},
            )[0],
            200,
        )
        agy_out = json.loads(fut_agy.result().stdout)
        self.assertEqual(agy_out["decision"], "deny")
        self.assertIn("立即安装", agy_out["reason"])
        self.assertIn("顺便跑完单测", agy_out["reason"])
        self.cards(0)

        # 3. Antigravity sandbox_only mode auto-allows safe sandboxed commands but intercepts BypassSandbox & high-risk
        safe_res = subprocess.run(
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "antigravity", "--agy-mode", "sandbox_only"],
            env=self.env,
            input=json.dumps({
                "hookEventName": "PreToolUse",
                "conversationId": "q-safe",
                "toolCall": {"name": "run_command", "args": {"CommandLine": "ls -la", "BypassSandbox": False}},
            }),
            text=True,
            capture_output=True,
            check=True,
            timeout=5,
        )
        self.assertEqual(json.loads(safe_res.stdout), {"decision": "allow"})

        fut_risky = self.pool.submit(
            subprocess.run,
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "antigravity", "--agy-mode", "sandbox_only"],
            env=self.env,
            input=json.dumps({
                "hookEventName": "PreToolUse",
                "conversationId": "q-risky",
                "toolCall": {"name": "run_command", "args": {"CommandLine": "rm -rf ./dist", "BypassSandbox": False}},
            }),
            text=True,
            capture_output=True,
            timeout=8,
        )
        cards = self.cards(1)
        self.assertEqual(self.api("/requests/" + cards["q-risky"]["id"] + "/deny", "POST", body={"reason": "太危险"})[0], 200)
        self.assertEqual(json.loads(fut_risky.result().stdout), {"decision": "deny", "reason": "太危险"})
        self.cards(0)

        # 4. Antigravity strict mode ("*") auto-allows pure read_file while intercepting non-readonly tools
        ro_res = subprocess.run(
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "antigravity", "--agy-mode", "strict"],
            env=self.env,
            input=json.dumps({
                "hookEventName": "PreToolUse",
                "conversationId": "q-strict-ro",
                "toolCall": {"name": "read_file", "args": {"Path": "/tmp/a.txt"}},
            }),
            text=True,
            capture_output=True,
            check=True,
            timeout=5,
        )
        self.assertEqual(json.loads(ro_res.stdout), {"decision": "allow"})

        fut_strict = self.pool.submit(
            subprocess.run,
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "antigravity", "--agy-mode", "strict"],
            env=self.env,
            input=json.dumps({
                "hookEventName": "PreToolUse",
                "conversationId": "q-strict-mut",
                "toolCall": {"name": "apply_patch", "args": {"file_path": "main.swift"}},
            }),
            text=True,
            capture_output=True,
            timeout=8,
        )
        cards = self.cards(1)
        self.assertEqual(cards["q-strict-mut"]["tool_name"], "apply_patch")
        self.assertEqual(self.api("/requests/" + cards["q-strict-mut"]["id"] + "/allow", "POST")[0], 200)
        self.assertEqual(json.loads(fut_strict.result().stdout), {"decision": "allow"})
        self.cards(0)

    def test_cursor_and_gemini_roundtrip(self):
        fut_cur = self.pool.submit(
            subprocess.run,
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "cursor"],
            env=self.env,
            input=json.dumps({"command": "npm run build", "cwd": "/tmp/app", "conversation_id": "cur-1"}),
            capture_output=True,
            text=True,
            timeout=8,
        )
        fut_gem = self.pool.submit(
            subprocess.run,
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "gemini"],
            env=self.env,
            input=json.dumps({"tool_name": "run_shell_command", "tool_input": {"command": "git push"}, "session_id": "gem-1"}),
            capture_output=True,
            text=True,
            timeout=8,
        )
        cards = self.cards(2)
        self.assertEqual(cards["cur-1"]["source"], "Cursor")
        self.assertEqual(cards["gem-1"]["source"], "Gemini CLI")
        self.assertEqual(self.api("/requests/" + cards["cur-1"]["id"] + "/allow", "POST")[0], 200)
        self.assertEqual(self.api("/requests/" + cards["gem-1"]["id"] + "/deny", "POST", body={"reason": "先别推"})[0], 200)
        self.assertEqual(json.loads(fut_cur.result().stdout), {"permission": "allow"})
        self.assertEqual(json.loads(fut_gem.result().stdout), {"decision": "deny", "reason": "先别推"})
        self.cards(0)


class NativeServicePushTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir="/private/tmp")
        self.addCleanup(self.temp.cleanup)
        self.env = dict(os.environ, HOME=self.temp.name)
        self.proc = subprocess.Popen(
            [sys.executable, "-B", str(inbox.HERE / "native_service.py")],
            env=self.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        )
        self.messages = std_queue.Queue()
        self._reader = threading.Thread(target=self._drain_stdout, daemon=True)
        self._reader.start()
        self.addCleanup(self.stop_proc)

    def _drain_stdout(self):
        if not self.proc.stdout:
            return
        for raw in self.proc.stdout:
            text = raw.strip()
            if not text:
                continue
            try:
                self.messages.put(json.loads(text))
            except ValueError:
                pass

    def next_msg(self, timeout=5.0):
        return self.messages.get(timeout=timeout)

    def stop_proc(self):
        if self.proc.stdin and not self.proc.stdin.closed:
            self.proc.stdin.close()
        self.proc.terminate()
        self.proc.wait(5)
        self._reader.join(2)
        if self.proc.stdout:
            self.proc.stdout.close()

    def test_event_driven_push_and_decide(self):
        ready = self.next_msg()
        self.assertEqual(ready["type"], "ready")
        self.assertEqual(ready["cards"], [])

        # Submit a hook in background -> native_service MUST push state automatically without polling!
        pool = ThreadPoolExecutor(1)
        self.addCleanup(pool.shutdown, False)
        fut = pool.submit(
            subprocess.run,
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "claude"],
            env=self.env,
            input=json.dumps(inbox.sample()),
            capture_output=True,
            text=True,
            timeout=8,
        )
        pushed = self.next_msg()
        self.assertEqual(pushed["type"], "state")
        self.assertEqual(len(pushed["cards"]), 1)
        cid = pushed["cards"][0]["id"]

        self.proc.stdin.write(json.dumps({"cmd": "decide", "id": cid, "action": "deny", "reason": "换个方式"}) + "\n")
        self.proc.stdin.flush()

        # Drain until we see result message
        seen_result = None
        for _ in range(5):
            msg = self.next_msg()
            if msg.get("type") == "result":
                seen_result = msg
                break
        self.assertIsNotNone(seen_result)
        self.assertTrue(seen_result["accepted"])
        out = json.loads(fut.result().stdout)["hookSpecificOutput"]["decision"]
        self.assertEqual(out, {"behavior": "deny", "message": "换个方式"})

        # Enable auto_allow_readonly with custom danger keyword -> safe git status auto-allows immediately
        self.proc.stdin.write(json.dumps({"cmd": "set_config", "auto_allow_readonly": True, "custom_danger_keywords": ["prod"]}) + "\n")
        self.proc.stdin.flush()
        time.sleep(0.05)

        res_auto = subprocess.run(
            [sys.executable, "-B", str(inbox.HERE / "inbox.py"), "hook", "--agent", "claude"],
            env=self.env,
            input=json.dumps({
                "hook_event_name": "PermissionRequest",
                "session_id": "s-auto",
                "tool_name": "Bash",
                "tool_input": {"command": "git status"},
            }),
            capture_output=True,
            text=True,
            timeout=5,
            check=True,
        )
        self.assertEqual(json.loads(res_auto.stdout)["hookSpecificOutput"]["decision"]["behavior"], "allow")
        # Drain state push and confirm auto_allow was logged in memory history
        saw_auto = False
        for _ in range(5):
            msg = self.next_msg()
            if any(h.get("outcome") == "auto_allow" for h in msg.get("history", [])):
                saw_auto = True
                break
        self.assertTrue(saw_auto)


if __name__ == "__main__":
    unittest.main()
