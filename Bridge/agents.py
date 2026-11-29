#!/usr/bin/env python3
"""Unified, atomic Agent hook & plugin integration manager for Zhun."""

import argparse
import json
import os
import shlex
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import inbox

BRIDGE_DIR = inbox.RUNTIME / "bridge"
BRIDGE_SCRIPT = BRIDGE_DIR / "inbox.py"
TIMEOUT = inbox.WAIT + 12

ANTIGRAVITY_MODES = inbox.AGY_MODE_MATCHERS
ANTIGRAVITY_MODE_LABELS = {
    "sandbox_only": "轻量（越沙箱/高危命令 + 提问）",
    "standard": "标准（命令/提问/浏览器/MCP）",
    "strict": "严格（全量非只读工具）",
}
ANTIGRAVITY_MATCHER = ANTIGRAVITY_MODES["standard"]

AGENT_SPECS = [
    {
        "id": "antigravity",
        "name": "Antigravity",
        "subtitle": "全局 PreToolUse 钩子（~/.gemini/config/hooks.json · 新建对话生效）",
        "kind": "antigravity_hook",
        "hook_agent": "antigravity",
        "matcher": ANTIGRAVITY_MATCHER,
    },
    {
        "id": "claude",
        "name": "Claude Code",
        "subtitle": "本地 Claude Code 与桌面 Code 本地模式",
        "kind": "json_hook",
        "hook_agent": "claude",
        "matcher": None,
    },
    {
        "id": "codex",
        "name": "Codex",
        "subtitle": "本地 Codex 会话（接入后需到设置 → Hooks 审阅信任）",
        "kind": "json_hook",
        "hook_agent": "codex",
        "matcher": None,
    },
    {
        "id": "cursor",
        "name": "Cursor",
        "subtitle": "全局 hooks.json（beforeShellExecution / beforeMCPExecution）",
        "kind": "cursor_hook",
        "hook_agent": "cursor",
        "matcher": None,
    },
    {
        "id": "gemini",
        "name": "Gemini CLI",
        "subtitle": "全局 BeforeTool 钩子（~/.gemini/settings.json）",
        "kind": "gemini_hook",
        "hook_agent": "gemini",
        "matcher": "run_shell_command|write_file|replace",
    },
    {
        "id": "workbuddy",
        "name": "WorkBuddy AI",
        "subtitle": "国际版（~/.workbuddy-ai/settings.json）",
        "kind": "json_hook",
        "hook_agent": "workbuddy",
        "matcher": "*",
    },
    {
        "id": "workbuddy-cn",
        "name": "WorkBuddy",
        "subtitle": "国内版（~/.workbuddy/settings.json）",
        "kind": "json_hook",
        "hook_agent": "workbuddy",
        "matcher": "*",
    },
    {
        "id": "qwen",
        "name": "Qwen Code",
        "subtitle": "支持原生命令钩子的 Qwen Code 版本",
        "kind": "json_hook",
        "hook_agent": "qwen",
        "matcher": None,
    },
    {
        "id": "opencode",
        "name": "OpenCode 1.x",
        "subtitle": "本地 OpenCode 1.x 服务插件（重启服务后生效）",
        "kind": "opencode_plugin",
        "hook_agent": "opencode",
        "matcher": None,
    },
]

SPEC_BY_ID = {spec["id"]: spec for spec in AGENT_SPECS}


def _bridge_dir():
    return inbox.RUNTIME / "bridge"


def _bridge_script():
    return _bridge_dir() / "inbox.py"


def _agent_config_path(agent_id):
    home = Path.home()
    env = os.environ
    if agent_id == "antigravity":
        base = Path(env["AGY_CONFIG_DIR"]) if env.get("AGY_CONFIG_DIR") else home / ".gemini" / "config"
        return base / "hooks.json"
    if agent_id == "cursor":
        base = Path(env["CURSOR_CONFIG_DIR"]) if env.get("CURSOR_CONFIG_DIR") else home / ".cursor"
        return base / "hooks.json"
    if agent_id == "gemini":
        base = Path(env["GEMINI_CLI_HOME"]) if env.get("GEMINI_CLI_HOME") else home / ".gemini"
        return base / "settings.json"
    if agent_id == "codex":
        base = Path(env["CODEX_HOME"]) if env.get("CODEX_HOME") else home / ".codex"
        return base / "hooks.json"
    if agent_id == "claude":
        base = Path(env["CLAUDE_CONFIG_DIR"]) if env.get("CLAUDE_CONFIG_DIR") else home / ".claude"
        return base / "settings.json"
    if agent_id == "workbuddy":
        base = Path(env["WORKBUDDY_CONFIG_DIR"]) if env.get("WORKBUDDY_CONFIG_DIR") else home / ".workbuddy-ai"
        return base / "settings.json"
    if agent_id == "workbuddy-cn":
        base = Path(env["WORKBUDDY_CONFIG_DIR"]) if env.get("WORKBUDDY_CONFIG_DIR") else home / ".workbuddy"
        return base / "settings.json"
    if agent_id == "qwen":
        return home / ".qwen" / "settings.json"
    if agent_id == "opencode":
        base = Path(env["XDG_CONFIG_HOME"]) if env.get("XDG_CONFIG_HOME") else home / ".config"
        return base / "opencode" / "plugins" / "zhun.js"
    raise ValueError(f"未知的 Agent: {agent_id}")


