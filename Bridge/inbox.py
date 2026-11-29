#!/usr/bin/env python3
import argparse
import collections
import json
import os
import re
import secrets
import select
import shlex
import socket
import socketserver
import stat
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
RUNTIME = Path.home() / "Library" / "Application Support" / "Zhun"
SOCKET = RUNTIME / "zhun.sock"
WAIT = 90
LIMIT = 256 * 1024
MAX_STDIN = 4 * 1024 * 1024
MAX_FIELD_CHARS = 6000
MAX_REASON_CHARS = 500
HISTORY_LIMIT = 60
HIGH_RISK_CMD_RE = re.compile(
    r"(?:\brm\s+-[a-z]*r[a-z]*f|\brm\s+-[a-z]*f[a-z]*r"
    r"|\bgit\s+push\b.*(?:--force|-f\b)"
    r"|\bgit\s+reset\s+--hard\b"
    r"|\bsudo\b"
    r"|\b(?:curl|wget)\b.*\|\s*(?:sh|bash|zsh)\b"
    r"|\bdrop\s+(?:table|database)\b"
    r"|\bchmod\s+(?:-R\s+)?777\b"
    r"|\b(?:mkfs|dd\s+if=|shutdown|reboot)\b)",
    re.IGNORECASE,
)

AGY_MODE_MATCHERS = {
    "sandbox_only": "run_command|ask_question",
    "standard": "run_command|ask_question|browser_.*|mcp_.*",
    "strict": "*",
}

AGY_READONLY_TOOLS = frozenset(
    {
        "read_file",
        "view_file",
        "view_file_outline",
        "view_code_item",
        "list_dir",
        "find_by_name",
        "grep_search",
        "read_terminal",
        "command_status",
        "list_resources",
        "read_resource",
        "read_url_content",
        "search_web",
        "list_plugin_accounts",
        "search_marketplace",
        "manage_task",
        "manage_subagents",
        "send_message",
        "task_boundary",
        "notify_user",
    }
)

SOURCES = {
    "antigravity": "Antigravity",
    "cursor": "Cursor",
    "gemini": "Gemini CLI",
    "codex": "Codex",
    "claude": "Claude Code",
    "qwen": "Qwen Code",
    "opencode": "OpenCode",
    "workbuddy": "WorkBuddy",
}

SHELL_META_RE = re.compile(r"[;|&><`\n\r]|\$\(")
READONLY_SINGLE_CMDS = {"pwd", "ls", "ll", "whoami", "date", "uname", "which", "cat", "head", "tail", "wc", "rg", "grep"}
READONLY_GIT_SUBCMDS = {"status", "diff", "log", "branch", "show", "rev-parse", "tag", "remote"}


def is_safe_readonly_command(command, custom_danger_keywords=()):
    """Strictly verify a single, non-chained read-only shell command."""
    if not isinstance(command, str):
        return False
    text = command.strip()
    if not text or SHELL_META_RE.search(text):
        return False
    lower = text.lower()
    if HIGH_RISK_CMD_RE.search(text):
        return False
    for kw in custom_danger_keywords:
        clean_kw = str(kw).strip().lower()
        if clean_kw and clean_kw in lower:
            return False
    try:
        tokens = shlex.split(text)
    except ValueError:
        return False
    if not tokens:
        return False
    head = Path(tokens[0]).name.lower()
    if head in READONLY_SINGLE_CMDS:
        return True
    if head == "git" and len(tokens) >= 2 and tokens[1].lower() in READONLY_GIT_SUBCMDS:
        if any(flag in tokens[2:] for flag in ("-d", "-D", "--delete", "--force", "-f", "add", "set-url", "remove")):
            return False
        return True
    if head == "find":
        unsafe_find = {"-exec", "-execdir", "-ok", "-okdir", "-delete", "-fls", "-fprint", "-fprintf"}
        return not any(tok in unsafe_find for tok in tokens[1:])
    if head in ("swiftc", "python3", "python", "node", "npm", "pnpm", "yarn", "go", "rustc", "cargo"):
        return len(tokens) == 2 and tokens[1] in ("--version", "-v", "-V", "version")
    return False


