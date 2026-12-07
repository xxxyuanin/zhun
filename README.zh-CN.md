# Zhun（准）

[English](README.md) · [简体中文](README.zh-CN.md)

> **Zhun** 取自中文 **「准」** 的拼音，意为 **「批准 / 准予」（approve / granted）**——给 AI 的每一次敏感操作盖下干脆利落的「准」字印。

将本机多个 AI 编程工具发起的操作审批汇聚到同一处 macOS 原生菜单栏毛玻璃面板中，键盘一处批完。

---

## 核心特性

- **原生 macOS 菜单栏交互**
  - **左键**菜单栏「准」字图标（或全局快捷键，默认 `⌃⌥Z`，支持在「设置」中自定义录制或停用）：在图标正下方轻巧展开/收起毛玻璃面板，点面板外部自动收起。
  - **右键**菜单栏图标：快捷切换自动展开、提示音、悬浮固定、发送示例或退出。
  - **中英文界面即时切换**：支持「跟随系统 / 中文 / English」无缝切换，无需重启。
  - **待批迷你悬浮条**：队列有待审批项时点击窗外不再直接藏进菜单栏，而是折叠成紧凑悬浮条（支持一键允许、倒计时与点击展开，新请求自动弹出后附带 600ms 防误触保护；可在设置/右键菜单随时切换）。
  - **拖拽顶栏 / 图钉固定**：脱离菜单栏成为独立置顶悬浮窗；取消固定后一键吸附归位。
  - **全键盘审批**（面板聚焦时）：
    - `⌘↩` 允许本次 / 批准方案
    - `⇧⌘↩` 始终允许 / 采纳权限建议（当来源支持时）
    - `⌘⌫` 拒绝
    - `⌥↩` 交回原客户端处理（不等待 90 秒超时）
    - `↑` / `↓` 切换待批卡片 · `⌘1`–`⌘4` 切换标签页 · `Esc` 收起
- **不止命令行：红绿 Diff、交互式建议与自动化**
  - 自动识别 **终端命令**（高亮 `rm -rf`、`sudo`、`git push --force`、`BypassSandbox` 及**自定义高危关键词**）、**文件修改红删/绿增 Diff**、**MCP 外部工具**、**浏览器与网络操作**、**方案审批** 与 **询问建议**。
  - **框内直接点选建议与填写意见**：针对 `AskUserQuestion` / `ask_question` 等询问卡片，直接在面板内单选/多选全部候选项并可填入自定义建议回传；针对 `ExitPlanMode` 等方案审批，可直接填写修改建议并带意见打回给 Agent 调整。
  - **效率工具与透明审计**：支持 **自动放行只读命令**（严格校验单条无拼接只读命令并记入日志）、多卡并存时的 **快捷批量栏**（一键允许全部非高危）、点击来源徽章 **一键切回原客户端** / Finder 打开目录、以及 **导出 Markdown 审核日志**。
  - **权限建议与始终允许**：支持回传 Claude Code `updatedPermissions`、OpenCode `always` 与 Antigravity `permissionOverrides`。
- **实时事件推送与安全回退**
  - 本地服务通过管道实时推送新请求与状态变更，无后台轮询；每张卡片配备 90 秒进度条倒计时。
  - Zhun 退出、超时或点击「交回原端」时自动释放审批权，由原客户端继续原生弹窗，不阻塞工作流。
- **纯本地安全设计 & 轻量更新提醒**
  - 零遥测、无云同步；审批通信仅经由用户私有 `0700` 目录中的 Unix socket（`~/Library/Application Support/Zhun/zhun.sock`）。
  - 内置轻量 GitHub Releases 新版本检测与**一键应用内下载更新重启**（自动做 SHA-256 与代码签名校验后原子替换并重启；每日最多检查一次，可在「设置」中一键关闭以保持 100% 离线）。
  - 审批历史仅驻留内存，退出即清。
  - 首次修改任意客户端配置文件前自动保留 `.zhun.bak` 原始备份，原子写入且拒绝覆盖符号链接。

---

## 支持的 Agent 客户端

打开面板顶部的 **「接入」** 标签页即可实时查看各客户端状态，一键 **接入 / 更新 / 断开**：