def _legacy_opencode_paths():
    home = Path.home()
    env = os.environ
    base = Path(env["XDG_CONFIG_HOME"]) if env.get("XDG_CONFIG_HOME") else home / ".config"
    plugins = base / "opencode" / "plugins"
    return [plugins / "ack.js", plugins / "approval-desk.js"]


def _expected_command(spec, mode="standard"):
    args = ["/usr/bin/python3", "-I", "-B", str(_bridge_script()), "hook"]
    if spec["hook_agent"] != "codex":
        args += ["--agent", spec["hook_agent"]]
    if spec["kind"] == "antigravity_hook" and mode in ANTIGRAVITY_MODES and mode != "standard":
        args += ["--agy-mode", mode]
    return shlex.join(args)


def _is_managed_command(cmd):
    """Detect current Zhun bridge commands and legacy Ack / 审批台.app / approval-inbox hook commands."""
    if not isinstance(cmd, str):
        return False
    try:
        tokens = shlex.split(cmd)
    except ValueError:
        return False
    if "hook" not in tokens:
        return False
    here_script = str((HERE / "inbox.py").resolve()).replace("\\", "/")
    bridge_script = str(_bridge_script()).replace("\\", "/")
    for token in tokens:
        if Path(token).name != "inbox.py":
            continue
        normalized = token.replace("\\", "/")
        if normalized in (here_script, bridge_script):
            return True
        if any(
            marker in normalized
            for marker in (
                "/Library/Application Support/Zhun/",
                "Zhun.app/Contents/Resources/",
                "/Library/Application Support/Ack/",
                "Ack.app/Contents/Resources/",
                "审批台.app/Contents/Resources/",
                "approval-inbox/",
                "/bridge/inbox.py",
            )
        ):
            return True
    return False


def _is_our_opencode_file(path):
    try:
        text = path.read_text(encoding="utf-8", errors="ignore")
    except OSError:
        return False
    return (
        "ZhunPlugin" in text
        or "AckPlugin" in text
        or "ApprovalDesk" in text
        or "Application Support/Zhun/zhun.sock" in text
        or "Application Support/Ack/ack.sock" in text
        or "Application Support/ApprovalInbox/inbox.sock" in text
    )


_UNSET = object()


def _backup_if_needed(path, old_bytes):
    """Preserve a one-time .zhun.bak snapshot before Zhun first edits an existing user config."""
    if old_bytes is None:
        return
    backup = path.with_name(path.name + ".zhun.bak")
    legacy_backup = path.with_name(path.name + ".ack.bak")
    if backup.exists() or backup.is_symlink() or legacy_backup.exists():
        return
    _atomic_write_bytes(backup, old_bytes)


def _atomic_write_bytes(path, payload, expected_old=_UNSET):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stage:
        tmp = Path(stage.name)
        try:
            stage.write(payload)
            stage.flush()
            if expected_old is not _UNSET:
                current = path.read_bytes() if path.exists() else None
                if current != expected_old:
                    raise ValueError("配置文件已在其他程序中修改，请重试")
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def sync_bridge(source_dir=None):
    """Install or refresh the stable bridge script at ~/Library/Application Support/Zhun/bridge/inbox.py."""
    src_root = Path(source_dir) if source_dir else HERE
    src = src_root / "inbox.py"
    if not src.exists():
        raise FileNotFoundError(f"缺少核心脚本：{src}")
    inbox.ensure_runtime_dir()
    bdir = _bridge_dir()
    bdir.mkdir(mode=0o700, parents=True, exist_ok=True)
    dest = _bridge_script()
    if dest.is_symlink():
        raise ValueError("桥接脚本路径是符号链接，拒绝写入")
    data = src.read_bytes()
    if not dest.exists() or dest.read_bytes() != data:
        _atomic_write_bytes(dest, data)
    # Also refresh legacy Ack bridge script if present so already-open sessions seamlessly forward to Zhun.
    legacy_bridge = inbox.RUNTIME.parent / "Ack" / "bridge" / "inbox.py"
    if legacy_bridge.exists() and not legacy_bridge.is_symlink():
        try:
            if legacy_bridge.read_bytes() != data:
                _atomic_write_bytes(legacy_bridge, data)
        except OSError:
            pass
    return str(dest)