def encode(value):
    return json.dumps(value, ensure_ascii=False).encode("utf-8")


def truncate_value(value, limit=MAX_FIELD_CHARS):
    """Recursively truncate oversized strings/collections so IPC payloads stay within LIMIT."""
    truncated = False
    if isinstance(value, str):
        if len(value) > limit:
            omitted = len(value) - limit
            return value[:limit] + f"\n… [已截断 {omitted} 字符]", True
        return value, False
    if isinstance(value, list):
        out = []
        cap = 40
        for item in value[:cap]:
            v, t = truncate_value(item, limit)
            out.append(v)
            truncated = truncated or t
        if len(value) > cap:
            out.append(f"… [已截断其余 {len(value) - cap} 项]")
            truncated = True
        return out, truncated
    if isinstance(value, dict):
        out = {}
        items = list(value.items())
        cap = 50
        for k, v in items[:cap]:
            tv, t = truncate_value(v, limit)
            out[str(k)] = tv
            truncated = truncated or t
        if len(items) > cap:
            out["_truncated_keys"] = f"已截断其余 {len(items) - cap} 个字段"
            truncated = True
        return out, truncated
    return value, False


def summarize_card(tool_name, tool_input):
    if isinstance(tool_input, dict):
        questions = tool_input.get("questions")
        if isinstance(questions, list) and questions:
            first_q = questions[0]
            if isinstance(first_q, dict) and isinstance(first_q.get("question"), str) and first_q["question"].strip():
                return first_q["question"].strip()[:120]
        plan = tool_input.get("plan")
        if isinstance(plan, str) and plan.strip():
            first_line = plan.strip().splitlines()[0]
            return f"计划确认 · {first_line}"[:120]
        cmd = tool_input.get("command") or tool_input.get("cmd") or tool_input.get("CommandLine")
        if isinstance(cmd, str) and cmd.strip():
            first_line = cmd.strip().splitlines()[0]
            return first_line[:120]
        for key in ("file_path", "path", "target_file", "Path", "TargetFile", "url", "query"):
            val = tool_input.get(key)
            if isinstance(val, str) and val.strip():
                return f"{tool_name} · {val.strip()}"[:120]
        patterns = tool_input.get("patterns")
        if isinstance(patterns, list) and patterns:
            joined = ", ".join(str(p) for p in patterns[:3])
            return f"{tool_name} · {joined}"[:120]
    return str(tool_name)[:120]


def normalize_decision(action, reason="", answers=None):
    if action not in ("allow", "allow_always", "deny", "pass"):
        return None
    decision = {"action": action}
    if isinstance(reason, str):
        clean = reason.strip()[:MAX_REASON_CHARS]
        if clean:
            decision["reason"] = clean
    if isinstance(answers, dict) and answers:
        clean_answers = {}
        for idx, (k, v) in enumerate(answers.items()):
            if idx >= 20:
                break
            ks = str(k).strip()[:300]
            vs = str(v).strip()[:1000]
            if ks and vs:
                clean_answers[ks] = vs
        if clean_answers:
            decision["answers"] = clean_answers
    return decision


