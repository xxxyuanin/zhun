import Foundation
import SwiftUI

enum RiskLevel: Int {
    case normal = 0
    case caution = 1
    case high = 2
}

struct RiskAssessment {
    let level: RiskLevel
    let label: String
}

enum DemoScenario {
    case operation
    case question
    case plan
    case command
    case highRisk
}

struct QuestionOption: Identifiable, Hashable {
    let id = UUID()
    let label: String
    let description: String?
}

struct QuestionPrompt: Identifiable {
    let id = UUID()
    let question: String
    let header: String?
    let multiSelect: Bool
    let options: [QuestionOption]
}

struct KeyValueRow: Identifiable {
    let id = UUID()
    let key: String
    let value: String
}

struct DiffLine: Identifiable {
    enum Kind { case context, removed, added }
    let id = UUID()
    let kind: Kind
    let text: String
}

struct ParsedTool {
    let kind: Kind
    let categoryLabel: String
    let iconName: String
    let headline: String
    let subtitle: String?
    let codeBlock: String?
    let diffLines: [DiffLine]
    let filePath: String?
    let patterns: [String]
    let questions: [QuestionPrompt]
    let fields: [KeyValueRow]
    let rawJSON: String
    let isLongPayload: Bool

    enum Kind {
        case bash
        case file
        case question
        case plan
        case mcp
        case opencode
        case web
        case generic
    }

    var codeLineCount: Int {
        if !diffLines.isEmpty { return diffLines.count }
        guard let code = codeBlock, !code.isEmpty else { return 0 }
        return code.components(separatedBy: .newlines).count
    }

    var isExpandableCode: Bool {
        if !diffLines.isEmpty { return diffLines.count > 5 }
        guard let code = codeBlock, !code.isEmpty else { return false }
        return code.count > 160 || codeLineCount > 4
    }

    var primaryAllowLabel: String {
        switch kind {
        case .bash: return L10n.t("允许运行", "Run Once")
        case .plan: return L10n.t("批准方案", "Approve Plan")
        case .question: return L10n.t("确认继续", "Continue")
        default: return L10n.t("允许本次", "Allow Once")
        }
    }

    var localizedHeadline: String {
        switch kind {
        case .bash: return L10n.t("运行终端命令", "Run Shell Command")
        case .plan: return L10n.t("执行方案确认", "Plan Approval")
        case .question: return L10n.t("需要你的确认与建议", "Question & Feedback")
        case .file:
            switch headline {
            case "写入文件": return L10n.t("写入文件", "Write File")
            case "修改文件": return L10n.t("修改文件", "Edit File")
            case "读取文件": return L10n.t("读取文件", "Read File")
            default: return headline
            }
        default:
            return headline
        }
    }
}

struct ApprovalCard: Identifiable {
    let id: String
    let source: String
    let agent: String
    let tool: String
    let session: String
    let directory: String
    let createdAt: Date
    let expiresAt: Date
    let timeout: TimeInterval
    let truncated: Bool
    let demo: Bool
    let parsed: ParsedTool
    let risk: RiskAssessment
    let suggestionSummary: String?
    let supportsAlwaysAllow: Bool

    func effectiveRisk(customKeywords: [String]) -> RiskAssessment {
        if risk.level == .high { return risk }
        if !customKeywords.isEmpty {
            let haystack = ((parsed.codeBlock ?? "") + " " + (parsed.filePath ?? "") + " " + parsed.patterns.joined(separator: " ") + " " + parsed.rawJSON).lowercased()
            for kw in customKeywords {
                let clean = kw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !clean.isEmpty && haystack.contains(clean) {
                    return RiskAssessment(level: .high, label: "自定义高危")
                }
            }
        }
        return risk
    }

    func localizedRiskLabel(for assessment: RiskAssessment) -> String {
        switch assessment.label {
        case "自定义高危": return L10n.t("自定义高危", "Custom Risk")
        case "递归强制删除": return L10n.t("递归强制删除", "Recursive Delete")
        case "强制推送": return L10n.t("强制推送", "Force Push")
        case "硬重置代码": return L10n.t("硬重置代码", "Hard Reset")
        case "提权执行": return L10n.t("提权执行", "Elevated (sudo)")
        case "远程脚本直执": return L10n.t("远程脚本直执", "Remote Pipe Exec")
        case "删库/删表": return L10n.t("删库/删表", "Drop Table/DB")
        case "开放全局权限": return L10n.t("开放全局权限", "chmod 777")
        case "高危系统操作": return L10n.t("高危系统操作", "System Risk")
        case "删除文件": return L10n.t("删除文件", "Delete File")
        case "仓库变更": return L10n.t("仓库变更", "Git Mutation")
        case "包管理变更": return L10n.t("包管理变更", "Package Change")
        case "终止进程": return L10n.t("终止进程", "Kill Process")
        case "绕过沙箱": return L10n.t("绕过沙箱", "Bypass Sandbox")
        case "删除操作": return L10n.t("删除操作", "Delete Action")
        default: return assessment.label
        }
    }