def _read_json_config(path):
    if path.is_symlink():
        raise ValueError("配置文件是符号链接，请在目标文件中手动配置")
    if not path.exists():
        return None, {}
    raw = path.read_bytes()
    if not raw.strip():
        return raw, {}
    parsed = json.loads(raw.decode("utf-8"))
    if not isinstance(parsed, dict):
        raise ValueError("配置文件根节点不是 JSON 对象")
    return raw, parsed


def _inspect_json_agent(spec, path):
    if path.is_symlink():
        return "error", "配置文件是符号链接，请手动管理"
    if not path.exists():
        return "not_connected", "未配置"
    try:
        _, root = _read_json_config(path)
    except (OSError, ValueError) as exc:
        return "error", f"配置读取失败：{exc}"

    hooks = root.get("hooks")
    if not isinstance(hooks, dict):
        return "not_connected", "未配置"
    entries = hooks.get("PermissionRequest")
    if not isinstance(entries, list):
        return "not_connected", "未配置"

    expected = _expected_command(spec)
    exact_matches = 0
    legacy_matches = 0
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        hook_list = entry.get("hooks")
        if not isinstance(hook_list, list):
            continue
        for item in hook_list:
            if not isinstance(item, dict) or item.get("type") != "command":
                continue
            cmd = item.get("command")
            if cmd == expected:
                exact_matches += 1
            elif _is_managed_command(cmd):
                legacy_matches += 1

    if exact_matches == 1 and legacy_matches == 0:
        if not _bridge_script().exists():
            return "needs_update", "桥接脚本缺失，点击更新可修复"
        return "connected", "已接入"
    if exact_matches > 1 or legacy_matches > 0:
        return "needs_update", "检测到旧版或重复钩子，点击更新可自动迁移清理"
    return "not_connected", "未配置"


def _inspect_opencode(path, source_dir):
    legacies = _legacy_opencode_paths()
    plugin_src = Path(source_dir) / "zhun.js"
    if path.is_symlink():
        return "error", "插件文件是符号链接，请手动管理"
    has_legacy = any(p.exists() and not p.is_symlink() and _is_our_opencode_file(p) for p in legacies)
    if not path.exists():
        if has_legacy:
            return "needs_update", "检测到旧版插件，点击更新可迁移至 zhun.js"
        return "not_connected", "未配置"
    if has_legacy:
        return "needs_update", "检测到新旧插件并存，点击更新可清理旧版避免重复弹窗"
    if plugin_src.exists():
        try:
            if path.read_bytes() != plugin_src.read_bytes():
                return "needs_update", "插件有新版本，点击更新"
        except OSError as exc:
            return "error", f"插件读取失败：{exc}"
    return "connected", "已接入"


def _inspect_antigravity(spec, path):
    if path.is_symlink():
        return "error", "配置文件是符号链接，请手动管理", "standard"
    if not path.exists():
        return "not_connected", "未配置", "standard"
    try:
        _, root = _read_json_config(path)
    except (OSError, ValueError) as exc:
        return "error", f"配置读取失败：{exc}", "standard"

    valid_pairs = {
        (_expected_command(spec, mode=m), matcher): m
        for m, matcher in ANTIGRAVITY_MODES.items()
    }
    exact_matches = 0
    legacy_matches = 0
    disabled_match = False
    detected_mode = "standard"

    for _, named_hook in root.items():
        if not isinstance(named_hook, dict):
            continue
        is_disabled = named_hook.get("enabled") is False
        entries = named_hook.get("PreToolUse")
        if not isinstance(entries, list):
            continue
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            hook_list = entry.get("hooks")
            if not isinstance(hook_list, list):
                continue
            matcher = entry.get("matcher")
            for item in hook_list:
                if not isinstance(item, dict):
                    continue
                if item.get("type") not in (None, "command"):
                    continue
                cmd = item.get("command")
                matched_mode = valid_pairs.get((cmd, matcher))
                if matched_mode is not None:
                    detected_mode = matched_mode
                    if is_disabled:
                        disabled_match = True
                    else:
                        exact_matches += 1
                elif _is_managed_command(cmd):
                    legacy_matches += 1

    if disabled_match and exact_matches == 0:
        return "needs_update", "钩子已被禁用，点击更新可重新启用", detected_mode
    if exact_matches == 1 and legacy_matches == 0:
        if not _bridge_script().exists():
            return "needs_update", "桥接脚本缺失，点击更新可修复", detected_mode
        label = ANTIGRAVITY_MODE_LABELS.get(detected_mode, detected_mode)
        return "connected", f"已接入 · {label}", detected_mode
    if exact_matches > 1 or legacy_matches > 0:
        return "needs_update", "检测到旧版或重复规则，点击更新可自动迁移", detected_mode
    return "not_connected", "未配置", "standard"