class Queue:
    def __init__(self):
        self.lock = threading.Lock()
        self.pending = {}
        self.history = collections.deque(maxlen=HISTORY_LIMIT)
        self._listeners = []
        self.auto_allow_readonly = False
        self.custom_danger_keywords = []

    def set_config(self, auto_allow_readonly=None, custom_danger_keywords=None):
        with self.lock:
            if isinstance(auto_allow_readonly, bool):
                self.auto_allow_readonly = auto_allow_readonly
            if isinstance(custom_danger_keywords, list):
                self.custom_danger_keywords = [str(k).strip() for k in custom_danger_keywords if str(k).strip()][:50]

    def should_auto_allow(self, card):
        with self.lock:
            enabled = self.auto_allow_readonly
            keywords = list(self.custom_danger_keywords)
        if not enabled:
            return False
        tool_input = card.get("tool_input")
        if not isinstance(tool_input, dict):
            return False
        if tool_input.get("BypassSandbox") is True:
            return False
        cmd = tool_input.get("command") or tool_input.get("cmd") or tool_input.get("CommandLine")
        if not isinstance(cmd, str):
            return False
        # Only auto-allow shell execution tools, never file writes/edits/MCP/questions.
        if any(k in tool_input for k in ("file_path", "path", "Path", "TargetFile", "questions", "plan")):
            return False
        return is_safe_readonly_command(cmd, keywords)

    def record_auto_allow(self, card):
        with self.lock:
            self._record_history_locked(card, "auto_allow", "只读命令自动放行")
        self._notify()

    def add_listener(self, callback):
        with self.lock:
            self._listeners.append(callback)

    def _notify(self):
        with self.lock:
            listeners = list(self._listeners)
        for callback in listeners:
            try:
                callback()
            except Exception:
                pass

    def add(self, key, item):
        with self.lock:
            self.pending[key] = item
        self._notify()

    def cards(self):
        now = time.monotonic()
        with self.lock:
            return [
                item["card"]
                for item in self.pending.values()
                if item["deadline"] > now and item["decision"] is None
            ]

    def history_items(self):
        with self.lock:
            return list(self.history)

    def _record_history_locked(self, card, outcome, reason=""):
        entry = {
            "id": card["id"],
            "source": card.get("source", "Codex"),
            "agent": card.get("agent", "codex"),
            "tool_name": card.get("tool_name", ""),
            "summary": summarize_card(card.get("tool_name", ""), card.get("tool_input")),
            "cwd": card.get("cwd") or "",
            "session_id": card.get("session_id") or "",
            "outcome": outcome,
            "reason": reason,
            "decided_at": time.time(),
        }
        self.history.appendleft(entry)

    def decide(self, key, action, reason="", answers=None):
        decision = normalize_decision(action, reason, answers=answers)
        if decision is None:
            return False
        now = time.monotonic()
        with self.lock:
            item = self.pending.get(key)
            if not item or item["deadline"] <= now or item["decision"] is not None:
                return False
            item["decision"] = decision
            item["recorded"] = True
            note = decision.get("reason", "")
            if not note and decision.get("answers"):
                note = "；".join(str(v) for v in decision["answers"].values())[:200]
            self._record_history_locked(item["card"], decision["action"], note)
            item["wake"].set()
        self._notify()
        return True

    def finish(self, key, outcome=None):
        removed = False
        with self.lock:
            item = self.pending.pop(key, None)
            if item is not None:
                removed = True
                if outcome and not item.get("recorded") and item.get("decision") is None:
                    item["recorded"] = True
                    self._record_history_locked(item["card"], outcome)
        if removed:
            self._notify()

    def clear_history(self):
        with self.lock:
            self.history.clear()
        self._notify()


