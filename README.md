# Zhun（准）

[English](README.md) · [简体中文](README.zh-CN.md)

**A native macOS menu bar approval hub for all your local AI coding agents.**

> **Why "Zhun"?** *Zhun* (`准`, pronounced *jwin*) is Chinese for **"approve" / "granted"** (as in *批准* / *准予*, not *accurate*) — a single decisive stamp for every action your AI agents ask to run.

Instead of hunting across terminal tabs, IDE windows, and desktop apps every time an AI agent asks for permission, **Zhun（准）** funnels approval requests from **Antigravity**, **Claude Code**, **Codex**, **Cursor**, **Gemini CLI**, **OpenCode 1.x**, **WorkBuddy**, and **Qwen Code** into a single frosted-glass macOS menu bar popover—built for fast keyboard review.

---

## Highlights

- **Native macOS Menu Bar UX**
  - Click the calligraphic 「准」 menu bar icon (or press `⌃⌥Z`, customizable or disableable in Settings) to open a frosted-glass popover anchored right beneath the icon.
  - **Pending Floating Pill**: Clicking outside while approvals are waiting folds the popover into a slim floating pill (with quick Allow, countdown, and click-to-expand) instead of vanishing into the menu bar, plus a 600ms click-outside grace window on auto-open.
  - Drag the header bar or click the pin icon to detach Zhun into a floating always-on-top window; click again to snap it back.
  - Instant bilingual UI (**Auto / 中文 / English**) switchable in Settings with zero restart.
  - Full keyboard workflow when focused: `⌘↩` Allow once · `⇧⌘↩` Always allow / accept suggestion · `⌘⌫` Deny · `⌥↩` Pass back to native client · `↑`/`↓` Switch cards · `⌘1`–`⌘4` Switch tabs · `Esc` Dismiss.
- **Beyond CLI Commands**
  - Renders tailored approval cards for **Shell commands** (with risk badges for `rm -rf`, `sudo`, `git push --force`, `BypassSandbox`, plus **custom high-risk keywords**), **File edits with inline Red/Green Diffs**, **MCP tools**, **Browser & web actions**, **Plan approvals**, and **Interactive questions**.
  - **Interactive Question & Plan Feedback**: Select options (single or multi-select) and type custom suggestions directly inside Zhun—forwarded back via Claude Code's `updatedInput.answers`, Antigravity's `PreToolUse` feedback, or `deny + message` for plan revisions.
  - **Smart Automation & Batch Review**: Optional **Auto-allow Read-only Commands** (strict single-command allowlist logged in History), **Batch Action Bar** when 2+ cards queue up (`Allow Safe` skips high-risk & questions automatically), **1-click Jump to Source App** & **Reveal in Finder**, and **Markdown Audit Export**.
  - **Permission Suggestions (`Always Allow`)**: Surfaces Claude Code `permission_suggestions` (`updatedPermissions`), OpenCode `always`, and Antigravity `permissionOverrides`.
- **Zero-Polling Event Push & Safe Fallback**
  - Event-driven pipe between the native SwiftUI app and local Unix socket daemon—zero idle polling.
  - Live 90-second countdown per card. If Zhun is closed, times out, or you hit **Pass (`⌥↩`)**, control returns cleanly to the agent's native prompt.
- **Local-First & Private by Design**
  - Zero telemetry, zero cloud sync, zero disk database. Optional GitHub Releases update check with one-click in-app download, SHA-256 + signature verification, atomic swap, and auto-restart (at most once every 24 hours; toggle off in Settings for 100% air-gapped offline use).
  - IPC uses a `0700` user-private Unix socket (`~/Library/Application Support/Zhun/zhun.sock`).
  - Approval history lives only in memory and clears on quit.
  - Automatically creates a one-time `.zhun.bak` backup before Zhun ever edits an existing agent config file.

---

## Supported Agents

Open the **Agents (接入)** tab inside Zhun to inspect connection status and **Connect / Update / Disconnect** with one click:

| Agent | Config Path | Scope & Notes |
|---|---|---|
| **Antigravity** | `~/.gemini/config/hooks.json` (or `AGY_CONFIG_DIR`) | Global `PreToolUse` hook with 3 selectable modes: **Lightweight** (bypass-sandbox/high-risk commands + questions), **Standard** (commands/questions/browser/MCP), **Strict** (`*` all non-read-only tools including file edits & custom tools). Start a new Antigravity conversation after connecting/updating. |
| **Claude Code** | `~/.claude/settings.json` (or `CLAUDE_CONFIG_DIR`) | All `PermissionRequest` events (Bash, Edit, MCP, `AskUserQuestion` interactive answers, `ExitPlanMode` plan review, `permission_suggestions`). |
| **Codex** | `~/.codex/hooks.json` (or `CODEX_HOME`) | Local Codex `PermissionRequest` hooks. Review and trust the hook in Codex Settings → Hooks after connecting. |
| **Cursor** | `~/.cursor/hooks.json` (or `CURSOR_CONFIG_DIR`) | Global `beforeShellExecution` & `beforeMCPExecution` hooks (`allow`, `deny` with message, `ask` fallback). |
| **Gemini CLI** | `~/.gemini/settings.json` (or `GEMINI_CLI_HOME`) | Global `BeforeTool` hook (`run_shell_command`, `write_file`, `replace`). |
| **OpenCode 1.x** | `$XDG_CONFIG_HOME/opencode/plugins/zhun.js` | Local server plugin (`once`, `always`, `reject`). Restart OpenCode server after install/update. |
| **WorkBuddy AI / WorkBuddy** | `~/.workbuddy-ai/settings.json` / `~/.workbuddy/settings.json` | Local `PermissionRequest` hooks (`matcher: "*"`). |
| **Qwen Code** | `~/.qwen/settings.json` | Local `PermissionRequest` hooks. |

All JSON hook agents point to a stable user bridge script at `~/Library/Application Support/Zhun/bridge/inbox.py` (auto-synced on app launch), so moving or upgrading `Zhun.app` never breaks your hooks.

---

## Install & Build

### Requirements
- macOS 13.0+ (Ventura, Sonoma, Sequoia, or newer)
- Xcode Command Line Tools (`xcode-select --install`) for building from source

### Build & Install Locally

```zsh
/bin/zsh Scripts/build-native.zsh
```

This compiles `Zhun.app` (including the native `.icns` icon and Retina menu bar template icons), ad-hoc signs it, and installs it to `~/Applications/Zhun.app`.

### Build Universal Release Package (`arm64` + `x86_64`)

```zsh
/bin/zsh Scripts/build-native.zsh --universal --dist dist
```

Outputs `dist/Zhun-macos-universal.zip` and `dist/Zhun-macos-universal.zip.sha256`.

> **Gatekeeper Note for Downloaded Releases**
> Pre-built `.zip` releases are ad-hoc signed (not notarized with a paid Apple Developer ID). If macOS warns that Zhun cannot be opened on first launch, either right-click → **Open**, run:
> ```zsh
> xattr -dr com.apple.quarantine ~/Applications/Zhun.app
> ```
> or build locally from source with `/bin/zsh Scripts/build-native.zsh`.

---

## Testing & Uninstall

Run all unit and end-to-end protocol tests:

```zsh
/usr/bin/python3 -B Tests/test_inbox.py
```

Optional local web protocol demo:

```zsh
/usr/bin/python3 -B Bridge/inbox.py demo --open
```

### Clean Uninstall
1. Open **Settings → Disconnect All Agents (断开全部接入)** in Zhun to cleanly remove all managed hooks (preserving your other hooks and `.zhun.bak` backups).
2. Quit Zhun, then remove `~/Applications/Zhun.app` and `~/Library/Application Support/Zhun`.

---

## Project Structure

```text
├── App/                  # Native SwiftUI + AppKit menu bar app
├── Bridge/               # Unix socket server, hook bridge, agent config manager & OpenCode plugin
├── Assets/               # Master app icon artwork, menu bar template icons & pure-Swift .icns generator
├── Scripts/              # Local & Universal Release build script
├── Tests/                # Unit & end-to-end protocol test suite
├── WebDemo/              # Optional browser UI for protocol debugging
└── .github/workflows/    # macOS CI & tagged GitHub Release automation
```

## License

[MIT](LICENSE)