CURSOR_EVENTS = ("beforeShellExecution", "beforeMCPExecution")


def _inspect_cursor(spec, path):
    if path.is_symlink():
        return "error", "配置文件是符号链接，请手动管理"
    if not path.exists():
        return "not_connected", "未配置"
    try:
        _, root = _read_json_config(path)
    except (OSError, ValueError) as exc:
        return "error", f"配置读取失败：{exc}"

    hooks = root.get("hooks")
    if not isinstance(hooks, dict):
        return "not_connected", "未配置"
    expected = _expected_command(spec)
    exact_events = 0
    legacy_matches = 0
    for ev in CURSOR_EVENTS:
        entries = hooks.get(ev)
        if not isinstance(entries, list):
            continue
        ev_exact = 0
        for item in entries:
            if not isinstance(item, dict):
                continue
            cmd = item.get("command")
            if cmd == expected:
                ev_exact += 1
            elif _is_managed_command(cmd):
                legacy_matches += 1
        if ev_exact == 1:
            exact_events += 1
        elif ev_exact > 1:
            legacy_matches += 1
    if exact_events == len(CURSOR_EVENTS) and legacy_matches == 0:
        if not _bridge_script().exists():
            return "needs_update", "桥接脚本缺失，点击更新可修复"
        return "connected", "已接入"
    if exact_events > 0 or legacy_matches > 0:
        return "needs_update", "检测到旧版或部分配置，点击更新可补全"
    return "not_connected", "未配置"


def _inspect_gemini(spec, path):
    if path.is_symlink():
        return "error", "配置文件是符号链接，请手动管理"
    if not path.exists():
        return "not_connected", "未配置"
    try:
        _, root = _read_json_config(path)
    except (OSError, ValueError) as exc:
        return "error", f"配置读取失败：{exc}"

    hooks = root.get("hooks")
    if not isinstance(hooks, dict):
        return "not_connected", "未配置"
    entries = hooks.get("BeforeTool")
    if not isinstance(entries, list):
        return "not_connected", "未配置"
    expected = _expected_command(spec)
    exact_matches = 0
    legacy_matches = 0
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        hook_list = entry.get("hooks")
        if not isinstance(hook_list, list):
            continue
        for item in hook_list:
            if not isinstance(item, dict) or item.get("type") not in (None, "command"):
                continue
            cmd = item.get("command")
            if cmd == expected:
                exact_matches += 1
            elif _is_managed_command(cmd):
                legacy_matches += 1
    if exact_matches == 1 and legacy_matches == 0:
        if not _bridge_script().exists():
            return "needs_update", "桥接脚本缺失，点击更新可修复"
        return "connected", "已接入"
    if exact_matches > 1 or legacy_matches > 0:
        return "needs_update", "检测到旧版或重复钩子，点击更新可自动迁移清理"
    return "not_connected", "未配置"


def status_all(source_dir=None):
    src_root = Path(source_dir) if source_dir else HERE
    results = []
    for spec in AGENT_SPECS:
        path = _agent_config_path(spec["id"])
        mode = ""
        if spec["kind"] == "opencode_plugin":
            status, detail = _inspect_opencode(path, src_root)
        elif spec["kind"] == "antigravity_hook":
            status, detail, mode = _inspect_antigravity(spec, path)
        elif spec["kind"] == "cursor_hook":
            status, detail = _inspect_cursor(spec, path)
        elif spec["kind"] == "gemini_hook":
            status, detail = _inspect_gemini(spec, path)
        else:
            status, detail = _inspect_json_agent(spec, path)
        results.append(
            {
                "id": spec["id"],
                "name": spec["name"],
                "subtitle": spec["subtitle"],
                "config_path": str(path),
                "status": status,
                "detail": detail,
                "mode": mode,
            }
        )
    return results