class HookConnection(socketserver.StreamRequestHandler):
    def handle(self):
        self.request.settimeout(3)
        try:
            line = self.rfile.readline(LIMIT + 1)
            if len(line) > LIMIT or not line.endswith(b"\n"):
                return
            data = json.loads(line)
            if not isinstance(data, dict) or data.get("hook_event_name") != "PermissionRequest":
                return
            tool_name = data.get("tool_name") or data.get("permission")
            if not isinstance(tool_name, str) or not tool_name.strip():
                return
            session_id = data.get("session_id")
            if not isinstance(session_id, str) or not session_id.strip():
                session_id = "default"
            raw_input = data.get("tool_input")
            if raw_input is None:
                tool_input = {}
            elif isinstance(raw_input, dict):
                tool_input = raw_input
            else:
                tool_input = {"value": raw_input}
        except (ValueError, OSError):
            return

        agent = data.get("agent", "codex")
        if not isinstance(agent, str) or agent not in SOURCES:
            return

        suggestions = data.get("permission_suggestions")
        if not isinstance(suggestions, list):
            suggestions = []
        suggestions, sug_truncated = truncate_value(suggestions)
        tool_input, was_truncated = truncate_value(tool_input)
        truncated = bool(data.get("truncated")) or was_truncated or sug_truncated
        key = secrets.token_hex(16)
        now_wall = time.time()
        wait_seconds = self.server.wait
        card = {
            "id": key,
            "source": SOURCES[agent],
            "agent": agent,
            "session_id": session_id,
            "turn_id": data.get("turn_id"),
            "cwd": data.get("cwd") or "",
            "tool_name": tool_name,
            "tool_input": tool_input,
            "permission_suggestions": suggestions,
            "created_at": now_wall,
            "expires_at": now_wall + wait_seconds,
            "timeout": wait_seconds,
            "truncated": truncated,
            "example": self.server.demo,
        }
        queue = self.server.queue
        if queue.should_auto_allow(card):
            queue.record_auto_allow(card)
            try:
                self.wfile.write(encode({"action": "allow"}) + b"\n")
                self.wfile.flush()
            except OSError:
                pass
            return

        item = dict(
            card=card,
            deadline=time.monotonic() + wait_seconds,
            decision=None,
            recorded=False,
            wake=threading.Event(),
        )
        queue.add(key, item)
        outcome = "expired"
        try:
            while time.monotonic() < item["deadline"]:
                # A disconnected hook can no longer receive a decision.
                if select.select([self.request], [], [], 0)[0]:
                    outcome = "cancelled"
                    return
                remaining = max(0.0, item["deadline"] - time.monotonic())
                if item["wake"].wait(min(0.25, remaining)):
                    self.wfile.write(encode(item["decision"]) + b"\n")
                    self.wfile.flush()
                    outcome = None
                    return
        except OSError:
            outcome = "cancelled"
        finally:
            queue.finish(key, outcome=outcome)


class LocalSocket(socketserver.ThreadingUnixStreamServer):
    daemon_threads = True


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def respond(self, status, body, mime="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; object-src 'none'",
        )
        self.end_headers()
        self.wfile.write(body)

    def local(self):
        return self.headers.get("Host") == self.server.hostport

    def authorized(self):
        return self.local() and secrets.compare_digest(
            self.headers.get("Authorization", "").encode(),
            ("Bearer " + self.server.secret).encode(),
        )

    def do_GET(self):
        if not self.local():
            return self.respond(403, b"{}")
        assets = {
            "/": ("index.html", "text/html"),
            "/app.js": ("app.js", "application/javascript"),
            "/style.css": ("style.css", "text/css"),
        }
        if self.path in assets:
            name, mime = assets[self.path]
            asset_path = HERE / name
            if not asset_path.exists():
                asset_path = HERE.parent / "WebDemo" / name
            return self.respond(200, asset_path.read_bytes(), mime)
        if self.path == "/requests" and self.authorized():
            return self.respond(200, encode(self.server.queue.cards()))
        if self.path == "/history" and self.authorized():
            return self.respond(200, encode(self.server.queue.history_items()))
        self.respond(403, b"{}")

    def do_POST(self):
        if not self.authorized() or self.headers.get("Origin") != "http://" + self.server.hostport:
            return self.respond(403, b"{}")
        parts = self.path.split("/")
        if len(parts) != 4 or parts[1] != "requests" or parts[3] not in ("allow", "allow_always", "deny", "pass"):
            return self.respond(404, b"{}")
        reason = ""
        answers = None
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if 0 < length <= 16384:
            try:
                body = json.loads(self.rfile.read(length))
                if isinstance(body, dict):
                    if isinstance(body.get("reason"), str):
                        reason = body["reason"]
                    if isinstance(body.get("answers"), dict):
                        answers = body["answers"]
            except ValueError:
                pass
        accepted = self.server.queue.decide(parts[2], parts[3], reason=reason, answers=answers)
        self.respond(200 if accepted else 409, b"{}")


def ensure_runtime_dir():
    os.umask(0o077)
    RUNTIME.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = RUNTIME.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise RuntimeError("Zhun 运行目录必须由当前用户拥有且权限为 0700")


