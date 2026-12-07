import AppKit
import ServiceManagement
import SwiftUI

enum DeskTab: Int, CaseIterable {
    case queue = 0
    case history = 1
    case agents = 2
    case settings = 3
}

final class DeskStore: ObservableObject {
    @Published var cards: [ApprovalCard] = []
    @Published var demoCards: [ApprovalCard] = []
    @Published var history: [HistoryEntry] = []
    @Published var demoHistory: [HistoryEntry] = []
    @Published var agents: [AgentEntry] = []
    @Published var busyAgentID: String? = nil
    @Published var antigravityMode: String = "standard"

    @Published var activeTab: DeskTab = .queue
    @Published var selectedCardID: String? = nil
    @Published var expandedCardID: String? = nil
    @Published var denyingCardID: String? = nil
    @Published var denyReasonText: String = ""

    @Published var connected: Bool = false
    @Published var serviceError: String? = nil
    @Published var toast: ToastMessage? = nil
    @Published var now: Date = Date()
    @Published var isCompactPill: Bool = false
    @Published var pillPulseToken: Int = 0

    // Update checker & in-app self-updater (GitHub Releases)
    @Published var availableUpdate: UpdateInfo? = nil
    @Published var isCheckingUpdate: Bool = false
    @Published var dismissedUpdateTag: String? = nil
    @Published var updateState: UpdateInstallState = .idle