def connect(agent_id, source_dir=None, mode="standard"):
    if agent_id not in SPEC_BY_ID:
        raise ValueError(f"未知的 Agent: {agent_id}")
    spec = SPEC_BY_ID[agent_id]
    src_root = Path(source_dir) if source_dir else HERE
    path = _agent_config_path(agent_id)

    if spec["kind"] == "opencode_plugin":
        plugin_src = src_root / "zhun.js"
        if not plugin_src.exists():
            raise FileNotFoundError(f"缺少 OpenCode 插件文件：{plugin_src}")
        if path.is_symlink():
            raise ValueError("目标插件路径是符号链接，拒绝覆盖")
        if path.exists() and not _is_our_opencode_file(path):
            raise ValueError("目标位置已存在非 Zhun 创建的 zhun.js，请先手动备份")
        _atomic_write_bytes(path, plugin_src.read_bytes())
        for legacy in _legacy_opencode_paths():
            if legacy.exists() and not legacy.is_symlink() and _is_our_opencode_file(legacy):
                legacy.unlink(missing_ok=True)
        return {
            "id": agent_id,
            "status": "connected",
            "message": "OpenCode 插件已就绪，重启本地 OpenCode 服务后生效。",
            "config_path": str(path),
        }

    if spec["kind"] == "antigravity_hook":
        if mode not in ANTIGRAVITY_MODES:
            raise ValueError(f"未知的 Antigravity 拦截模式: {mode}")
        sync_bridge(src_root)
        old_bytes, root = _read_json_config(path)
        _backup_if_needed(path, old_bytes)
        for hook_name in list(root.keys()):
            named_hook = root.get(hook_name)
            if not isinstance(named_hook, dict):
                continue
            entries = named_hook.get("PreToolUse")
            if not isinstance(entries, list):
                continue
            cleaned_entries = []
            for entry in entries:
                if not isinstance(entry, dict) or not isinstance(entry.get("hooks"), list):
                    cleaned_entries.append(entry)
                    continue
                remaining = [
                    h for h in entry["hooks"]
                    if not (
                        isinstance(h, dict)
                        and h.get("type") in (None, "command")
                        and _is_managed_command(h.get("command"))
                    )
                ]
                if remaining:
                    new_entry = dict(entry)
                    new_entry["hooks"] = remaining
                    cleaned_entries.append(new_entry)
            if cleaned_entries:
                named_hook["PreToolUse"] = cleaned_entries
            else:
                named_hook.pop("PreToolUse", None)
                other_events = [k for k in named_hook.keys() if k != "enabled"]
                if not other_events:
                    root.pop(hook_name, None)

        root["zhun"] = {
            "enabled": True,
            "PreToolUse": [
                {
                    "matcher": ANTIGRAVITY_MODES[mode],
                    "hooks": [
                        {
                            "type": "command",
                            "command": _expected_command(spec, mode=mode),
                            "timeout": TIMEOUT,
                        }
                    ],
                }
            ],
        }
        encoded = (json.dumps(root, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(path, encoded, expected_old=old_bytes)
        return {
            "id": agent_id,
            "status": "connected",
            "mode": mode,
            "message": f"Antigravity 已切换为「{ANTIGRAVITY_MODE_LABELS[mode]}」，新建对话生效。",
            "config_path": str(path),
        }

    if spec["kind"] == "cursor_hook":
        sync_bridge(src_root)
        old_bytes, root = _read_json_config(path)
        _backup_if_needed(path, old_bytes)
        root.setdefault("version", 1)
        hooks = root.get("hooks")
        if hooks is None:
            hooks = {}
            root["hooks"] = hooks
        if not isinstance(hooks, dict):
            raise ValueError("Cursor 配置中的 hooks 字段格式无法识别")
        expected = _expected_command(spec)
        for ev in CURSOR_EVENTS:
            entries = hooks.get(ev)
            if entries is None:
                entries = []
            if not isinstance(entries, list):
                raise ValueError(f"Cursor {ev} 配置格式无法识别")
            cleaned = [
                e for e in entries
                if not (isinstance(e, dict) and _is_managed_command(e.get("command")))
            ]
            cleaned.append({"command": expected, "timeout": TIMEOUT})
            hooks[ev] = cleaned
        encoded = (json.dumps(root, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(path, encoded, expected_old=old_bytes)
        return {
            "id": agent_id,
            "status": "connected",
            "message": "Cursor 钩子已配置（~/.cursor/hooks.json），新会话生效。",
            "config_path": str(path),
        }

    if spec["kind"] == "gemini_hook":
        sync_bridge(src_root)
        old_bytes, root = _read_json_config(path)
        _backup_if_needed(path, old_bytes)
        hooks = root.get("hooks")
        if hooks is None:
            hooks = {}
            root["hooks"] = hooks
        if not isinstance(hooks, dict):
            raise ValueError("Gemini CLI 配置中的 hooks 字段格式无法识别")
        entries = hooks.get("BeforeTool")
        if entries is None:
            entries = []
        if not isinstance(entries, list) or any(not isinstance(e, dict) for e in entries):
            raise ValueError("Gemini CLI BeforeTool 配置格式无法识别")
        cleaned = []
        for entry in entries:
            hook_list = entry.get("hooks")
            if not isinstance(hook_list, list):
                cleaned.append(entry)
                continue
            remaining = [
                h for h in hook_list
                if not (isinstance(h, dict) and h.get("type") in (None, "command") and _is_managed_command(h.get("command")))
            ]
            if remaining:
                new_entry = dict(entry)
                new_entry["hooks"] = remaining
                cleaned.append(new_entry)
        cleaned.append(
            {
                "matcher": spec["matcher"],
                "hooks": [
                    {
                        "name": "zhun",
                        "type": "command",
                        "command": _expected_command(spec),
                        "timeout": TIMEOUT * 1000,
                    }
                ],
            }
        )
        hooks["BeforeTool"] = cleaned
        encoded = (json.dumps(root, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(path, encoded, expected_old=old_bytes)
        return {
            "id": agent_id,
            "status": "connected",
            "message": "Gemini CLI 钩子已配置（~/.gemini/settings.json），新会话生效。",
            "config_path": str(path),
        }

    sync_bridge(src_root)
    old_bytes, root = _read_json_config(path)
    _backup_if_needed(path, old_bytes)
    hooks = root.get("hooks")
    if hooks is None:
        hooks = {}
        root["hooks"] = hooks
    if not isinstance(hooks, dict):
        raise ValueError("配置中的 hooks 字段格式无法识别")

    entries = hooks.get("PermissionRequest")
    if entries is None:
        entries = []
    if not isinstance(entries, list) or any(not isinstance(e, dict) for e in entries):
        raise ValueError("PermissionRequest 配置格式无法识别")

    cleaned = []
    for entry in entries:
        hook_list = entry.get("hooks")
        if not isinstance(hook_list, list):
            cleaned.append(entry)
            continue
        remaining = [
            h for h in hook_list
            if not (isinstance(h, dict) and h.get("type") == "command" and _is_managed_command(h.get("command")))
        ]
        if remaining:
            new_entry = dict(entry)
            new_entry["hooks"] = remaining
            cleaned.append(new_entry)

    new_hook_entry = {
        "hooks": [
            {
                "type": "command",
                "command": _expected_command(spec),
                "timeout": TIMEOUT,
            }
        ]
    }
    if spec["matcher"] is not None:
        new_hook_entry["matcher"] = spec["matcher"]
    cleaned.append(new_hook_entry)
    hooks["PermissionRequest"] = cleaned

    encoded = (json.dumps(root, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    _atomic_write_bytes(path, encoded, expected_old=old_bytes)

    msg = (
        "Codex 钩子已配置，请到 Codex 设置 → Hooks 审阅并信任后生效。"
        if agent_id == "codex"
        else f"{spec['name']} 钩子已配置，新会话生效。"
    )
    return {
        "id": agent_id,
        "status": "connected",
        "message": msg,
        "config_path": str(path),
    }


def disconnect(agent_id):
    if agent_id not in SPEC_BY_ID:
        raise ValueError(f"未知的 Agent: {agent_id}")
    spec = SPEC_BY_ID[agent_id]
    path = _agent_config_path(agent_id)

    if spec["kind"] == "opencode_plugin":
        removed = False
        if path.exists() and not path.is_symlink() and _is_our_opencode_file(path):
            path.unlink(missing_ok=True)
            removed = True
        for legacy in _legacy_opencode_paths():
            if legacy.exists() and not legacy.is_symlink() and _is_our_opencode_file(legacy):
                legacy.unlink(missing_ok=True)
                removed = True
        return {
            "id": agent_id,
            "status": "not_connected",
            "message": "已移除 OpenCode 插件，重启本地服务后生效。" if removed else "OpenCode 未检测到 Zhun 插件。",
            "config_path": str(path),
        }

    if spec["kind"] == "antigravity_hook":
        if not path.exists():
            return {
                "id": agent_id,
                "status": "not_connected",
                "message": "Antigravity 当前未接入。",
                "config_path": str(path),
            }
        old_bytes, root = _read_json_config(path)
        removed_count = 0
        for hook_name in list(root.keys()):
            named_hook = root.get(hook_name)
            if not isinstance(named_hook, dict):
                continue
            entries = named_hook.get("PreToolUse")
            if not isinstance(entries, list):
                continue
            cleaned_entries = []
            for entry in entries:
                if not isinstance(entry, dict) or not isinstance(entry.get("hooks"), list):
                    cleaned_entries.append(entry)
                    continue
                remaining = []
                for h in entry["hooks"]:
                    if (
                        isinstance(h, dict)
                        and h.get("type") in (None, "command")
                        and _is_managed_command(h.get("command"))
                    ):
                        removed_count += 1
                    else:
                        remaining.append(h)
                if remaining:
                    new_entry = dict(entry)
                    new_entry["hooks"] = remaining
                    cleaned_entries.append(new_entry)
            if cleaned_entries:
                named_hook["PreToolUse"] = cleaned_entries
            else:
                named_hook.pop("PreToolUse", None)
                other_events = [k for k in named_hook.keys() if k != "enabled"]
                if not other_events:
                    root.pop(hook_name, None)
        if removed_count == 0:
            return {
                "id": agent_id,
                "status": "not_connected",
                "message": "Antigravity 中未找到 Zhun 钩子。",
                "config_path": str(path),
            }
        encoded = (json.dumps(root, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(path, encoded, expected_old=old_bytes)
        return {
            "id": agent_id,
            "status": "not_connected",
            "message": "已断开 Antigravity，新工具调用生效。",
            "config_path": str(path),
        }

    if spec["kind"] == "cursor_hook":
        if not path.exists():
            return {"id": agent_id, "status": "not_connected", "message": "Cursor 当前未接入。", "config_path": str(path)}
        old_bytes, root = _read_json_config(path)
        hooks = root.get("hooks")
        if not isinstance(hooks, dict):
            return {"id": agent_id, "status": "not_connected", "message": "Cursor 中未找到 Zhun 钩子。", "config_path": str(path)}
        removed_count = 0
        for ev in CURSOR_EVENTS:
            entries = hooks.get(ev)
            if not isinstance(entries, list):
                continue
            remaining = []
            for e in entries:
                if isinstance(e, dict) and _is_managed_command(e.get("command")):
                    removed_count += 1
                else:
                    remaining.append(e)
            if remaining:
                hooks[ev] = remaining
            else:
                hooks.pop(ev, None)
        if removed_count == 0:
            return {"id": agent_id, "status": "not_connected", "message": "Cursor 中未找到 Zhun 钩子。", "config_path": str(path)}
        encoded = (json.dumps(root, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(path, encoded, expected_old=old_bytes)
        return {"id": agent_id, "status": "not_connected", "message": "已断开 Cursor，新会话生效。", "config_path": str(path)}

    if spec["kind"] == "gemini_hook":
        if not path.exists():
            return {"id": agent_id, "status": "not_connected", "message": "Gemini CLI 当前未接入。", "config_path": str(path)}
        old_bytes, root = _read_json_config(path)
        hooks = root.get("hooks")
        if not isinstance(hooks, dict) or not isinstance(hooks.get("BeforeTool"), list):
            return {"id": agent_id, "status": "not_connected", "message": "Gemini CLI 中未找到 Zhun 钩子。", "config_path": str(path)}
        cleaned = []
        removed_count = 0
        for entry in hooks["BeforeTool"]:
            if not isinstance(entry, dict) or not isinstance(entry.get("hooks"), list):
                cleaned.append(entry)
                continue
            remaining = []
            for h in entry["hooks"]:
                if isinstance(h, dict) and h.get("type") in (None, "command") and _is_managed_command(h.get("command")):
                    removed_count += 1
                else:
                    remaining.append(h)
            if remaining:
                new_entry = dict(entry)
                new_entry["hooks"] = remaining
                cleaned.append(new_entry)
        if removed_count == 0:
            return {"id": agent_id, "status": "not_connected", "message": "Gemini CLI 中未找到 Zhun 钩子。", "config_path": str(path)}
        if cleaned:
            hooks["BeforeTool"] = cleaned
        else:
            hooks.pop("BeforeTool", None)
            if not hooks:
                root.pop("hooks", None)
        encoded = (json.dumps(root, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(path, encoded, expected_old=old_bytes)
        return {"id": agent_id, "status": "not_connected", "message": "已断开 Gemini CLI，新会话生效。", "config_path": str(path)}

    if not path.exists():
        return {
            "id": agent_id,
            "status": "not_connected",
            "message": f"{spec['name']} 当前未接入。",
            "config_path": str(path),
        }

    old_bytes, root = _read_json_config(path)
    hooks = root.get("hooks")
    if not isinstance(hooks, dict) or not isinstance(hooks.get("PermissionRequest"), list):
        return {
            "id": agent_id,
            "status": "not_connected",
            "message": f"{spec['name']} 中未找到 Zhun 钩子。",
            "config_path": str(path),
        }

    entries = hooks["PermissionRequest"]
    cleaned = []
    removed_count = 0
    for entry in entries:
        if not isinstance(entry, dict) or not isinstance(entry.get("hooks"), list):
            cleaned.append(entry)
            continue
        remaining = []
        for h in entry["hooks"]:
            if isinstance(h, dict) and h.get("type") == "command" and _is_managed_command(h.get("command")):
                removed_count += 1
            else:
                remaining.append(h)
        if remaining:
            new_entry = dict(entry)
            new_entry["hooks"] = remaining
            cleaned.append(new_entry)

    if removed_count == 0:
        return {
            "id": agent_id,
            "status": "not_connected",
            "message": f"{spec['name']} 中未找到 Zhun 钩子。",
            "config_path": str(path),
        }

    if cleaned:
        hooks["PermissionRequest"] = cleaned
    else:
        hooks.pop("PermissionRequest", None)
        if not hooks:
            root.pop("hooks", None)

    encoded = (json.dumps(root, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    _atomic_write_bytes(path, encoded, expected_old=old_bytes)
    return {
        "id": agent_id,
        "status": "not_connected",
        "message": f"已断开 {spec['name']}，重新打开会话后生效。",
        "config_path": str(path),
    }


def disconnect_all(source_dir=None):
    disconnected = []
    for entry in status_all(source_dir):
        if entry["status"] in ("connected", "needs_update"):
            disconnect(entry["id"])
            disconnected.append(entry["name"])
    if not disconnected:
        return {"count": 0, "message": "当前没有已接入的 Agent。"}
    return {
        "count": len(disconnected),
        "agents": disconnected,
        "message": f"已断开全部 {len(disconnected)} 个 Agent（" + "、".join(disconnected) + "）。",
    }


def main():
    parser = argparse.ArgumentParser(description="Zhun Agent 接入管理")
    parser.add_argument("action", choices=("status", "connect", "disconnect", "disconnect-all", "sync-bridge"))
    parser.add_argument("--agent", choices=tuple(SPEC_BY_ID.keys()))
    parser.add_argument("--mode", choices=tuple(ANTIGRAVITY_MODES.keys()), default="standard")
    parser.add_argument("--source", default=str(HERE))
    args = parser.parse_args()
    try:
        if args.action == "sync-bridge":
            path = sync_bridge(args.source)
            print(json.dumps({"ok": True, "bridge": path}, ensure_ascii=False))
        elif args.action == "status":
            print(json.dumps({"ok": True, "agents": status_all(args.source)}, ensure_ascii=False))
        elif args.action == "connect":
            if not args.agent:
                raise ValueError("需要指定 --agent")
            res = connect(args.agent, args.source, mode=args.mode)
            print(json.dumps({"ok": True, "result": res, "agents": status_all(args.source)}, ensure_ascii=False))
        elif args.action == "disconnect":
            if not args.agent:
                raise ValueError("需要指定 --agent")
            res = disconnect(args.agent)
            print(json.dumps({"ok": True, "result": res, "agents": status_all(args.source)}, ensure_ascii=False))
        elif args.action == "disconnect-all":
            res = disconnect_all(args.source)
            print(json.dumps({"ok": True, "result": res, "agents": status_all(args.source)}, ensure_ascii=False))
    except (OSError, ValueError, TypeError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        sys.exit(1)


if __name__ == "__main__":
    main()