def serve(demo=False, open_browser=False):
    import fcntl

    global SOCKET
    if demo:
        SOCKET = RUNTIME / "demo.sock"
    try:
        ensure_runtime_dir()
    except RuntimeError as exc:
        raise SystemExit(str(exc))
    with (SOCKET.with_suffix(".lock")).open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("已有 Zhun 服务正在运行")
        if SOCKET.exists():
            SOCKET.unlink()
        with LocalSocket(str(SOCKET), HookConnection) as ipc, ThreadingHTTPServer(("127.0.0.1", 0), Page) as web:
            ipc.queue = web.queue = Queue()
            ipc.wait, ipc.demo = WAIT, demo
            web.secret = secrets.token_urlsafe(32)
            web.hostport = "127.0.0.1:" + str(web.server_port)
            threading.Thread(target=ipc.serve_forever, daemon=True).start()
            url = "http://" + web.hostport + "/#" + web.secret
            if open_browser:
                import subprocess

                subprocess.run(["/usr/bin/open", url], check=True)
            else:
                print("在本机浏览器打开 " + url, flush=True)
            try:
                if demo:
                    threading.Thread(
                        target=lambda: print("示例决定", request(sample()), flush=True),
                        daemon=True,
                    ).start()
                web.serve_forever()
            finally:
                ipc.shutdown()
                SOCKET.unlink(missing_ok=True)


def sample():
    return dict(
        hook_event_name="PermissionRequest",
        session_id="示例会话",
        cwd="/example",
        tool_name="Bash",
        tool_input={"command": "pwd", "description": "演示请求，按钮只返回选择，不执行命令"},
    )


def prepare_payload(data, agent):
    payload = dict(data, agent=agent)
    raw_input = payload.get("tool_input")
    if isinstance(raw_input, dict):
        trimmed, truncated = truncate_value(raw_input)
        payload["tool_input"] = trimmed
        if truncated:
            payload["truncated"] = True
    body = encode(payload) + b"\n"
    if len(body) > LIMIT:
        # Aggressive fallback truncation so large payloads still surface cleanly.
        trimmed, _ = truncate_value(payload.get("tool_input", {}), limit=800)
        payload["tool_input"] = trimmed
        payload["truncated"] = True
        body = encode(payload) + b"\n"
    if len(body) > LIMIT:
        payload["tool_input"] = {"_notice": "参数过大，已省略显示"}
        payload["truncated"] = True
        body = encode(payload) + b"\n"
    return body


def request(data):
    body = encode(data) + b"\n"
    if len(body) > LIMIT:
        body = prepare_payload(data, data.get("agent", "codex"))
    if len(body) > LIMIT:
        return None
    try:
        with socket.socket(socket.AF_UNIX) as conn:
            conn.settimeout(WAIT + 4)
            conn.connect(str(SOCKET))
            conn.sendall(body)
            with conn.makefile("rb") as wire:
                line = wire.readline(32768)
            return json.loads(line) if line else None
    except (OSError, ValueError):
        return None


def parse_decision(raw):
    if isinstance(raw, str) and raw in ("allow", "allow_always", "deny", "pass"):
        return raw, "", None
    if isinstance(raw, dict):
        action = raw.get("action")
        reason = raw.get("reason") if isinstance(raw.get("reason"), str) else ""
        answers = raw.get("answers") if isinstance(raw.get("answers"), dict) else None
        if action in ("allow", "allow_always", "deny", "pass"):
            return action, reason, answers
    return None, "", None


def _format_user_answers(answers, reason=""):
    lines = []
    if isinstance(answers, dict):
        for q, a in answers.items():
            lines.append(f"- {q}：{a}")
    if reason:
        lines.append(f"- 补充建议：{reason}")
    return "\n".join(lines)