    var directoryName: String {
        guard !directory.isEmpty else { return "" }
        let name = URL(fileURLWithPath: directory).lastPathComponent
        return name.isEmpty ? directory : name
    }

    var displayFilePath: String? {
        guard let path = parsed.filePath, !path.isEmpty else { return nil }
        if !directory.isEmpty {
            let prefix = directory.hasSuffix("/") ? directory : (directory + "/")
            if path.hasPrefix(prefix) {
                return String(path.dropFirst(prefix.count))
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    var shortSession: String {
        if session.count <= 14 { return session }
        return String(session.prefix(8)) + "…" + String(session.suffix(4))
    }

    var compactPreview: String {
        switch parsed.kind {
        case .bash:
            if let cmd = parsed.codeBlock?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty {
                let singleLine = cmd
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                return "$ " + singleLine
            }
        case .file:
            if let path = displayFilePath, !path.isEmpty {
                return path
            }
        case .question:
            if let q = parsed.questions.first?.question, !q.isEmpty {
                return q
            }
        case .plan:
            if let plan = parsed.codeBlock?
                .components(separatedBy: .newlines)
                .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                return plan.trimmingCharacters(in: .whitespaces)
            }
        case .opencode:
            if let pat = parsed.patterns.first, !pat.isEmpty {
                return pat
            }
        case .web:
            if let sub = parsed.subtitle, !sub.isEmpty {
                return sub
            }
        case .mcp, .generic:
            if let field = parsed.fields.first {
                return "\(field.key): \(field.value)"
            }
        }
        if let sub = parsed.subtitle, !sub.isEmpty {
            return sub
        }
        return directoryName.isEmpty ? tool : directoryName
    }

    func remainingSeconds(at now: Date) -> Int {
        max(0, Int(ceil(expiresAt.timeIntervalSince(now))))
    }

    func progress(at now: Date) -> Double {
        guard timeout > 0 else { return 0 }
        let rem = expiresAt.timeIntervalSince(now)
        return min(1, max(0, rem / timeout))
    }

    init?(_ raw: [String: Any]) {
        guard let id = raw["id"] as? String,
              let tool = raw["tool_name"] as? String,
              let session = raw["session_id"] as? String else { return nil }
        let input = raw["tool_input"] as? [String: Any] ?? [:]
        let rawJSON: String
        if let data = try? JSONSerialization.data(
            withJSONObject: input,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ), let str = String(data: data, encoding: .utf8) {
            rawJSON = str
        } else {
            rawJSON = "{}"
        }

        self.id = id
        self.source = raw["source"] as? String ?? "Codex"
        self.agent = raw["agent"] as? String ?? "codex"
        self.tool = tool
        self.session = session
        self.directory = raw["cwd"] as? String ?? ""
        self.truncated = raw["truncated"] as? Bool ?? false
        self.demo = raw["example"] as? Bool ?? false

        let timeoutVal = (raw["timeout"] as? Double) ?? 90.0
        let createdEpoch = (raw["created_at"] as? Double) ?? Date().timeIntervalSince1970
        let expiresEpoch = (raw["expires_at"] as? Double) ?? (createdEpoch + timeoutVal)
        self.timeout = max(1, timeoutVal)
        self.createdAt = Date(timeIntervalSince1970: createdEpoch)
        self.expiresAt = Date(timeIntervalSince1970: expiresEpoch)
        self.parsed = ApprovalCard.parseTool(tool: tool, source: self.source, input: input, rawJSON: rawJSON)
        self.risk = ApprovalCard.assessRisk(tool: tool, input: input, parsed: self.parsed, rawJSON: rawJSON)

        let rawSuggestions = raw["permission_suggestions"] as? [Any] ?? []
        let parsedSuggestion = ApprovalCard.summarizeSuggestions(rawSuggestions, source: self.source, tool: tool, input: input)
        self.suggestionSummary = parsedSuggestion
        self.supportsAlwaysAllow = !rawSuggestions.isEmpty
            || self.source == "OpenCode"
            || (self.source == "Antigravity" && self.parsed.kind == .bash)
    }

    init(demo scenario: DemoScenario) {
        let now = Date()
        self.id = "demo-" + UUID().uuidString
        self.createdAt = now
        self.timeout = 90
        self.expiresAt = now.addingTimeInterval(90)
        self.truncated = false
        self.demo = true

        let input: [String: Any]
        let suggestions: [Any]
        switch scenario {
        case .operation:
            self.source = "Antigravity"
            self.agent = "antigravity"
            self.tool = "edit_file"
            self.session = "demo-edit"
            self.directory = "/Users/demo/workspace/app"
            input = [
                "Path": "/Users/demo/workspace/app/src/config/theme.swift",
                "Target": "    let panelWidth: CGFloat = 384\n    let cornerRadius: CGFloat = 12\n    let material: NSVisualEffectView.Material = .popover",
                "Replacement": "    let panelWidth: CGFloat = 420\n    let cornerRadius: CGFloat = 16\n    let material: NSVisualEffectView.Material = .hudWindow",
            ]
            suggestions = [
                ["type": "setMode", "mode": "acceptEdits", "destination": "session"]
            ]
        case .question:
            self.source = "Claude Code"
            self.agent = "claude"
            self.tool = "AskUserQuestion"
            self.session = "demo-ask"
            self.directory = "/Users/demo/workspace/app"
            input = [
                "questions": [
                    [
                        "question": L10n.t("图标和交互已就绪，希望如何继续部署？", "UI and icon are ready. How would you like to deploy?"),
                        "multiSelect": false,
                        "options": [
                            [
                                "label": L10n.t("直接编译并安装到 ~/Applications", "Build & install to ~/Applications"),
                                "description": L10n.t("推荐 · 立即替换生效", "Recommended · replaces existing app"),
                            ],
                            [
                                "label": L10n.t("先运行全量测试再安装", "Run full test suite first"),
                                "description": L10n.t("完整校验后再覆盖", "Verify all protocol tests before install"),
                            ],
                            [
                                "label": L10n.t("仅生成安装包，暂不替换旧版", "Package zip only without installing"),
                                "description": L10n.t("保留当前运行版本", "Keep currently running version intact"),
                            ],
                        ],
                    ]
                ]
            ]
            suggestions = []
        case .plan:
            self.source = "Claude Code"
            self.agent = "claude"
            self.tool = "ExitPlanMode"
            self.session = "demo-plan"
            self.directory = "/Users/demo/workspace/app"
            input = [
                "plan": L10n.t(
                    """
                    1. 在 inbox.py 中新增 answers 决策载荷与 updatedInput 回传逻辑
                    2. 在 Views.swift 中为询问类卡片增加可点选选项与自定义建议输入框
                    3. 在方案审批卡片中支持直接填写修改意见并打回 Agent 调整
                    4. 运行全部单元测试并重新编译安装 ~/Applications/Zhun.app
                    """,
                    """
                    1. Extend inbox.py with structured answers and updatedInput forwarding
                    2. Add clickable single/multi-select options & custom input in Views.swift
                    3. Support inline revision feedback on Plan Approval cards
                    4. Run full test suite and rebuild ~/Applications/Zhun.app
                    """
                )
            ]
            suggestions = []
        case .command:
            self.source = "Antigravity"
            self.agent = "antigravity"
            self.tool = "run_command"
            self.session = "demo-cmd"
            self.directory = "/Users/demo/workspace/app"
            input = [
                "CommandLine": "git status && swiftc --version",
                "toolSummary": L10n.t("检查工作区状态与编译器版本（示例）", "Check git status and Swift version (demo)"),
            ]
            suggestions = []
        case .highRisk:
            self.source = "Codex"
            self.agent = "codex"
            self.tool = "Bash"
            self.session = "demo-cleanup"
            self.directory = "/Users/demo/workspace/app"
            input = [
                "command": "rm -rf ./dist && git push --force origin feature/demo",
                "description": L10n.t("高危命令示例：点击按钮只测试反馈，不会执行", "High-risk demo: buttons test UI feedback only, nothing executes"),
            ]
            suggestions = []
        }

        let rawJSON = (try? String(data: JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), encoding: .utf8)) ?? "{}"
        self.parsed = ApprovalCard.parseTool(tool: self.tool, source: self.source, input: input, rawJSON: rawJSON)
        self.risk = ApprovalCard.assessRisk(tool: self.tool, input: input, parsed: self.parsed, rawJSON: rawJSON)
        self.suggestionSummary = ApprovalCard.summarizeSuggestions(suggestions, source: self.source, tool: self.tool, input: input)
        self.supportsAlwaysAllow = !suggestions.isEmpty || (self.source == "Antigravity" && self.parsed.kind == .bash)
    }

    private static func summarizeSuggestions(_ items: [Any], source: String, tool: String, input: [String: Any]) -> String? {
        for item in items {
            guard let dict = item as? [String: Any] else { continue }
            if let mode = dict["mode"] as? String {
                switch mode {
                case "acceptEdits": return L10n.t("建议：本会话自动允许文件修改", "Suggestion: Auto-allow edits this session")
                case "bypassPermissions": return L10n.t("建议：本会话放行权限", "Suggestion: Allow permissions this session")
                default: return L10n.t("建议：切换至 \(mode) 模式", "Suggestion: Switch to \(mode) mode")
                }
            }
            if let rules = dict["rules"] as? [[String: Any]], let first = rules.first {
                let t = first["toolName"] as? String ?? tool
                if let content = first["ruleContent"] as? String, !content.isEmpty {
                    return L10n.t("建议：始终允许 \(t)(\(content))", "Suggestion: Always allow \(t)(\(content))")
                }
                return L10n.t("建议：始终允许 \(t)", "Suggestion: Always allow \(t)")
            }
            if let label = dict["label"] as? String, !label.isEmpty {
                return L10n.t("建议：", "Suggestion: ") + label
            }
        }
        if source == "OpenCode" {
            return L10n.t("支持「始终允许」此类权限", "Supports Always Allow for this permission")
        }
        if source == "Antigravity", tool == "run_command",
           let cmd = input["CommandLine"] as? String, !cmd.isEmpty {
            let short = cmd.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32)
            return L10n.t("可记住本次命令：\(short)", "Remember command: \(short)")
        }
        return nil
    }