    var isUpdating: Bool { updateState.isActive }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.3"
    }

    // Preferences
    @Published var autoShowOnRequest: Bool {
        didSet { UserDefaults.standard.set(autoShowOnRequest, forKey: "zhun.autoShow") }
    }
    @Published var playSound: Bool {
        didSet { UserDefaults.standard.set(playSound, forKey: "zhun.playSound") }
    }
    @Published var isPinned: Bool {
        didSet {
            UserDefaults.standard.set(isPinned, forKey: "zhun.isPinned")
            onPinChanged?(isPinned)
        }
    }
    @Published var collapseToPillOnPending: Bool {
        didSet {
            UserDefaults.standard.set(collapseToPillOnPending, forKey: "zhun.collapseToPillOnPending")
        }
    }
    @Published var launchAtLogin: Bool = false
    @Published var autoCheckUpdates: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckUpdates, forKey: "zhun.autoCheckUpdates")
        }
    }
    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "zhun.language")
            L10n.current = language
            onLanguageChanged?()
        }
    }
    @Published var hotKey: HotKeyConfig {
        didSet {
            hotKey.save()
            onHotKeyChanged?()
        }
    }
    @Published var isRecordingHotKey: Bool = false {
        didSet {
            onHotKeyChanged?()
        }
    }
    @Published var autoAllowReadonly: Bool {
        didSet {
            UserDefaults.standard.set(autoAllowReadonly, forKey: "zhun.autoAllowReadonly")
            syncServiceConfig()
        }
    }
    @Published var customDangerKeywordsText: String {
        didSet {
            UserDefaults.standard.set(customDangerKeywordsText, forKey: "zhun.customDangerKeywords")
            syncServiceConfig()
        }
    }

    var customDangerKeywords: [String] {
        customDangerKeywordsText
            .components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func t(_ zh: String, _ en: String) -> String {
        language.isEnglish ? en : zh
    }

    var allCards: [ApprovalCard] { cards + demoCards }
    var allHistory: [HistoryEntry] {
        (history + demoHistory).sorted { $0.decidedAt > $1.decidedAt }
    }
    var connectedAgentNames: [String] {
        agents.filter { $0.status == "connected" }.map(\.name)
    }
    var needsUpdateCount: Int {
        agents.filter { $0.status == "needs_update" }.count
    }

    var onNewCards: (() -> Void)?
    var onBadgeChanged: (() -> Void)?
    var onPinChanged: ((Bool) -> Void)?
    var onAllCardsHandled: (() -> Void)?
    var onHotKeyChanged: (() -> Void)?
    var onLanguageChanged: (() -> Void)?

    private var worker: Process?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var readBuffer = Data()
    private var tickTimer: Timer?
    private var toastWorkItem: DispatchWorkItem?
    private var stopping = false
    private lazy var updater = AppUpdater(currentVersion: currentVersion)

    init() {
        let defaults = UserDefaults.standard
        self.autoShowOnRequest = (defaults.object(forKey: "zhun.autoShow") as? Bool)
            ?? (defaults.object(forKey: "ack.autoShow") as? Bool) ?? true
        self.playSound = (defaults.object(forKey: "zhun.playSound") as? Bool)
            ?? (defaults.object(forKey: "ack.playSound") as? Bool) ?? true
        self.isPinned = (defaults.object(forKey: "zhun.isPinned") as? Bool)
            ?? (defaults.object(forKey: "ack.isPinned") as? Bool) ?? false
        self.collapseToPillOnPending = (defaults.object(forKey: "zhun.collapseToPillOnPending") as? Bool) ?? true
        let savedLang = (defaults.string(forKey: "zhun.language") ?? defaults.string(forKey: "ack.language"))
            .flatMap(AppLanguage.init(rawValue:)) ?? .system
        self.language = savedLang
        L10n.current = savedLang
        self.hotKey = HotKeyConfig.load()
        self.autoAllowReadonly = (defaults.object(forKey: "zhun.autoAllowReadonly") as? Bool)
            ?? (defaults.object(forKey: "ack.autoAllowReadonly") as? Bool) ?? false
        self.customDangerKeywordsText = defaults.string(forKey: "zhun.customDangerKeywords")
            ?? defaults.string(forKey: "ack.customDangerKeywords") ?? ""
        self.autoCheckUpdates = defaults.object(forKey: "zhun.autoCheckUpdates") as? Bool ?? true
        refreshLoginItemStatus()
    }

    func start() {
        syncBridgeAndRefreshAgents()
        startService()
        if autoCheckUpdates {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                self?.checkForUpdates(manual: false)
            }
        }
    }

    func startService() {
        stopService()
        guard let file = Bundle.main.url(forResource: "native_service", withExtension: "py") else {
            serviceError = t("缺少本地服务文件", "Missing local service script")
            connected = false
            return
        }
        stopping = false
        serviceError = nil
        readBuffer = Data()

        let inPipe = Pipe()
        let outPipe = Pipe()
        self.inputPipe = inPipe
        self.outputPipe = outPipe

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [
            "-B", "-I", "-c",
            "import runpy,sys;sys.path.insert(0,sys.argv[1]);runpy.run_path(sys.argv[2],run_name='__main__')",
            file.deletingLastPathComponent().path,
            file.path,
        ]
        proc.standardInput = inPipe
        proc.standardOutput = outPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async {
                self?.receive(chunk)
            }
        }

        proc.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self, !self.stopping else { return }
                self.connected = false
                self.cards = []
                self.syncTicker()
                self.onBadgeChanged?()
                if self.serviceError == nil {
                    self.serviceError = self.t("本地审批服务已断开，可点击重试恢复。", "Local approval service disconnected. Click Retry to reconnect.")
                }
            }
        }

        do {
            try proc.run()
            worker = proc
        } catch {
            serviceError = t("服务启动失败：", "Failed to start service: ") + error.localizedDescription
            connected = false
        }
    }

    func stopService() {
        stopping = true
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        try? inputPipe?.fileHandleForWriting.close()
        if let proc = worker, proc.isRunning {
            proc.terminate()
            let deadline = Date().addingTimeInterval(0.35)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.015)
            }
        }
        worker = nil
        inputPipe = nil
        outputPipe = nil
    }

    func stop() {
        tickTimer?.invalidate()
        tickTimer = nil
        if updateState != .installing {
            updater.cancel()
        }
        stopService()
    }

    private func send(_ value: [String: Any]) {
        guard let proc = worker, proc.isRunning, let inPipe = inputPipe else {
            showToast(t("本地服务未连接", "Local service is not connected"), kind: .error)
            return
        }
        do {
            var line = try JSONSerialization.data(withJSONObject: value)
            line.append(10)
            try inPipe.fileHandleForWriting.write(contentsOf: line)
        } catch {
            connected = false
            serviceError = t("与本地服务的连接已中断", "Connection to local service lost")
        }
    }

    private func receive(_ data: Data) {
        readBuffer.append(data)
        while let end = readBuffer.firstIndex(of: 10) {
            let line = Data(readBuffer[..<end])
            readBuffer.removeSubrange(...end)
            guard let raw = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let error = raw["error"] as? String {
                serviceError = error
                connected = false
                continue
            }
            let wasConnected = connected
            connected = true
            serviceError = nil
            if !wasConnected {
                syncServiceConfig()
            }

            let previousCount = allCards.count
            let previousIDs = Set(cards.map(\.id))

            if let rows = raw["cards"] as? [[String: Any]] {
                let updated = rows.compactMap(ApprovalCard.init)
                if updated.map(\.id) != cards.map(\.id) {
                    cards = updated
                }
            }
            if let histRows = raw["history"] as? [[String: Any]] {
                history = histRows.compactMap(HistoryEntry.init)
            }

            syncSelection()
            syncTicker()
            onBadgeChanged?()

            let arrivedNew = cards.contains { !previousIDs.contains($0.id) }
            if arrivedNew {
                activeTab = .queue
                if playSound {
                    NSSound(named: NSSound.Name("Pop"))?.play()
                }
                if autoShowOnRequest {
                    onNewCards?()
                }
            } else if previousCount > 0 && allCards.isEmpty {
                onAllCardsHandled?()
            }

            if let accepted = raw["accepted"] as? Bool {
                let action = raw["action"] as? String ?? ""
                if accepted {
                    switch action {
                    case "allow": showToast(t("已允许本次操作", "Allowed once"), kind: .success)
                    case "allow_always": showToast(t("已允许并记住权限建议", "Allowed & saved suggestion"), kind: .success)
                    case "deny": showToast(t("已拒绝该请求", "Request denied"), kind: .warning)
                    case "pass": showToast(t("已交回原客户端处理", "Passed to native client"), kind: .info)
                    default: showToast(t("已提交决策", "Decision sent"), kind: .info)
                    }
                } else {
                    showToast(t("该请求已过期或已在原端处理", "Expired or already handled natively"), kind: .warning)
                }
            }
        }
    }

    // MARK: - Decisions

    func decide(_ card: ApprovalCard, action: String, reason: String = "", answers: [String: String] = [:]) {
        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if denyingCardID == card.id {
            denyingCardID = nil
            denyReasonText = ""
        }
        if expandedCardID == card.id {
            expandedCardID = nil
        }
        if card.demo {
            let wasNonEmpty = !allCards.isEmpty
            demoCards.removeAll { $0.id == card.id }
            let answerSummary = answers.values.filter { !$0.isEmpty }.joined(separator: "；")
            let note = !trimmedReason.isEmpty ? trimmedReason : answerSummary
            demoHistory.insert(HistoryEntry(demo: card, outcome: action, reason: note), at: 0)
            syncSelection()
            syncTicker()
            onBadgeChanged?()
            switch action {
            case "allow":
                if !note.isEmpty {
                    showToast(t("示例：已提交（\(note.prefix(24))）", "Demo: Submitted (\(note.prefix(24)))"), kind: .success)
                } else {
                    showToast(t("示例：已允许本次", "Demo: Allowed once"), kind: .success)
                }
            case "allow_always": showToast(t("示例：已始终允许", "Demo: Always allowed"), kind: .success)
            case "deny": showToast(
                trimmedReason.isEmpty
                    ? t("示例：已拒绝", "Demo: Denied")
                    : t("示例：已带建议打回（\(trimmedReason.prefix(20))）", "Demo: Sent feedback (\(trimmedReason.prefix(20)))"),
                kind: .warning
            )
            case "pass": showToast(t("示例：已交回原端", "Demo: Passed to native client"), kind: .info)
            default: break
            }
            if wasNonEmpty && allCards.isEmpty {
                onAllCardsHandled?()
            }
            return
        }
        var payload: [String: Any] = ["cmd": "decide", "id": card.id, "action": action]
        if !trimmedReason.isEmpty {
            payload["reason"] = trimmedReason
        }
        if !answers.isEmpty {
            payload["answers"] = answers
        }
        send(payload)
    }

    func activeCard() -> ApprovalCard? {
        if let id = selectedCardID, let found = allCards.first(where: { $0.id == id }) {
            return found
        }
        return allCards.first
    }

    func moveSelection(delta: Int) {
        let list = allCards
        guard !list.isEmpty else { selectedCardID = nil; return }
        if let id = selectedCardID, let idx = list.firstIndex(where: { $0.id == id }) {
            let next = (idx + delta + list.count) % list.count
            selectedCardID = list[next].id
        } else {
            selectedCardID = list.first?.id
        }
    }

    func syncServiceConfig() {
        guard connected else { return }
        send([
            "cmd": "set_config",
            "auto_allow_readonly": autoAllowReadonly,
            "custom_danger_keywords": customDangerKeywords,
        ])
    }

    var safeBatchCount: Int {
        let keywords = customDangerKeywords
        return allCards.filter {
            $0.parsed.kind != .question && $0.effectiveRisk(customKeywords: keywords).level != .high
        }.count
    }

    func allowAllSafe() {
        let keywords = customDangerKeywords
        let targets = allCards.filter {
            $0.parsed.kind != .question && $0.effectiveRisk(customKeywords: keywords).level != .high
        }
        guard !targets.isEmpty else {
            showToast(t("没有可批量放行的非高危操作", "No non-high-risk cards to allow"), kind: .info)
            return
        }
        for card in targets {
            decide(card, action: "allow")
        }
        showToast(
            t("已批量允许 \(targets.count) 条非高危操作", "Allowed \(targets.count) non-high-risk items"),
            kind: .success
        )
    }

    func passAll() {
        let targets = allCards
        guard !targets.isEmpty else { return }
        for card in targets {
            decide(card, action: "pass")
        }
        showToast(
            t("已将全部 \(targets.count) 条交回原端", "Passed all \(targets.count) items back"),
            kind: .info
        )
    }

    func activateSourceApp(for source: String) {
        let running = NSWorkspace.shared.runningApplications
        let candidates: [String]
        switch source {
        case "Antigravity":
            candidates = ["antigravity"]
        case "Cursor":
            candidates = ["cursor"]
        case "Claude Code":
            candidates = ["claude", "warp", "iterm", "ghostty", "wezterm", "alacritty", "terminal"]
        case "Codex":
            candidates = ["codex", "warp", "iterm", "ghostty", "wezterm", "alacritty", "terminal"]
        case "WorkBuddy", "WorkBuddy AI":
            candidates = ["workbuddy"]
        case "Gemini CLI", "Qwen Code", "OpenCode":
            candidates = ["warp", "iterm", "ghostty", "wezterm", "alacritty", "terminal", "cursor", "visual studio code"]
        default:
            candidates = [source.lowercased(), "terminal"]
        }
        for needle in candidates {
            if let app = running.first(where: {
                let name = ($0.localizedName ?? "").lowercased()
                let bid = ($0.bundleIdentifier ?? "").lowercased()
                return name.contains(needle) || bid.contains(needle)
            }) {
                if #available(macOS 14.0, *) {
                    app.activate()
                } else {
                    app.activate(options: .activateIgnoringOtherApps)
                }
                return
            }
        }
        showToast(t("未找到运行中的 \(source) 窗口", "No running window found for \(source)"), kind: .warning)
    }

    func openDirectory(_ path: String) {
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open(url)
        } else {
            showToast(t("目录不存在", "Directory does not exist"), kind: .warning)
        }
    }

    func exportHistory() {
        let items = allHistory
        guard !items.isEmpty else {
            showToast(t("暂无可导出的记录", "No history to export"), kind: .info)
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let stamp = formatter.string(from: Date())
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = ["# Zhun Approval History (\(stamp))", ""]
        for item in items {
            let ts = timeFmt.string(from: item.decidedAt)
            lines.append("- **[\(item.outcomeLabel)]** `\(item.source)` · `\(item.tool)` · \(ts)")
            if !item.cwd.isEmpty {
                lines.append("  - CWD: `\(item.cwd)`")
            }
            lines.append("  - Summary: `\(item.summary)`")
            if !item.reason.isEmpty {
                lines.append("  - Note: \(item.reason)")
            }
        }
        let content = lines.joined(separator: "\n") + "\n"

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "zhun-history-\(stamp).md"
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                self?.showToast(self?.t("已导出审核日志", "Audit log exported") ?? "Exported", kind: .success)
            } catch {
                self?.showToast((self?.t("导出失败：", "Export failed: ") ?? "") + error.localizedDescription, kind: .error)
            }
        }
    }

    func clearHistory() {
        demoHistory.removeAll()
        if connected {
            send(["cmd": "clear_history"])
        } else {
            history.removeAll()
        }
        showToast(t("已清空本次审批记录", "History cleared"), kind: .info)
    }

    func addDemoCard(_ scenario: DemoScenario = .operation) {
        let card = ApprovalCard(demo: scenario)
        demoCards.append(card)
        selectedCardID = card.id
        activeTab = .queue
        syncTicker()
        onBadgeChanged?()
        if playSound {
            NSSound(named: NSSound.Name("Pop"))?.play()
        }
        onNewCards?()
    }

    private func syncSelection() {
        let list = allCards
        if list.isEmpty {
            selectedCardID = nil
            denyingCardID = nil
            denyReasonText = ""
        } else if selectedCardID == nil || !list.contains(where: { $0.id == selectedCardID }) {
            selectedCardID = list.first?.id
        }
    }

    private func syncTicker() {
        if allCards.isEmpty {
            tickTimer?.invalidate()
            tickTimer = nil
        } else if tickTimer == nil {
            now = Date()
            tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.now = Date()
                // Expire local demo cards smoothly
                let expired = self.demoCards.filter { $0.expiresAt <= self.now }
                if !expired.isEmpty {
                    let wasNonEmpty = !self.allCards.isEmpty
                    for card in expired {
                        self.demoHistory.insert(HistoryEntry(demo: card, outcome: "expired"), at: 0)
                    }
                    self.demoCards.removeAll { $0.expiresAt <= self.now }
                    self.syncSelection()
                    self.onBadgeChanged?()
                    if wasNonEmpty && self.allCards.isEmpty {
                        self.onAllCardsHandled?()
                    }
                }
                if self.allCards.isEmpty {
                    self.tickTimer?.invalidate()
                    self.tickTimer = nil
                }
            }
        }
    }

    // MARK: - Toast

    func showToast(_ text: String, kind: ToastMessage.Kind = .info) {
        toastWorkItem?.cancel()
        toast = ToastMessage(text: text, kind: kind)
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) {
                self?.toast = nil
            }
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: work)
    }

    // MARK: - Unified Agent Manager (via agents.py)

    private func runAgentsCLI(_ arguments: [String], completion: @escaping ([String: Any]?, String?) -> Void) {
        guard let script = Bundle.main.url(forResource: "agents", withExtension: "py") else {
            completion(nil, "缺少 agents.py 管理脚本")
            return
        }
        let resourceDir = script.deletingLastPathComponent().path
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            task.arguments = ["-I", "-B", script.path] + arguments + ["--source", resourceDir]
            task.standardInput = FileHandle.nullDevice
            let out = Pipe()
            let err = Pipe()
            task.standardOutput = out
            task.standardError = err
            do {
                try task.run()
                var data = Data()
                var errData = Data()
                let ioGroup = DispatchGroup()
                ioGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    data = out.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                ioGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errData = err.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }
                ioGroup.wait()
                task.waitUntilExit()
                if let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    DispatchQueue.main.async {
                        if parsed["ok"] as? Bool == true {
                            completion(parsed, nil)
                        } else {
                            completion(nil, parsed["error"] as? String ?? "操作失败")
                        }
                    }
                } else {
                    let errStr = String(decoding: errData, as: UTF8.self)
                    DispatchQueue.main.async {
                        completion(nil, errStr.isEmpty ? "返回格式异常" : errStr.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(nil, error.localizedDescription) }
            }
        }
    }

    func syncBridgeAndRefreshAgents() {
        runAgentsCLI(["sync-bridge"]) { [weak self] _, _ in
            self?.refreshAgents()
        }
    }

    private func applyAgentsSnapshot(_ rows: [[String: Any]]) {
        self.agents = rows.compactMap(AgentEntry.init)
        if let agy = self.agents.first(where: { $0.id == "antigravity" }),
           !agy.mode.isEmpty,
           agy.status == "connected" || agy.status == "needs_update" {
            self.antigravityMode = agy.mode
        }
    }

    func refreshAgents() {
        runAgentsCLI(["status"]) { [weak self] payload, error in
            guard let self = self else { return }
            if let rows = payload?["agents"] as? [[String: Any]] {
                self.applyAgentsSnapshot(rows)
            } else if let error = error {
                self.showToast(error, kind: .error)
            }
        }
    }

    func connectAgent(_ id: String, mode: String? = nil) {
        guard busyAgentID == nil else { return }
        busyAgentID = id
        var args = ["connect", "--agent", id]
        if id == "antigravity" {
            let chosen = mode ?? antigravityMode
            antigravityMode = chosen
            args += ["--mode", chosen]
        }
        runAgentsCLI(args) { [weak self] payload, error in
            guard let self = self else { return }
            self.busyAgentID = nil
            if let rows = payload?["agents"] as? [[String: Any]] {
                self.applyAgentsSnapshot(rows)
            }
            if let res = payload?["result"] as? [String: Any], let msg = res["message"] as? String {
                self.showToast(msg, kind: .success)
            } else if let error = error {
                self.showToast(self.t("接入失败：", "Connect failed: ") + error, kind: .error)
            }
        }
    }

    func setAntigravityMode(_ newMode: String) {
        guard newMode != antigravityMode else { return }
        antigravityMode = newMode
        if let agy = agents.first(where: { $0.id == "antigravity" }),
           agy.status == "connected" || agy.status == "needs_update" {
            connectAgent("antigravity", mode: newMode)
        }
    }

    func disconnectAgent(_ id: String) {
        guard busyAgentID == nil else { return }
        busyAgentID = id
        runAgentsCLI(["disconnect", "--agent", id]) { [weak self] payload, error in
            guard let self = self else { return }
            self.busyAgentID = nil
            if let rows = payload?["agents"] as? [[String: Any]] {
                self.applyAgentsSnapshot(rows)
            }
            if let res = payload?["result"] as? [String: Any], let msg = res["message"] as? String {
                self.showToast(msg, kind: .info)
            } else if let error = error {
                self.showToast(self.t("断开失败：", "Disconnect failed: ") + error, kind: .error)
            }
        }
    }

    func disconnectAllAgents() {
        guard busyAgentID == nil else { return }
        busyAgentID = "__all__"
        runAgentsCLI(["disconnect-all"]) { [weak self] payload, error in
            guard let self = self else { return }
            self.busyAgentID = nil
            if let rows = payload?["agents"] as? [[String: Any]] {
                self.applyAgentsSnapshot(rows)
            }
            if let res = payload?["result"] as? [String: Any], let msg = res["message"] as? String {
                self.showToast(msg, kind: .info)
            } else if let error = error {
                self.showToast(self.t("断开失败：", "Disconnect failed: ") + error, kind: .error)
            }
        }
    }

    // MARK: - Login Item (macOS 13+)

    func refreshLoginItemStatus() {
        if #available(macOS 13.0, *) {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                    showToast(t("已开启登录时自动启动", "Launch at login enabled"), kind: .success)
                } else {
                    try SMAppService.mainApp.unregister()
                    showToast(t("已关闭登录时自动启动", "Launch at login disabled"), kind: .info)
                }
                refreshLoginItemStatus()
            } catch {
                refreshLoginItemStatus()
                showToast(t("自启设置失败，请在系统设置 → 登录项中管理", "Manage Login Items in System Settings"), kind: .warning)
            }
        }
    }

    // MARK: - GitHub Releases Update Checker & In-App Self-Updater

    var shouldShowUpdateBanner: Bool {
        guard let update = availableUpdate else { return false }
        if updateState != .idle { return true }
        return dismissedUpdateTag != update.tagName
    }

    func dismissUpdateBanner() {
        guard !isUpdating else { return }
        if case .failed = updateState {
            updateState = .idle
        }
        dismissedUpdateTag = availableUpdate?.tagName
    }

    func openUpdateDownload() {
        guard let update = availableUpdate else { return }
        NSWorkspace.shared.open(update.releaseURL)
    }

    func installAvailableUpdate() {
        guard let update = availableUpdate, !isUpdating else { return }
        guard update.downloadURL != nil else {
            openUpdateDownload()
            return
        }
        dismissedUpdateTag = nil
        updater.startUpdate(
            update,
            onStateChange: { [weak self] state in
                guard let self = self else { return }
                self.updateState = state
                if case .failed(let message) = state {
                    self.showToast(message, kind: .warning)
                }
            },
            onReadyToRelaunch: { [weak self] in
                guard let self = self else { return }
                self.stop()
                NSApp.terminate(nil)
            }
        )
    }

    func cancelUpdate() {
        guard isUpdating else { return }
        updater.cancel()
        updateState = .idle
        showToast(t("已取消更新", "Update cancelled"), kind: .info)
    }

    func checkForUpdates(manual: Bool) {
        guard !isCheckingUpdate, !isUpdating else { return }
        let defaults = UserDefaults.standard
        if !manual {
            guard autoCheckUpdates else { return }
            let lastCheck = defaults.double(forKey: "zhun.lastUpdateCheck")
            if lastCheck > 0 && Date().timeIntervalSince1970 - lastCheck < 86400 {
                return
            }
        }
        guard let url = URL(string: "https://api.github.com/repos/xxxyuanin/zhun/releases/latest") else { return }

        isCheckingUpdate = true
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Zhun/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isCheckingUpdate = false
                if let error = error {
                    if manual {
                        self.showToast(
                            self.t("检查更新失败：\(error.localizedDescription)", "Update check failed: \(error.localizedDescription)"),
                            kind: .warning
                        )
                    }
                    return
                }
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let data = data,
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let tag = obj["tag_name"] as? String,
                      let htmlStr = obj["html_url"] as? String,
                      let releaseURL = URL(string: htmlStr) else {
                    if manual {
                        self.showToast(self.t("暂未获取到版本信息，请稍后再试", "Could not fetch release info"), kind: .warning)
                    }
                    return
                }

                defaults.set(Date().timeIntervalSince1970, forKey: "zhun.lastUpdateCheck")
                let cleanVersion = tag.replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
                var zipURL: URL? = nil
                var sha256URL: URL? = nil
                if let assets = obj["assets"] as? [[String: Any]] {
                    for asset in assets {
                        guard let name = asset["name"] as? String,
                              let dl = asset["browser_download_url"] as? String,
                              let parsed = URL(string: dl) else { continue }
                        if name == "Zhun-macos-universal.zip" {
                            zipURL = parsed
                        } else if name == "Zhun-macos-universal.zip.sha256" {
                            sha256URL = parsed
                        } else if name.hasSuffix(".zip") && zipURL == nil {
                            zipURL = parsed
                        } else if name.hasSuffix(".sha256") && sha256URL == nil {
                            sha256URL = parsed
                        }
                    }
                }

                if UpdateInfo.isNewer(tag, than: self.currentVersion) {
                    self.availableUpdate = UpdateInfo(
                        version: cleanVersion,
                        tagName: tag,
                        releaseURL: releaseURL,
                        downloadURL: zipURL,
                        sha256URL: sha256URL
                    )
                    if manual {
                        self.dismissedUpdateTag = nil
                        self.showToast(self.t("发现新版本 \(tag)", "New version \(tag) available"), kind: .info)
                    }
                } else {
                    self.availableUpdate = nil
                    if manual {
                        self.showToast(self.t("当前已是最新版本 (v\(self.currentVersion))", "You're up to date (v\(self.currentVersion))"), kind: .success)
                    }
                }
            }
        }.resume()
    }
}