def _hook_antigravity(data, agy_mode="standard"):
    event_name = str(data.get("hookEventName") or data.get("hook_event_name") or "").lower()
    if event_name and event_name not in ("pretooluse", "pre_tool_use", "permissionrequest", "permission_request"):
        print(json.dumps({"decision": "ask"}, ensure_ascii=False))
        return
    tool_call = data.get("toolCall") if isinstance(data.get("toolCall"), dict) else data.get("tool_call")
    if not isinstance(tool_call, dict):
        tool_call = {}
    tool_name = tool_call.get("name") or data.get("tool_name") or data.get("toolName")
    if not isinstance(tool_name, str) or not tool_name.strip():
        print(json.dumps({"decision": "ask"}, ensure_ascii=False))
        return
    raw_args = tool_call.get("args") if "args" in tool_call else data.get("tool_input")
    if isinstance(raw_args, str):
        try:
            parsed_args = json.loads(raw_args)
            raw_args = parsed_args if isinstance(parsed_args, dict) else {"value": raw_args}
        except ValueError:
            raw_args = {"value": raw_args}
    if raw_args is None:
        tool_input = {}
    elif isinstance(raw_args, dict):
        tool_input = raw_args
    else:
        tool_input = {"value": raw_args}

    # In strict mode ("*" matcher), silently allow pure read-only inspection tools while intercepting all actions/edits.
    if agy_mode == "strict" and tool_name.lower() in AGY_READONLY_TOOLS:
        print(json.dumps({"decision": "allow"}, ensure_ascii=False))
        return

    # In lightweight sandbox_only mode, auto-allow routine sandboxed commands that are not high-risk.
    if agy_mode == "sandbox_only" and tool_name == "run_command":
        bypass = bool(tool_input.get("BypassSandbox")) if isinstance(tool_input, dict) else False
        cmd_str = str(tool_input.get("CommandLine") or tool_input.get("command") or "") if isinstance(tool_input, dict) else ""
        if not bypass and not HIGH_RISK_CMD_RE.search(cmd_str):
            print(json.dumps({"decision": "allow"}, ensure_ascii=False))
            return

    cwd = data.get("cwd") or ""
    ws = data.get("workspacePaths") or data.get("workspace_paths")
    if not cwd and isinstance(ws, list) and ws and isinstance(ws[0], str):
        cwd = ws[0]
    session_id = data.get("conversationId") or data.get("conversation_id") or data.get("session_id") or "default"
    step_idx = data.get("stepIdx") if data.get("stepIdx") is not None else data.get("step_idx")
    turn_id = str(step_idx) if step_idx is not None else data.get("turn_id")

    trimmed, truncated = truncate_value(tool_input)
    payload = {
        "hook_event_name": "PermissionRequest",
        "agent": "antigravity",
        "session_id": str(session_id),
        "turn_id": turn_id,
        "cwd": cwd,
        "tool_name": tool_name,
        "tool_input": trimmed,
        "truncated": truncated,
    }
    action, reason, answers = parse_decision(request(payload))
    if action == "allow":
        # For ask_question with selections/custom advice, feed the user's answer directly back to the model.
        if (tool_name == "ask_question" or answers) and (answers or reason):
            summary = _format_user_answers(answers, reason)
            reply = "用户已在 Zhun 中直接回复了你的提问，请按以下选择与建议继续，无需重复提问：\n" + summary
            print(json.dumps({"decision": "deny", "reason": reply}, ensure_ascii=False))
        else:
            print(json.dumps({"decision": "allow"}, ensure_ascii=False))
    elif action == "allow_always":
        out = {"decision": "allow"}
        cmd = tool_input.get("CommandLine") if isinstance(tool_input, dict) else None
        if tool_name == "run_command" and isinstance(cmd, str) and cmd.strip():
            out["permissionOverrides"] = [f"command({cmd.strip()})"]
        print(json.dumps(out, ensure_ascii=False))
    elif action == "deny":
        out = {"decision": "deny", "reason": reason or "已在 Zhun 中拒绝该操作"}
        print(json.dumps(out, ensure_ascii=False))
    elif action == "pass":
        print(json.dumps({"decision": "ask", "reason": "已由 Zhun 交回 Antigravity 原端确认"}, ensure_ascii=False))
    else:
        # Fallback cleanly to Antigravity's native permission policy & Always Allow cache.
        print(json.dumps({"decision": "ask"}, ensure_ascii=False))