    private static func parseQuestions(from input: [String: Any]) -> [QuestionPrompt] {
        guard let rawList = input["questions"] as? [[String: Any]] else { return [] }
        return rawList.compactMap { item in
            guard let q = (item["question"] as? String) ?? (item["header"] as? String), !q.isEmpty else { return nil }
            let header = item["header"] as? String
            let multi = (item["multiSelect"] as? Bool) ?? (item["is_multi_select"] as? Bool) ?? false
            var opts: [QuestionOption] = []
            if let rawOpts = item["options"] as? [Any] {
                for opt in rawOpts {
                    if let str = opt as? String, !str.isEmpty {
                        opts.append(QuestionOption(label: str, description: nil))
                    } else if let dict = opt as? [String: Any] {
                        let label = (dict["label"] as? String) ?? (dict["title"] as? String) ?? ""
                        let desc = dict["description"] as? String
                        if !label.isEmpty {
                            opts.append(QuestionOption(label: label, description: desc))
                        }
                    }
                }
            }
            return QuestionPrompt(question: q, header: header, multiSelect: multi, options: opts)
        }
    }

    private static func extractFields(from input: [String: Any]) -> [KeyValueRow] {
        let sorted = input.keys.sorted()
        var rows: [KeyValueRow] = []
        for k in sorted.prefix(5) {
            guard let v = input[k] else { continue }
            let rendered: String
            if let s = v as? String {
                rendered = s.replacingOccurrences(of: "\n", with: " ")
            } else if let b = v as? Bool {
                rendered = b ? "true" : "false"
            } else if let n = v as? NSNumber {
                rendered = n.stringValue
            } else if let arr = v as? [Any] {
                rendered = arr.prefix(3).map { String(describing: $0) }.joined(separator: ", ")
            } else {
                continue
            }
            if !rendered.isEmpty {
                rows.append(KeyValueRow(key: k, value: String(rendered.prefix(90))))
            }
        }
        return rows
    }