| 客户端 | 接入方式 | 适用范围与说明 |
|---|---|---|
| **Antigravity** | `~/.gemini/config/hooks.json`（或 `AGY_CONFIG_DIR`） | 全局 `PreToolUse` 钩子，支持三档拦截粒度：**轻量**（仅越沙箱/高危命令 + 提问）、**标准**（命令/提问/浏览器/MCP）、**严格**（`*` 全量拦截除纯只读查看外的所有工具与文件变更）。接入或切换模式后请**新建 Antigravity 对话**生效。 |
| **Claude Code** | `~/.claude/settings.json`（或 `CLAUDE_CONFIG_DIR`） | 全量 `PermissionRequest`（命令、文件、MCP、`AskUserQuestion` 框内点选回传、`ExitPlanMode` 方案确认、`permission_suggestions`）。 |
| **Codex** | `~/.codex/hooks.json`（或 `CODEX_HOME`） | 本地 Codex 会话 `PermissionRequest`；接入后请到 Codex 设置 → Hooks 审阅信任。 |
| **Cursor** | `~/.cursor/hooks.json`（或 `CURSOR_CONFIG_DIR`） | 全局 `beforeShellExecution` 与 `beforeMCPExecution` 钩子（支持 `allow`、`deny` 附言与 `ask` 交回原端）。 |
| **Gemini CLI** | `~/.gemini/settings.json`（或 `GEMINI_CLI_HOME`） | 全局 `BeforeTool` 钩子（拦截 `run_shell_command`、`write_file`、`replace`）。 |
| **OpenCode 1.x** | `$XDG_CONFIG_HOME/opencode/plugins/zhun.js` | 本地 1.x 服务插件（支持 `once` / `always` / `reject`）；安装或更新后重启 OpenCode 服务生效。 |
| **WorkBuddy AI / WorkBuddy** | `~/.workbuddy-ai/settings.json` / `~/.workbuddy/settings.json` | 本地工具的 `PermissionRequest`。 |
| **Qwen Code** | `~/.qwen/settings.json` | 本机支持原生命令钩子的 Qwen Code 版本。 |

- 所有 JSON 钩子均指向稳定的用户桥接脚本 `~/Library/Application Support/Zhun/bridge/inbox.py`（`Zhun.app` 启动时自动同步更新），移动或升级应用不会导致钩子失效。

---

## 构建与安装

### 环境要求
- macOS 13.0+
- 从源码构建需要 Xcode Command Line Tools（`xcode-select --install`）

### 本地构建并安装至 `~/Applications/Zhun.app`

```zsh
/bin/zsh Scripts/build-native.zsh
```

### 构建通用架构发布包（Apple Silicon + Intel）

```zsh
/bin/zsh Scripts/build-native.zsh --universal --dist dist
```

产物输出至 `dist/Zhun-macos-universal.zip` 及对应的 `.sha256` 校验文件。

> **关于下载预编译包的系统提示**
> GitHub Releases 中的预编译包使用 ad-hoc 本地签名（未做付费 Apple 公证）。首次打开如遇 macOS 安全拦截，可右键点击应用选择「打开」，或在终端执行：
> ```zsh
> xattr -dr com.apple.quarantine ~/Applications/Zhun.app
> ```
> 或直接执行上面的源码构建脚本在本地编译。

---

## 测试与卸载

运行全部单元测试与端到端协议测试：

```zsh
/usr/bin/python3 -B Tests/test_inbox.py
```

如需运行网页版协议调试演示：

```zsh
/usr/bin/python3 -B Bridge/inbox.py demo --open
```

### 干净卸载
1. 在 Zhun 的 **「设置」** 页点击 **「断开全部接入」**，自动清理所有已写入的 Agent 钩子（保留你的其他自定义钩子与 `.zhun.bak` 备份）。
2. 退出 Zhun，随后删除 `~/Applications/Zhun.app` 与 `~/Library/Application Support/Zhun` 即可。

---

## 目录结构

```text
├── App/                  # 原生 SwiftUI + AppKit 菜单栏面板应用
├── Bridge/               # Unix socket 服务、钩子桥接、Agent 接入管理与 OpenCode 插件
├── Assets/               # 应用图标原画、菜单栏模板图标与纯 Swift .icns 生成脚本
├── Scripts/              # 本地构建与 Universal Release 打包脚本
├── Tests/                # 单元测试与端到端协议测试
├── WebDemo/              # 可选的网页协议调试演示
└── .github/workflows/    # macOS CI 自动化测试与 Tag 发版工作流
```

## 开源协议

[MIT](LICENSE)