def _hook_cursor(data):
    """Cursor ~/.cursor/hooks.json adapter (beforeShellExecution / beforeMCPExecution / preToolUse)."""
    hook_event = str(data.get("hook_event_name") or data.get("hookEventName") or "").lower()
    if "command" in data and isinstance(data.get("command"), str):
        tool_name = "Shell"
        tool_input = {"command": data["command"]}
    else:
        tool_name = data.get("tool_name") or data.get("toolName") or (hook_event or "cursor_tool")
        raw_input = data.get("tool_input") if "tool_input" in data else data.get("toolInput")
        if isinstance(raw_input, str):
            try:
                parsed = json.loads(raw_input)
                tool_input = parsed if isinstance(parsed, dict) else {"value": raw_input}
            except ValueError:
                tool_input = {"value": raw_input}
        elif isinstance(raw_input, dict):
            tool_input = dict(raw_input)
        else:
            tool_input = {}
        if data.get("server") and isinstance(data.get("server"), str):
            tool_name = f"mcp__{data['server']}__{tool_name}"

    cwd = data.get("cwd") or ""
    if not cwd and isinstance(data.get("workspace_roots"), list) and data["workspace_roots"]:
        cwd = str(data["workspace_roots"][0])
    session_id = data.get("conversation_id") or data.get("generation_id") or data.get("session_id") or "default"
    trimmed, truncated = truncate_value(tool_input)
    payload = {
        "hook_event_name": "PermissionRequest",
        "agent": "cursor",
        "session_id": str(session_id),
        "cwd": cwd,
        "tool_name": str(tool_name),
        "tool_input": trimmed,
        "truncated": truncated,
    }
    action, reason, _ = parse_decision(request(payload))
    if action in ("allow", "allow_always"):
        print(json.dumps({"permission": "allow"}, ensure_ascii=False))
    elif action == "deny":
        msg = reason or "已在 Zhun 中拒绝该操作"
        print(json.dumps({"permission": "deny", "user_message": msg, "agent_message": msg}, ensure_ascii=False))
    else:
        # Pass, timeout, or Zhun offline -> cleanly delegate back to Cursor native prompt.
        print(json.dumps({"permission": "ask"}, ensure_ascii=False))


def _hook_gemini(data):
    """Gemini CLI ~/.gemini/settings.json BeforeTool hook adapter."""
    tool_name = data.get("tool_name") or data.get("toolName")
    if not isinstance(tool_name, str) or not tool_name.strip():
        print("{}")
        return
    raw_input = data.get("tool_input") if "tool_input" in data else data.get("args")
    tool_input = raw_input if isinstance(raw_input, dict) else ({} if raw_input is None else {"value": raw_input})
    trimmed, truncated = truncate_value(tool_input)
    payload = {
        "hook_event_name": "PermissionRequest",
        "agent": "gemini",
        "session_id": str(data.get("session_id") or "default"),
        "cwd": data.get("cwd") or "",
        "tool_name": tool_name,
        "tool_input": trimmed,
        "truncated": truncated,
    }
    action, reason, _ = parse_decision(request(payload))
    if action in ("allow", "allow_always"):
        print(json.dumps({"decision": "allow"}, ensure_ascii=False))
    elif action == "deny":
        msg = reason or "已在 Zhun 中拒绝该操作"
        print(json.dumps({"decision": "deny", "reason": msg}, ensure_ascii=False))
    else:
        # Pass / timeout / offline -> empty JSON lets Gemini CLI proceed with normal native confirmation.
        print("{}")