    private static func dedent(_ text: String, maxChars: Int = 4000) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        let indents = lines.compactMap { line -> Int? in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            var count = 0
            for ch in line {
                if ch == " " { count += 1 }
                else if ch == "\t" { count += 4 }
                else { break }
            }
            return count
        }
        let minIndent = indents.min() ?? 0
        let cleaned: [String] = lines.map { line in
            guard minIndent > 0 else { return line }
            var removed = 0
            var idx = line.startIndex
            while idx < line.endIndex && removed < minIndent {
                let ch = line[idx]
                if ch == " " { removed += 1 }
                else if ch == "\t" { removed += 4 }
                else { break }
                idx = line.index(after: idx)
            }
            return String(line[idx...])
        }
        let joined = cleaned.joined(separator: "\n")
        if joined.count > maxChars {
            return String(joined.prefix(maxChars)) + "\n…"
        }
        return joined
    }

    private static func computeDiff(old oldText: String, new newText: String) -> [DiffLine] {
        let oldNorm = oldText.replacingOccurrences(of: "\r\n", with: "\n")
        let newNorm = newText.replacingOccurrences(of: "\r\n", with: "\n")
        var oldLines = oldNorm.components(separatedBy: "\n")
        var newLines = newNorm.components(separatedBy: "\n")
        while let f = oldLines.first, f.trimmingCharacters(in: .whitespaces).isEmpty { oldLines.removeFirst() }
        while let l = oldLines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { oldLines.removeLast() }
        while let f = newLines.first, f.trimmingCharacters(in: .whitespaces).isEmpty { newLines.removeFirst() }
        while let l = newLines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { newLines.removeLast() }

        let allLines = oldLines + newLines
        let minIndent = allLines.compactMap { line -> Int? in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            var c = 0
            for ch in line {
                if ch == " " { c += 1 }
                else if ch == "\t" { c += 4 }
                else { break }
            }
            return c
        }.min() ?? 0

        func strip(_ line: String) -> String {
            guard minIndent > 0 else { return line }
            var rem = 0
            var idx = line.startIndex
            while idx < line.endIndex && rem < minIndent {
                let ch = line[idx]
                if ch == " " { rem += 1 }
                else if ch == "\t" { rem += 4 }
                else { break }
                idx = line.index(after: idx)
            }
            return String(line[idx...])
        }

        let a = oldLines.prefix(120).map(strip)
        let b = newLines.prefix(120).map(strip)
        let m = a.count, n = b.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if a[i] == b[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }
        var result: [DiffLine] = []
        var i = 0, j = 0
        while i < m && j < n {
            if a[i] == b[j] {
                result.append(DiffLine(kind: .context, text: a[i]))
                i += 1; j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                result.append(DiffLine(kind: .removed, text: a[i]))
                i += 1
            } else {
                result.append(DiffLine(kind: .added, text: b[j]))
                j += 1
            }
        }
        while i < m { result.append(DiffLine(kind: .removed, text: a[i])); i += 1 }
        while j < n { result.append(DiffLine(kind: .added, text: b[j])); j += 1 }
        return result
    }

    private static func parseTool(tool: String, source: String, input: [String: Any], rawJSON: String) -> ParsedTool {
        let lower = tool.lowercased()
        let isLong = rawJSON.count > 260 || rawJSON.components(separatedBy: .newlines).count > 7

        // 1. Question / Advice Prompts
        let questions = parseQuestions(from: input)
        if !questions.isEmpty || lower.contains("question") || lower == "request_user_input" {
            let fallbackPrompt = (input["prompt"] as? String) ?? (input["message"] as? String)
            return ParsedTool(
                kind: .question,
                categoryLabel: "询问建议",
                iconName: "questionmark.bubble",
                headline: "需要你的确认与建议",
                subtitle: questions.isEmpty ? fallbackPrompt : nil,
                codeBlock: nil,
                diffLines: [],
                filePath: nil,
                patterns: [],
                questions: questions,
                fields: [],
                rawJSON: rawJSON,
                isLongPayload: isLong
            )
        }

        // 2. Plan Approval (ExitPlanMode / plan)
        if lower.contains("plan") || input["plan"] is String {
            let planText = (input["plan"] as? String) ?? (input["summary"] as? String)
            return ParsedTool(
                kind: .plan,
                categoryLabel: "方案审批",
                iconName: "list.bullet.clipboard",
                headline: "执行方案确认",
                subtitle: "可直接批准，或在下方输入修改建议打回调整",
                codeBlock: planText.map { dedent($0, maxChars: 3000) },
                diffLines: [],
                filePath: nil,
                patterns: [],
                questions: [],
                fields: [],
                rawJSON: rawJSON,
                isLongPayload: isLong
            )
        }

        // 3. OpenCode permission pattern
        if source == "OpenCode" || input["patterns"] != nil {
            let patterns = (input["patterns"] as? [Any])?.map { String(describing: $0) } ?? []
            let metaDesc = (input["metadata"] as? [String: Any])?["command"] as? String
            return ParsedTool(
                kind: .opencode,
                categoryLabel: "权限申请",
                iconName: "key.horizontal",
                headline: tool,
                subtitle: metaDesc,
                codeBlock: metaDesc.map { dedent($0) },
                diffLines: [],
                filePath: nil,
                patterns: patterns,
                questions: [],
                fields: [],
                rawJSON: rawJSON,
                isLongPayload: isLong
            )
        }

        // 4. Shell / CLI Command
        if let cmd = (input["command"] as? String)
            ?? (input["cmd"] as? String)
            ?? (input["CommandLine"] as? String), !cmd.isEmpty {
            let desc = (input["description"] as? String) ?? (input["toolSummary"] as? String)
            return ParsedTool(
                kind: .bash,
                categoryLabel: "命令行",
                iconName: "terminal",
                headline: "运行终端命令",
                subtitle: desc,
                codeBlock: dedent(cmd),
                diffLines: [],
                filePath: nil,
                patterns: [],
                questions: [],
                fields: [],
                rawJSON: rawJSON,
                isLongPayload: isLong
            )
        }

        // 5. File Write / Edit / Read Operations (with real red/green diff when old & new exist)
        if let path = (input["file_path"] as? String)
            ?? (input["path"] as? String)
            ?? (input["target_file"] as? String)
            ?? (input["Path"] as? String)
            ?? (input["TargetFile"] as? String)
            ?? (input["file"] as? String), !path.isEmpty {
            let oldPart = (input["old_string"] as? String)
                ?? (input["Target"] as? String)
                ?? (input["target"] as? String)
                ?? (input["TargetContent"] as? String)
            let newPart = (input["new_string"] as? String)
                ?? (input["Replacement"] as? String)
                ?? (input["replacement"] as? String)
                ?? (input["ReplacementContent"] as? String)
            let preview = newPart
                ?? (input["content"] as? String)
                ?? (input["Content"] as? String)
                ?? (input["patch"] as? String)
            let diff: [DiffLine]
            if let oldS = oldPart, let newS = newPart, (!oldS.isEmpty || !newS.isEmpty) {
                diff = computeDiff(old: oldS, new: newS)
            } else {
                diff = []
            }
            let actionTitle: String
            if lower.contains("write") || lower.contains("create") {
                actionTitle = "写入文件"
            } else if lower.contains("edit") || lower.contains("replace") || lower.contains("patch") {
                actionTitle = "修改文件"
            } else if lower.contains("read") || lower.contains("view") {
                actionTitle = "读取文件"
            } else {
                actionTitle = tool
            }
            return ParsedTool(
                kind: .file,
                categoryLabel: "文件操作",
                iconName: "doc.badge.gearshape",
                headline: actionTitle,
                subtitle: nil,
                codeBlock: preview.map { dedent($0) },
                diffLines: diff,
                filePath: path,
                patterns: [],
                questions: [],
                fields: [],
                rawJSON: rawJSON,
                isLongPayload: isLong
            )
        }

        // 6. MCP External Tools
        if lower.hasPrefix("mcp__") || lower.hasPrefix("mcp_") {
            let trimmed = tool
                .replacingOccurrences(of: "mcp__", with: "")
                .replacingOccurrences(of: "mcp_", with: "")
                .replacingOccurrences(of: "__", with: " · ")
            return ParsedTool(
                kind: .mcp,
                categoryLabel: "外部工具",
                iconName: "puzzlepiece.extension",
                headline: trimmed.isEmpty ? tool : trimmed,
                subtitle: nil,
                codeBlock: nil,
                diffLines: [],
                filePath: nil,
                patterns: [],
                questions: [],
                fields: extractFields(from: input),
                rawJSON: rawJSON,
                isLongPayload: isLong
            )
        }

        // 7. Browser / Web Operations
        if lower.contains("web") || lower.hasPrefix("browser_") || input["url"] != nil || input["query"] != nil {
            let target = (input["url"] as? String) ?? (input["query"] as? String) ?? (input["Url"] as? String)
            let isBrowser = lower.hasPrefix("browser_")
            return ParsedTool(
                kind: .web,
                categoryLabel: isBrowser ? "浏览器操作" : "网络访问",
                iconName: isBrowser ? "safari" : "globe",
                headline: isBrowser ? "浏览器操作 · \(tool.replacingOccurrences(of: "browser_", with: ""))" : tool,
                subtitle: target,
                codeBlock: nil,
                diffLines: [],
                filePath: nil,
                patterns: [],
                questions: [],
                fields: target == nil ? extractFields(from: input) : [],
                rawJSON: rawJSON,
                isLongPayload: isLong
            )
        }

        // 8. General Tool Operation
        let fields = extractFields(from: input)
        return ParsedTool(
            kind: .generic,
            categoryLabel: "一般操作",
            iconName: "play.circle",
            headline: tool,
            subtitle: nil,
            codeBlock: fields.isEmpty && rawJSON != "{}" ? rawJSON : nil,
            diffLines: [],
            filePath: nil,
            patterns: [],
            questions: [],
            fields: fields,
            rawJSON: rawJSON,
            isLongPayload: isLong
        )
    }

    private static func assessRisk(tool: String, input: [String: Any], parsed: ParsedTool, rawJSON: String) -> RiskAssessment {
        let haystack = ((parsed.codeBlock ?? "") + " " + (parsed.filePath ?? "") + " " + parsed.patterns.joined(separator: " ")).lowercased()
        let highPatterns: [(String, String)] = [
            (#"\brm\s+-[a-z]*r[a-z]*f|\brm\s+-[a-z]*f[a-z]*r"#, "递归强制删除"),
            (#"\bgit\s+push\b.*(--force|-f\b)"#, "强制推送"),
            (#"\bgit\s+reset\s+--hard\b"#, "硬重置代码"),
            (#"\bsudo\b"#, "提权执行"),
            (#"\b(curl|wget)\b.*\|\s*(sh|bash|zsh)\b"#, "远程脚本直执"),
            (#"\bdrop\s+(table|database)\b"#, "删库/删表"),
            (#"\bchmod\s+(-R\s+)?777\b"#, "开放全局权限"),
            (#"\b(mkfs|dd\s+if=|shutdown|reboot)\b"#, "高危系统操作"),
        ]
        for (pattern, label) in highPatterns {
            if haystack.range(of: pattern, options: .regularExpression) != nil {
                return RiskAssessment(level: .high, label: label)
            }
        }
        let cautionPatterns: [(String, String)] = [
            (#"\brm\s+"#, "删除文件"),
            (#"\bgit\s+(push|clean|checkout\s+--)\b"#, "仓库变更"),
            (#"\b(npm|pnpm|yarn|pip|pip3|brew)\s+(install|uninstall|publish)\b"#, "包管理变更"),
            (#"\bkill(\s+-9)?\b"#, "终止进程"),
        ]
        for (pattern, label) in cautionPatterns {
            if haystack.range(of: pattern, options: .regularExpression) != nil {
                return RiskAssessment(level: .caution, label: label)
            }
        }
        if input["BypassSandbox"] as? Bool == true {
            return RiskAssessment(level: .caution, label: "绕过沙箱")
        }
        let lowerTool = tool.lowercased()
        if lowerTool.contains("delete") || lowerTool.contains("remove") {
            return RiskAssessment(level: .caution, label: "删除操作")
        }
        return RiskAssessment(level: .normal, label: "")
    }
}

struct HistoryEntry: Identifiable {
    let id: String
    let source: String
    let agent: String
    let tool: String
    let summary: String
    let cwd: String
    let outcome: String
    let reason: String
    let decidedAt: Date

    init?(_ raw: [String: Any]) {
        guard let id = raw["id"] as? String,
              let outcome = raw["outcome"] as? String else { return nil }
        self.id = id
        self.source = raw["source"] as? String ?? "Codex"
        self.agent = raw["agent"] as? String ?? "codex"
        self.tool = raw["tool_name"] as? String ?? ""
        self.summary = raw["summary"] as? String ?? self.tool
        self.cwd = raw["cwd"] as? String ?? ""
        self.outcome = outcome
        self.reason = raw["reason"] as? String ?? ""
        let ts = (raw["decided_at"] as? Double) ?? Date().timeIntervalSince1970
        self.decidedAt = Date(timeIntervalSince1970: ts)
    }

    init(demo card: ApprovalCard, outcome: String, reason: String = "") {
        self.id = card.id + "-" + UUID().uuidString.prefix(4)
        self.source = card.source
        self.agent = card.agent
        self.tool = card.tool
        self.summary = card.parsed.questions.first?.question
            ?? card.parsed.codeBlock
            ?? card.parsed.filePath
            ?? card.parsed.headline
        self.cwd = card.directory
        self.outcome = outcome
        self.reason = reason
        self.decidedAt = Date()
    }

    var outcomeLabel: String {
        switch outcome {
        case "allow": return L10n.t("已允许", "Allowed")
        case "allow_always": return L10n.t("始终允许", "Always Allowed")
        case "auto_allow": return L10n.t("自动放行", "Auto-Allowed")
        case "deny": return L10n.t("已拒绝", "Denied")
        case "pass": return L10n.t("交回原端", "Passed")
        case "expired": return L10n.t("已超时", "Expired")
        case "cancelled": return L10n.t("原端已处理", "Handled Natively")
        default: return outcome
        }
    }

    var outcomeColor: Color {
        switch outcome {
        case "allow", "allow_always": return .green
        case "auto_allow": return .teal
        case "deny": return .red
        case "pass": return .blue
        case "expired": return .orange
        default: return .secondary
        }
    }

    var relativeTime: String {
        let secs = max(0, Int(Date().timeIntervalSince(decidedAt)))
        if secs < 5 { return L10n.t("刚刚", "just now") }
        if secs < 60 { return L10n.t("\(secs) 秒前", "\(secs)s ago") }
        let mins = secs / 60
        if mins < 60 { return L10n.t("\(mins) 分钟前", "\(mins)m ago") }
        let hours = mins / 60
        return L10n.t("\(hours) 小时前", "\(hours)h ago")
    }
}

struct AgentEntry: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let configPath: String
    let status: String // connected, needs_update, not_connected, error
    let detail: String
    let mode: String

    init?(_ raw: [String: Any]) {
        guard let id = raw["id"] as? String,
              let name = raw["name"] as? String else { return nil }
        self.id = id
        self.name = name
        self.subtitle = raw["subtitle"] as? String ?? ""
        self.configPath = raw["config_path"] as? String ?? ""
        self.status = raw["status"] as? String ?? "not_connected"
        self.detail = raw["detail"] as? String ?? ""
        self.mode = raw["mode"] as? String ?? ""
    }

    var shortPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if configPath.hasPrefix(home) {
            return "~" + configPath.dropFirst(home.count)
        }
        return configPath
    }

    var localizedSubtitle: String {
        guard L10n.isEnglish else { return subtitle }
        switch id {
        case "antigravity": return "Global PreToolUse hook (takes effect in new conversations)"
        case "cursor": return "Global hooks.json (beforeShellExecution & beforeMCPExecution)"
        case "gemini": return "Global BeforeTool hook (~/.gemini/settings.json)"
        case "codex": return "Local Codex sessions (review & trust in Settings → Hooks)"
        case "claude": return "Local Claude Code CLI & desktop Code sessions"
        case "workbuddy": return "Global edition (~/.workbuddy-ai/settings.json)"
        case "workbuddy-cn": return "CN edition (~/.workbuddy/settings.json)"
        case "qwen": return "Qwen Code versions with native command hooks"
        case "opencode": return "Local OpenCode 1.x server plugin (restart server to apply)"
        default: return subtitle
        }
    }

    var localizedDetail: String {
        guard L10n.isEnglish else { return detail }
        if status == "needs_update" {
            return "Outdated or duplicate hook detected — click Update to migrate cleanly"
        }
        if status == "not_connected" {
            return "Not configured"
        }
        if status == "connected" {
            return "Connected"
        }
        return detail
    }
}

struct ToastMessage: Equatable {
    enum Kind { case info, success, warning, error }
    let id = UUID()
    let text: String
    let kind: Kind
}

struct UpdateInfo: Equatable {
    let version: String
    let tagName: String
    let releaseURL: URL
    let downloadURL: URL?
    let sha256URL: URL?

    static func parseVersion(_ raw: String) -> [Int] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let core = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? trimmed
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }

    static func isNewer(_ remote: String, than current: String) -> Bool {
        let r = parseVersion(remote)
        let c = parseVersion(current)
        let count = max(r.count, c.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv != cv { return rv > cv }
        }
        return false
    }
}

enum UpdateInstallState: Equatable {
    case idle
    case downloading(progress: Double?)
    case verifying
    case installing
    case failed(String)

    var isActive: Bool {
        switch self {
        case .downloading, .verifying, .installing:
            return true
        case .idle, .failed:
            return false
        }
    }
}

func agentTint(for source: String) -> Color {
    switch source {
    case "Antigravity": return Color(nsColor: .systemPurple)
    case "Cursor": return Color(nsColor: .systemMint)
    case "Gemini CLI": return Color(nsColor: .systemBlue)
    case "Codex": return Color(nsColor: .systemTeal)
    case "Claude Code": return Color(nsColor: .systemOrange)
    case "OpenCode": return Color(nsColor: .systemIndigo)
    case "Qwen Code": return Color(nsColor: .systemCyan)
    case "WorkBuddy", "WorkBuddy AI": return Color(nsColor: .systemBlue)
    default: return .accentColor
    }
}