def hook(agent="codex", agy_mode="standard"):
    try:
        body = sys.stdin.buffer.read(MAX_STDIN + 1)
        if len(body) > MAX_STDIN:
            if agent == "antigravity":
                print(json.dumps({"decision": "ask"}, ensure_ascii=False))
            elif agent == "cursor":
                print(json.dumps({"permission": "ask"}, ensure_ascii=False))
            elif agent == "gemini":
                print("{}")
            return
        data = json.loads(body)
        if not isinstance(data, dict):
            if agent == "antigravity":
                print(json.dumps({"decision": "ask"}, ensure_ascii=False))
            elif agent == "cursor":
                print(json.dumps({"permission": "ask"}, ensure_ascii=False))
            elif agent == "gemini":
                print("{}")
            return
        if agent == "antigravity":
            _hook_antigravity(data, agy_mode=agy_mode)
            return
        if agent == "cursor":
            _hook_cursor(data)
            return
        if agent == "gemini":
            _hook_gemini(data)
            return
        if data.get("hook_event_name") != "PermissionRequest":
            return
        # The installed adapter selects the source, never an incoming event field.
        payload = dict(data, agent=agent)
        if isinstance(payload.get("tool_input"), dict):
            trimmed, truncated = truncate_value(payload["tool_input"])
            payload["tool_input"] = trimmed
            if truncated:
                payload["truncated"] = True
        action, reason, answers = parse_decision(request(payload))
        if action in ("allow", "allow_always", "deny"):
            behavior = "allow" if action in ("allow", "allow_always") else "deny"
            decision = {"behavior": behavior}
            if behavior == "allow" and answers and isinstance(data.get("tool_input"), dict):
                updated_input = dict(data["tool_input"])
                updated_input["answers"] = answers
                decision["updatedInput"] = updated_input
            if action == "allow_always":
                suggestions = data.get("permission_suggestions")
                if isinstance(suggestions, list) and suggestions:
                    decision["updatedPermissions"] = suggestions
            if action == "deny" and reason:
                decision["message"] = reason
            output = {"decision": decision}
            if agent != "qwen":
                output["hookEventName"] = "PermissionRequest"
            print(json.dumps({"hookSpecificOutput": output}, ensure_ascii=False))
    except (ValueError, OSError):
        if agent == "antigravity":
            print(json.dumps({"decision": "ask"}, ensure_ascii=False))
        elif agent == "cursor":
            print(json.dumps({"permission": "ask"}, ensure_ascii=False))
        elif agent == "gemini":
            print("{}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Zhun — AI 工具统一审批服务与钩子入口")
    parser.add_argument("mode", choices=("serve", "demo", "hook", "config", "connect-workbuddy"))
    parser.add_argument("--agent", choices=("codex", "claude", "qwen", "workbuddy", "antigravity", "cursor", "gemini"), default="codex")
    parser.add_argument("--agy-mode", choices=("sandbox_only", "standard", "strict"), default="standard")
    parser.add_argument("--open", action="store_true", help="在本机默认浏览器打开演示页")
    parser.add_argument("--edition", choices=("global", "cn"), default="global")
    args = parser.parse_args()
    mode = args.mode
    if mode == "connect-workbuddy":
        if str(HERE) not in sys.path:
            sys.path.insert(0, str(HERE))
        import agents

        target = "workbuddy" if args.edition == "global" else "workbuddy-cn"
        try:
            agents.connect(target, HERE)
        except (OSError, ValueError, TypeError) as error:
            sys.exit("WorkBuddy 接入失败：" + str(error))
    elif mode == "hook":
        hook(args.agent, agy_mode=args.agy_mode)
    elif mode == "config":
        bridge = RUNTIME / "bridge" / "inbox.py"
        script = bridge if bridge.exists() else (HERE / "inbox.py")
        command = ["/usr/bin/python3", "-I", "-B", str(script), "hook"]
        if args.agent != "codex":
            command += ["--agent", args.agent]
        if args.agent == "antigravity" and args.agy_mode != "standard":
            command += ["--agy-mode", args.agy_mode]
        cmd = shlex.join(command)
        if args.agent == "antigravity":
            print(
                json.dumps(
                    {
                        "zhun": {
                            "enabled": True,
                            "PreToolUse": [
                                {
                                    "matcher": AGY_MODE_MATCHERS[args.agy_mode],
                                    "hooks": [{"type": "command", "command": cmd, "timeout": WAIT + 12}],
                                }
                            ],
                        }
                    },
                    indent=2,
                    ensure_ascii=False,
                )
            )
        else:
            entry = {"hooks": [{"type": "command", "command": cmd, "timeout": WAIT + 12}]}
            if args.agent == "workbuddy":
                entry["matcher"] = "*"
            print(json.dumps({"hooks": {"PermissionRequest": [entry]}}, indent=2, ensure_ascii=False))
    else:
        serve(mode == "demo", args.open)
