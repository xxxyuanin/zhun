import AppKit
import SwiftUI

struct VisualEffectSurface: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

final class DragHandleNSView: NSView {
    var onDetached: (() -> Void)?
    var onTap: (() -> Void)?
    private var initialMouse: NSPoint = .zero
    private var initialOrigin: NSPoint = .zero
    private var didMove = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        initialMouse = NSEvent.mouseLocation
        initialOrigin = window?.frame.origin ?? .zero
        didMove = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window = window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - initialMouse.x
        let dy = current.y - initialMouse.y
        if !didMove && hypot(dx, dy) > 3 {
            didMove = true
            onDetached?()
        }
        if didMove {
            window.setFrameOrigin(NSPoint(x: initialOrigin.x + dx, y: initialOrigin.y + dy))
        }
    }

    override func mouseUp(with event: NSEvent) {
        if !didMove {
            onTap?()
        }
    }
}

struct HeaderDragSurface: NSViewRepresentable {
    var onDetached: () -> Void
    var onTap: (() -> Void)? = nil

    func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView()
        view.onDetached = onDetached
        view.onTap = onTap
        return view
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {
        nsView.onDetached = onDetached
        nsView.onTap = onTap
    }
}

extension View {
    @ViewBuilder
    func onValueChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, *) {
            self.onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            self.onChange(of: value, perform: action)
        }
    }
}

struct ZhunRootView: View {
    @ObservedObject var store: DeskStore
    var isDetached: () -> Bool
    var onClose: () -> Void
    var onCollapseToPill: () -> Void
    var onExpandFromPill: () -> Void
    var onDetachedByDrag: () -> Void
    var onPillDetachedByDrag: () -> Void
    var onReanchor: () -> Void
    var onPreferredHeight: (CGFloat) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var desiredHeight: CGFloat {
        switch store.activeTab {
        case .queue:
            if store.allCards.isEmpty {
                return store.serviceError != nil ? 330 : 285
            }
            if store.allCards.count == 1 {
                let first = store.allCards.first
                let isExpanded = first != nil && store.expandedCardID == first?.id
                if first?.parsed.kind == .question || first?.parsed.kind == .plan {
                    return isExpanded ? 600 : 540
                }
                let extra: CGFloat = (store.denyingCardID != nil ? 44 : 0)
                    + (first?.suggestionSummary != nil ? 40 : 0)
                    + (isExpanded ? 130 : 0)
                return min(600, 456 + extra)
            }
            return 580
        case .history:
            return store.allHistory.isEmpty ? 285 : 460
        case .agents:
            return 565
        case .settings:
            return 580
        }
    }

    var body: some View {
        Group {
            if store.isCompactPill {
                CompactPillView(
                    store: store,
                    onExpand: onExpandFromPill,
                    onClose: onClose,
                    onDragDetached: onPillDetachedByDrag
                )
            } else {
                expandedBody
            }
        }
        .onAppear {
            onPreferredHeight(desiredHeight)
        }
        .onValueChange(of: desiredHeight) { newHeight in
            onPreferredHeight(newHeight)
        }
    }

    private var expandedBody: some View {
        ZStack(alignment: .bottom) {
            VisualEffectSurface(material: .hudWindow, blendingMode: .behindWindow)

            VStack(spacing: 0) {
                headerBar
                tabBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                if let update = store.availableUpdate, store.shouldShowUpdateBanner {
                    updateBannerView(update)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }

                Divider().opacity(0.45)

                Group {
                    switch store.activeTab {
                    case .queue:
                        QueueTabView(store: store)
                    case .history:
                        HistoryTabView(store: store)
                    case .agents:
                        AgentsTabView(store: store)
                    case .settings:
                        SettingsTabView(store: store)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let toast = store.toast {
                ToastPill(toast: toast)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.15) : Color.black.opacity(0.1),
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private func updateBannerView(_ update: UpdateInfo) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                switch store.updateState {
                case .idle:
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                    Text(store.t("发现新版本 \(update.tagName)", "Update available: \(update.tagName)"))
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(store.t("立即更新", "Update Now")) {
                        store.installAvailableUpdate()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    Button {
                        store.dismissUpdateBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(store.t("暂不提示", "Dismiss"))

                case .downloading(let progress):
                    ProgressView()
                        .controlSize(.mini)
                    if let progress = progress {
                        Text(store.t(
                            "正在下载 \(update.tagName) (\(Int(round(progress * 100)))%)",
                            "Downloading \(update.tagName) (\(Int(round(progress * 100)))%)"
                        ))
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .lineLimit(1)
                    } else {
                        Text(store.t("正在下载 \(update.tagName)…", "Downloading \(update.tagName)…"))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button(store.t("取消", "Cancel")) {
                        store.cancelUpdate()
                    }
                    .font(.system(size: 10.5))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)

                case .verifying:
                    ProgressView()
                        .controlSize(.mini)
                    Text(store.t("正在校验安装包…", "Verifying update…"))
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)

                case .installing:
                    ProgressView()
                        .controlSize(.mini)
                    Text(store.t("正在安装并重启…", "Installing & restarting…"))
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)

                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    Text(store.t("更新失败，可重试或手动下载", "Update failed. Retry or download manually"))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(store.t("重试", "Retry")) {
                        store.installAvailableUpdate()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    Button(store.t("手动", "Manual")) {
                        store.openUpdateDownload()
                    }
                    .font(.system(size: 10.5))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button {
                        store.dismissUpdateBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(store.t("关闭提示", "Dismiss"))
                }
            }

            if case .downloading(let progress) = store.updateState, let progress = progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(Color.accentColor)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            bannerTint.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private var bannerTint: Color {
        if case .failed = store.updateState {
            return .orange
        }
        return Color.accentColor
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if let headerImg = MenuBarIconLoader.headerImage() {
                    Image(nsImage: headerImg)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 26, height: 26)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(white: 0.12))
                            .frame(width: 22, height: 22)
                        Text("准")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }

                Text("Zhun")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))

                Circle()
                    .fill(store.connected ? Color.green : (store.serviceError != nil ? Color.red : Color.orange))
                    .frame(width: 6.5, height: 6.5)
                    .help(store.connected ? store.t("本地审批服务已就绪", "Local approval service ready") : (store.serviceError ?? store.t("正在连接本地服务", "Connecting to local service")))

                if store.serviceError != nil {
                    Button(store.t("重连", "Reconnect")) {
                        store.startService()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                if isDetached() {
                    Button(action: {
                        store.isPinned = false
                        onReanchor()
                    }) {
                        Image(systemName: "arrow.up.to.line")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(store.t("吸附回菜单栏下方", "Snap back to menu bar"))
                }

                if !store.allCards.isEmpty {
                    Button(action: onCollapseToPill) {
                        Image(systemName: "rectangle.compress.vertical")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 24, height: 24)
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(store.t("折叠为迷你悬浮条", "Collapse to mini floating pill"))
                }

                Button(action: { store.isPinned.toggle() }) {
                    Image(systemName: store.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .medium))
                        .rotationEffect(.degrees(store.isPinned ? 0 : 35))
                        .frame(width: 24, height: 24)
                        .background(
                            store.isPinned ? Color.accentColor.opacity(0.16) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .foregroundStyle(store.isPinned ? Color.accentColor : Color.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.isPinned ? store.t("已固定悬浮（点击取消固定）", "Pinned floating window (click to unpin)") : store.t("固定为悬浮窗（拖拽顶栏也可独立悬浮）", "Pin as floating window (or drag header)"))

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.t("收起 (Esc)", "Close (Esc)"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(HeaderDragSurface(onDetached: onDetachedByDrag))
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            tabButton(.queue, title: store.t("待批", "Queue"), badge: store.allCards.count, accentBadge: true)
            tabButton(.history, title: store.t("记录", "History"), badge: 0, accentBadge: false)
            tabButton(.agents, title: store.t("接入", "Agents"), badge: store.needsUpdateCount, accentBadge: false, warningDot: store.needsUpdateCount > 0)
            tabButton(.settings, title: store.t("设置", "Settings"), badge: 0, accentBadge: false, warningDot: store.availableUpdate != nil)
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func tabButton(
        _ tab: DeskTab,
        title: String,
        badge: Int,
        accentBadge: Bool,
        warningDot: Bool = false
    ) -> some View {
        let selected = store.activeTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                store.activeTab = tab
            }
            if tab == .agents {
                store.refreshAgents()
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                if accentBadge && badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            selected ? Color.accentColor : Color.primary.opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(selected ? Color.white : Color.primary)
                } else if warningDot {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                selected ? Color(nsColor: .controlBackgroundColor).opacity(0.85) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Compact Floating Pill

struct CompactPillView: View {
    @ObservedObject var store: DeskStore
    var onExpand: () -> Void
    var onClose: () -> Void
    var onDragDetached: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isPulsing = false

    private var card: ApprovalCard? {
        store.activeCard()
    }

    private func activeRisk(for card: ApprovalCard) -> RiskAssessment {
        card.effectiveRisk(customKeywords: store.customDangerKeywords)
    }

    var body: some View {
        let currentCard = card
        let risk = currentCard.map(activeRisk(for:))
        let isHighRisk = risk?.level == .high
        let remaining = currentCard?.remainingSeconds(at: store.now) ?? 0
        let progress = currentCard?.progress(at: store.now) ?? 0
        let timerColor: Color = remaining <= 10 ? .red : (remaining <= 25 ? .orange : .secondary)

        ZStack(alignment: .bottom) {
            VisualEffectSurface(material: .hudWindow, blendingMode: .behindWindow)

            if let card = currentCard {
                let badgeColor: Color = isHighRisk
                    ? .red
                    : (risk?.level == .caution ? .orange : agentTint(for: card.source))
                let canQuickAllow = !isHighRisk
                    && card.parsed.kind != .question
                    && card.parsed.kind != .plan

                HStack(spacing: 8) {
                    // Clickable + draggable summary area
                    HStack(spacing: 8) {
                        Text("\(store.allCards.count)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .frame(minWidth: 21, minHeight: 21)
                            .padding(.horizontal, store.allCards.count > 9 ? 5 : 0)
                            .background(badgeColor, in: Capsule())

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 4) {
                                Text(card.source)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(agentTint(for: card.source))
                                    .lineLimit(1)
                                Text("·")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                                Text(card.parsed.localizedHeadline)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if isHighRisk {
                                    Text(store.t("高危", "Risk"))
                                        .font(.system(size: 9.5, weight: .bold))
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 1)
                                        .background(Color.red.opacity(0.18), in: Capsule())
                                        .foregroundStyle(.red)
                                }
                            }

                            Text(card.compactPreview)
                                .font(.system(
                                    size: 10.5,
                                    design: (card.parsed.kind == .bash || card.parsed.kind == .file) ? .monospaced : .default
                                ))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text("\(remaining)s")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(timerColor)
                    }
                    .contentShape(Rectangle())
                    .background(HeaderDragSurface(onDetached: onDragDetached, onTap: onExpand))
                    .help(store.t("点击展开审批看板，拖动可移动位置", "Click to expand approval panel, drag to move"))

                    // Quick primary action
                    if canQuickAllow {
                        Button {
                            store.decide(card, action: "allow")
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text(store.t("允许", "Allow"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(nsColor: .systemGreen))
                        .controlSize(.small)
                        .help(store.t("直接允许本次操作", "Allow this request directly"))
                    } else {
                        Button {
                            onExpand()
                        } label: {
                            Text(
                                isHighRisk
                                    ? store.t("查看", "Review")
                                    : (card.parsed.kind == .question ? store.t("回答", "Answer") : store.t("查看", "Review"))
                            )
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isHighRisk ? .red : Color.accentColor)
                        .controlSize(.small)
                        .help(store.t("展开查看详情并决定", "Expand to review details"))
                    }

                    // Expand chevron
                    Button(action: onExpand) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(store.t("展开审批看板", "Expand panel"))

                    // Hide to menu bar
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .foregroundStyle(.tertiary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(store.t("收起至菜单栏", "Hide to menu bar"))
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Subtle bottom countdown progress bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.primary.opacity(0.06))
                        Rectangle()
                            .fill(remaining <= 10 ? Color.red : (remaining <= 25 ? Color.orange : agentTint(for: card.source)))
                            .frame(width: max(0, geo.size.width * progress))
                            .animation(.linear(duration: 0.45), value: progress)
                    }
                }
                .frame(height: 2.5)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.green)
                    Text(store.t("待审批已全部处理", "All approvals cleared"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isPulsing
                        ? Color.accentColor.opacity(0.75)
                        : (isHighRisk
                            ? Color.red.opacity(0.55)
                            : (colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12))),
                    lineWidth: (isPulsing || isHighRisk) ? 1.4 : 1
                )
        )
        .onValueChange(of: store.pillPulseToken) { _ in
            withAnimation(.easeOut(duration: 0.16)) {
                isPulsing = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                withAnimation(.easeOut(duration: 0.35)) {
                    isPulsing = false
                }
            }
        }
    }
}

// MARK: - Queue Tab

struct QueueTabView: View {
    @ObservedObject var store: DeskStore

    var body: some View {
        VStack(spacing: 0) {
            if let error = store.serviceError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    Button(store.t("重试", "Retry")) { store.startService() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }

            if store.allCards.isEmpty {
                emptyState
            } else {
                if store.allCards.count >= 2 {
                    HStack(spacing: 8) {
                        Text(store.t("待处理 \(store.allCards.count) 项", "\(store.allCards.count) Pending"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.safeBatchCount > 0 {
                            Button {
                                store.allowAllSafe()
                            } label: {
                                Label(
                                    store.t("允许非高危 (\(store.safeBatchCount))", "Allow Safe (\(store.safeBatchCount))"),
                                    systemImage: "checkmark.circle"
                                )
                                .font(.system(size: 10.5, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(.green)
                            .controlSize(.mini)
                            .help(store.t("批量允许所有非高危且非询问类请求", "Allow all non-high-risk, non-question requests"))
                        }
                        Button {
                            store.passAll()
                        } label: {
                            Text(store.t("全部交回", "Pass All"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 9)
                    .padding(.bottom, 2)
                }

                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(store.allCards) { card in
                            ApprovalCardView(
                                card: card,
                                store: store,
                                isSelected: store.selectedCardID == card.id || (store.selectedCardID == nil && store.allCards.first?.id == card.id)
                            )
                        }
                    }
                    .padding(14)
                }

                shortcutFooter
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 6)
            if let emblem = MenuBarIconLoader.templateImage() {
                Image(nsImage: emblem)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .foregroundStyle(.secondary.opacity(0.75))
            } else {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.75))
            }

            VStack(spacing: 4) {
                Text(store.t("暂无待批复操作", "No Pending Approvals"))
                    .font(.system(size: 14, weight: .semibold))
                Text(store.connected ? store.t("各 AI 工具发起权限审批时，会实时汇聚到这里。", "Approval requests from connected AI agents will appear here live.") : store.t("正在建立本地安全管道…", "Connecting to local secure socket…"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if !store.connectedAgentNames.isEmpty {
                HStack(spacing: 5) {
                    ForEach(store.connectedAgentNames.prefix(4), id: \.self) { name in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(agentTint(for: name))
                                .frame(width: 5, height: 5)
                            Text(name)
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }
            } else {
                Button {
                    store.activeTab = .agents
                    store.refreshAgents()
                } label: {
                    Label(store.t("接入 AI 工具", "Connect AI Agents"), systemImage: "plus.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                Button(store.t("一般操作", "Action")) { store.addDemoCard(.operation) }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
                Button(store.t("询问建议", "Question")) { store.addDemoCard(.question) }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
                Button(store.t("方案审批", "Plan")) { store.addDemoCard(.plan) }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
                Button(store.t("高危命令", "High Risk")) { store.addDemoCard(.highRisk) }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var shortcutFooter: some View {
        HStack(spacing: 10) {
            shortcutHint("⌘↩", store.t("允许", "Allow"))
            shortcutHint("⌘⌫", store.t("拒绝", "Deny"))
            shortcutHint("⌥↩", store.t("交回原端", "Pass"))
            Spacer()
            shortcutHint("Esc", store.t("收起", "Hide"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.035))
        .overlay(alignment: .top) { Divider().opacity(0.4) }
    }

    private func shortcutHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text(key)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }
}

struct ApprovalCardView: View {
    let card: ApprovalCard
    @ObservedObject var store: DeskStore
    let isSelected: Bool

    @State private var showRawJSON = false
    @State private var selectedOptions: [String: [String]] = [:]
    @State private var customSuggestion: String = ""
    @FocusState private var reasonFocused: Bool

    private var remaining: Int { card.remainingSeconds(at: store.now) }
    private var progress: Double { card.progress(at: store.now) }
    private var timerColor: Color {
        if remaining <= 10 { return .red }
        if remaining <= 25 { return .orange }
        return .secondary
    }
    private var isDenyingThis: Bool { store.denyingCardID == card.id }
    private var trimmedCustomSuggestion: String {
        customSuggestion.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var hasQuestionSelection: Bool {
        selectedOptions.values.contains { !$0.isEmpty }
    }
    private var canSubmitQuestion: Bool {
        hasQuestionSelection || !trimmedCustomSuggestion.isEmpty
    }

    private func toggleOption(_ optionLabel: String, for prompt: QuestionPrompt) {
        var list = selectedOptions[prompt.question] ?? []
        if prompt.multiSelect {
            if let idx = list.firstIndex(of: optionLabel) {
                list.remove(at: idx)
            } else {
                list.append(optionLabel)
            }
        } else {
            if list == [optionLabel] {
                list = []
            } else {
                list = [optionLabel]
            }
        }
        selectedOptions[prompt.question] = list
    }

    private func isOptionSelected(_ optionLabel: String, for prompt: QuestionPrompt) -> Bool {
        selectedOptions[prompt.question]?.contains(optionLabel) ?? false
    }

    private func submitQuestionAnswer() {
        var answers: [String: String] = [:]
        for prompt in card.parsed.questions {
            let chosen = selectedOptions[prompt.question] ?? []
            if !chosen.isEmpty {
                answers[prompt.question] = chosen.joined(separator: ", ")
            }
        }
        let custom = trimmedCustomSuggestion
        if !custom.isEmpty {
            if card.parsed.questions.count == 1, let onlyQ = card.parsed.questions.first?.question {
                if let existing = answers[onlyQ], !existing.isEmpty {
                    answers[onlyQ] = existing + "（补充建议：" + custom + "）"
                } else {
                    answers[onlyQ] = custom
                }
            } else if answers.isEmpty, let firstQ = card.parsed.questions.first?.question {
                answers[firstQ] = custom
            }
        }
        guard !answers.isEmpty || !custom.isEmpty else {
            store.showToast(store.t("请先点选建议选项，或在下方输入你的建议", "Select an option or type your suggestion first"), kind: .warning)
            return
        }
        store.decide(card, action: "allow", reason: custom, answers: answers)
    }

    private var activeRisk: RiskAssessment {
        card.effectiveRisk(customKeywords: store.customDangerKeywords)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Subtle top countdown progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.06))
                    Rectangle()
                        .fill(remaining <= 10 ? Color.red : (remaining <= 25 ? Color.orange : agentTint(for: card.source)))
                        .frame(width: max(0, geo.size.width * progress))
                        .animation(.linear(duration: 0.45), value: progress)
                }
            }
            .frame(height: 2.5)

            VStack(alignment: .leading, spacing: 9) {
                // Header row: Clickable Source badge + Tool name + Risk pill + Countdown
                HStack(spacing: 6) {
                    Button {
                        store.activateSourceApp(for: card.source)
                    } label: {
                        HStack(spacing: 3) {
                            Text(card.demo ? store.t("示例 · \(card.source)", "Demo · \(card.source)") : card.source)
                                .font(.system(size: 10.5, weight: .semibold))
                            Image(systemName: "arrow.up.forward")
                                .font(.system(size: 8, weight: .bold))
                                .opacity(0.75)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(agentTint(for: card.source).opacity(0.16), in: Capsule())
                        .foregroundStyle(agentTint(for: card.source))
                    }
                    .buttonStyle(.plain)
                    .help(store.t("点击切回 \(card.source) 窗口", "Jump back to \(card.source)"))

                    HStack(spacing: 4) {
                        Image(systemName: card.parsed.iconName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(card.parsed.localizedHeadline)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                    }

                    if activeRisk.level != .normal {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5))
                            Text(card.localizedRiskLabel(for: activeRisk))
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (activeRisk.level == .high ? Color.red : Color.orange).opacity(0.16),
                            in: Capsule()
                        )
                        .foregroundStyle(activeRisk.level == .high ? Color.red : Color.orange)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                            .font(.system(size: 9.5))
                        Text("\(remaining)s")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                    }
                    .foregroundStyle(timerColor)
                }

                // Context row: Directory & Session
                HStack(spacing: 8) {
                    if !card.directory.isEmpty {
                        HStack(spacing: 4) {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(card.directory, forType: .string)
                                store.showToast(store.t("已复制工作目录路径", "Copied directory path"), kind: .info)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 10))
                                    Text(card.directoryName)
                                        .font(.system(size: 11))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(card.directory + store.t("（点击复制）", " (click to copy)"))

                            Button {
                                store.openDirectory(card.directory)
                            } label: {
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help(store.t("在 Finder 中打开目录", "Reveal directory in Finder"))
                        }
                    }

                    HStack(spacing: 3) {
                        Image(systemName: "number")
                            .font(.system(size: 9.5))
                        Text(card.shortSession)
                            .font(.system(size: 10.5, design: .monospaced))
                    }
                    .foregroundStyle(.tertiary)
                    .help(store.t("会话 ID: ", "Session ID: ") + card.session)

                    Spacer()

                    if card.truncated {
                        Text(store.t("已截断", "Truncated"))
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }

                // Semantic Payload Preview
                payloadSection

                // Permission Suggestion Banner (Accept / Always Allow)
                if let suggestion = card.suggestionSummary, card.supportsAlwaysAllow {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                            .foregroundStyle(.teal)
                        Text(suggestion)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button {
                            store.decide(card, action: "allow_always")
                        } label: {
                            Text(store.t("始终允许", "Always Allow"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.teal)
                        .controlSize(.mini)
                        .help(store.t("允许并采纳权限建议 (⇧⌘↩)", "Allow & accept suggestion (⇧⌘↩)"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                // Inline Custom Suggestion Input for Question & Plan Cards
                if card.parsed.kind == .question {
                    TextField(store.t("填入自己的建议或补充说明（可选）", "Add your own suggestion or note (optional)"), text: $customSuggestion)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                        .onSubmit {
                            if canSubmitQuestion {
                                submitQuestionAnswer()
                            }
                        }
                } else if card.parsed.kind == .plan {
                    TextField(store.t("输入修改建议（留空则直接批准方案）", "Type revision feedback (leave empty to approve)"), text: $customSuggestion)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                        .onSubmit {
                            if !trimmedCustomSuggestion.isEmpty {
                                store.decide(card, action: "deny", reason: trimmedCustomSuggestion)
                            }
                        }
                }

                // Optional Deny Reason Input (for regular command/tool cards)
                if isDenyingThis && card.parsed.kind != .plan {
                    HStack(spacing: 6) {
                        TextField(store.t("输入拒绝原因，回车提交（可选）", "Optional reason for denial, press Return"), text: $store.denyReasonText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .focused($reasonFocused)
                            .onSubmit {
                                store.decide(card, action: "deny", reason: store.denyReasonText)
                            }
                        Button(store.t("拒绝", "Deny")) {
                            store.decide(card, action: "deny", reason: store.denyReasonText)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                    }
                    .onAppear { reasonFocused = true }
                }

                // Action Row
                if card.parsed.kind == .question {
                    HStack(spacing: 7) {
                        Button {
                            submitQuestionAnswer()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "paperplane.fill")
                                    .font(.system(size: 10.5))
                                Text(hasQuestionSelection ? store.t("提交选择", "Submit Choice") : (trimmedCustomSuggestion.isEmpty ? store.t("提交回复", "Submit Reply") : store.t("提交建议", "Send Advice")))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(nsColor: .systemGreen))
                        .disabled(!canSubmitQuestion)

                        Button {
                            store.decide(card, action: "pass")
                        } label: {
                            Text(store.t("原端回答", "Answer Natively"))
                                .font(.system(size: 11.5))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .help(store.t("交回原客户端原生界面回答 (⌥↩)", "Hand back to native client UI (⌥↩)"))

                        Button {
                            store.decide(card, action: "deny", reason: trimmedCustomSuggestion)
                        } label: {
                            Text(store.t("拒绝", "Deny"))
                                .font(.system(size: 11.5))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    }
                } else if card.parsed.kind == .plan {
                    HStack(spacing: 7) {
                        if !trimmedCustomSuggestion.isEmpty {
                            Button {
                                store.decide(card, action: "deny", reason: trimmedCustomSuggestion)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text(store.t("带建议打回", "Request Changes"))
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)

                            Button {
                                store.decide(card, action: "allow")
                            } label: {
                                Text(store.t("仍批准", "Approve"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                            .tint(.green)
                        } else {
                            Button {
                                store.decide(card, action: "allow")
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                    Text(store.t("批准方案", "Approve Plan"))
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(nsColor: .systemGreen))

                            Button {
                                store.decide(card, action: "deny")
                            } label: {
                                Text(store.t("拒绝", "Deny"))
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                        }

                        Button {
                            store.decide(card, action: "pass")
                        } label: {
                            Text(store.t("交回原端", "Pass"))
                                .font(.system(size: 11.5))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .help(store.t("不作决定，立即交回原客户端处理 (⌥↩)", "Release back to native client immediately (⌥↩)"))
                    }
                } else {
                    HStack(spacing: 7) {
                        Button {
                            store.decide(card, action: "allow")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                Text(card.parsed.primaryAllowLabel)
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(activeRisk.level == .high ? .orange : Color(nsColor: .systemGreen))
                        .controlSize(.regular)

                        HStack(spacing: 1) {
                            Button {
                                store.decide(card, action: "deny")
                            } label: {
                                Text(card.source == "OpenCode" ? store.t("拒绝会话", "Reject") : store.t("拒绝", "Deny"))
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)

                            if card.source != "OpenCode" {
                                Button {
                                    if isDenyingThis {
                                        store.denyingCardID = nil
                                        store.denyReasonText = ""
                                    } else {
                                        store.selectedCardID = card.id
                                        store.denyingCardID = card.id
                                        store.denyReasonText = ""
                                    }
                                } label: {
                                    Image(systemName: isDenyingThis ? "chevron.up" : "text.bubble")
                                        .font(.system(size: 10.5))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 6)
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .help(store.t("附带拒绝原因", "Deny with reason"))
                            }
                        }

                        Button {
                            store.decide(card, action: "pass")
                        } label: {
                            Text(store.t("交回原端", "Pass"))
                                .font(.system(size: 11.5))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .help(store.t("不作决定，立即交回原客户端处理 (⌥↩)", "Release back to native client immediately (⌥↩)"))
                    }
                }
            }
            .padding(12)
        }
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.62),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    activeRisk.level == .high
                        ? Color.red.opacity(0.45)
                        : (isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.09)),
                    lineWidth: isSelected || activeRisk.level == .high ? 1.2 : 0.8
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectedCardID = card.id
        }
    }

    @ViewBuilder
    private var payloadSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !card.parsed.questions.isEmpty && !showRawJSON {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(card.parsed.questions) { item in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Text(item.question)
                                        .font(.system(size: 12, weight: .semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                    if item.multiSelect {
                                        Text(store.t("可多选", "Multi-select"))
                                            .font(.system(size: 9.5, weight: .medium))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                if !item.options.isEmpty {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(item.options) { opt in
                                            let chosen = isOptionSelected(opt.label, for: item)
                                            Button {
                                                store.selectedCardID = card.id
                                                toggleOption(opt.label, for: item)
                                            } label: {
                                                HStack(alignment: .top, spacing: 7) {
                                                    Image(systemName: item.multiSelect
                                                          ? (chosen ? "checkmark.square.fill" : "square")
                                                          : (chosen ? "checkmark.circle.fill" : "circle"))
                                                        .font(.system(size: 12.5))
                                                        .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                                                        .padding(.top, 1)

                                                    VStack(alignment: .leading, spacing: 1.5) {
                                                        Text(opt.label)
                                                            .font(.system(size: 11.5, weight: chosen ? .semibold : .regular))
                                                            .foregroundStyle(.primary)
                                                            .multilineTextAlignment(.leading)
                                                        if let desc = opt.description, !desc.isEmpty {
                                                            Text(desc)
                                                                .font(.system(size: 10))
                                                                .foregroundStyle(.secondary)
                                                                .multilineTextAlignment(.leading)
                                                        }
                                                    }
                                                    Spacer(minLength: 0)
                                                }
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 5.5)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .background(
                                                    chosen ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045),
                                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                        .strokeBorder(
                                                            chosen ? Color.accentColor.opacity(0.45) : Color.clear,
                                                            lineWidth: 1
                                                        )
                                                )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 190)
            }

            if !card.parsed.fields.isEmpty && !showRawJSON {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(card.parsed.fields) { row in
                        HStack(alignment: .top, spacing: 6) {
                            Text(row.key)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(row.value)
                                .font(.system(size: 11))
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let displayPath = card.displayFilePath, let fullPath = card.parsed.filePath {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(fullPath, forType: .string)
                    store.showToast(store.t("已复制文件路径", "Copied file path"), kind: .info)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(displayPath)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(fullPath + store.t("（点击复制）", " (click to copy)"))
            }

            if !card.parsed.patterns.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(card.parsed.patterns.prefix(4), id: \.self) { pat in
                        Text(pat)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }

            if let subtitle = card.parsed.subtitle, !subtitle.isEmpty, card.parsed.kind != .opencode {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if !card.parsed.diffLines.isEmpty && !showRawJSON {
                let isExpanded = store.expandedCardID == card.id
                let boxHeight: CGFloat = isExpanded ? 240 : 120
                ZStack(alignment: .topTrailing) {
                    ScrollView([.vertical, .horizontal]) {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(card.parsed.diffLines) { line in
                                let prefix: String = {
                                    switch line.kind {
                                    case .removed: return "−"
                                    case .added: return "+"
                                    case .context: return " "
                                    }
                                }()
                                let bg: Color = {
                                    switch line.kind {
                                    case .removed: return Color.red.opacity(0.14)
                                    case .added: return Color.green.opacity(0.14)
                                    case .context: return Color.clear
                                    }
                                }()
                                let fg: Color = {
                                    switch line.kind {
                                    case .removed: return Color.red
                                    case .added: return Color(nsColor: .systemGreen)
                                    case .context: return Color.secondary
                                    }
                                }()
                                HStack(alignment: .top, spacing: 6) {
                                    Text(prefix)
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(fg)
                                        .frame(width: 10, alignment: .center)
                                    Text(line.text.isEmpty ? " " : line.text)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(line.kind == .context ? Color.secondary : Color.primary)
                                        .textSelection(.enabled)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(bg)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: true)
                        .frame(minWidth: 340, alignment: .leading)
                        .padding(.vertical, 6)
                        .padding(.trailing, 24)
                    }
                    .frame(maxHeight: boxHeight)
                    .background(Color.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7)
                    )

                    if let code = card.parsed.codeBlock, !code.isEmpty {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(code, forType: .string)
                            store.showToast(store.t("已复制新代码", "Copied new snippet"), kind: .info)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                                .padding(5)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .padding(5)
                        .help(store.t("复制新代码", "Copy new snippet"))
                    }
                }
            } else if let code = card.parsed.codeBlock, !code.isEmpty, !showRawJSON {
                let isExpanded = store.expandedCardID == card.id
                let boxHeight: CGFloat = isExpanded ? 235 : (card.parsed.kind == .plan ? 145 : 108)
                let preserveLines = card.parsed.kind == .file

                ZStack(alignment: .topTrailing) {
                    Group {
                        if preserveLines {
                            ScrollView([.vertical, .horizontal]) {
                                Text(code)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineSpacing(2.5)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: true, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(9)
                                    .padding(.trailing, 24)
                            }
                        } else {
                            ScrollView(.vertical) {
                                Text(card.parsed.kind == .bash ? "$ " + code : code)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineSpacing(2.5)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(9)
                                    .padding(.trailing, 24)
                            }
                        }
                    }
                    .frame(maxHeight: boxHeight)
                    .background(Color.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7)
                    )

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        store.showToast(store.t("已复制内容", "Copied"), kind: .info)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                            .padding(5)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(5)
                    .help(store.t("复制", "Copy"))
                }
            }

            if showRawJSON {
                ScrollView([.vertical, .horizontal]) {
                    Text(card.parsed.rawJSON)
                        .font(.system(size: 11, design: .monospaced))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                }
                .frame(maxHeight: store.expandedCardID == card.id ? 235 : 150)
                .background(Color.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7)
                )
            }

            HStack(spacing: 12) {
                if card.parsed.isExpandableCode && !showRawJSON {
                    let isExpanded = store.expandedCardID == card.id
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            store.expandedCardID = isExpanded ? nil : card.id
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(
                                isExpanded
                                    ? store.t("收起内容", "Collapse")
                                    : store.t("展开全文（\(card.parsed.codeLineCount) 行）", "Expand (\(card.parsed.codeLineCount) lines)")
                            )
                            .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                if card.parsed.rawJSON != "{}" && (card.parsed.isLongPayload || card.parsed.kind != .generic) {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            showRawJSON.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: showRawJSON ? "chevron.up" : "curlybraces")
                                .font(.system(size: 9.5))
                            Text(showRawJSON ? store.t("收起原始参数", "Hide Raw JSON") : store.t("查看原始参数", "View Raw JSON"))
                                .font(.system(size: 10.5))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - History Tab

struct HistoryTabView: View {
    @ObservedObject var store: DeskStore

    var body: some View {
        VStack(spacing: 0) {
            if store.allHistory.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary.opacity(0.75))
                    Text(store.t("暂无本次处理记录", "No Recent Activity"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(store.t("审批历史仅保存在内存中，退出 Zhun 后自动清空。", "Approval history is stored in memory only and cleared on quit."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .padding(20)
            } else {
                HStack(spacing: 10) {
                    Text(store.t("仅保存在内存，退出即清", "In-memory only · cleared on quit"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        store.exportHistory()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 10))
                            Text(store.t("导出", "Export"))
                        }
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(store.t("导出为 Markdown 审核日志", "Export audit log as Markdown"))

                    Button(store.t("清空记录", "Clear")) {
                        store.clearHistory()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 6)

                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(store.allHistory) { item in
                            HStack(alignment: .top, spacing: 9) {
                                Circle()
                                    .fill(item.outcomeColor)
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 5)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 5) {
                                        Text(item.source)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(agentTint(for: item.source))
                                        Text(item.tool)
                                            .font(.system(size: 11.5, weight: .medium))
                                        Spacer()
                                        Text(item.outcomeLabel)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(item.outcomeColor)
                                        Text("· " + item.relativeTime)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                    }

                                    Text(item.summary)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .textSelection(.enabled)

                                    if !item.reason.isEmpty {
                                        Text(store.t("备注：", "Note: ") + item.reason)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.orange)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .padding(10)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
            }
        }
    }
}

// MARK: - Agents Tab

struct AgentsTabView: View {
    @ObservedObject var store: DeskStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(store.t("勾选接入你本机使用的 AI 工具", "Connect the AI coding agents installed on this Mac"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.refreshAgents()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(store.t("重新检测配置状态", "Refresh agent status"))
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(store.agents) { agent in
                        agentRow(agent)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .onAppear {
            if store.agents.isEmpty {
                store.refreshAgents()
            }
        }
    }

    private func agentRow(_ agent: AgentEntry) -> some View {
        let isBusy = store.busyAgentID == agent.id
        let dotColor: Color = {
            switch agent.status {
            case "connected": return .green
            case "needs_update": return .orange
            case "error": return .red
            default: return Color.secondary.opacity(0.4)
            }
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(agent.name)
                            .font(.system(size: 12.5, weight: .semibold))
                        if agent.status == "needs_update" {
                            Text(store.t("需更新", "Update"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                                .foregroundStyle(.orange)
                        } else if agent.status == "connected" {
                            Text(store.t("已接入", "Connected"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.green)
                        }
                    }
                    Text(agent.status == "needs_update" || agent.status == "error" ? agent.localizedDetail : agent.localizedSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(agent.status == "error" ? .red : .secondary)
                        .lineLimit(2)
                    Text(agent.shortPath)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if isBusy {
                    ProgressView().controlSize(.small)
                } else if agent.status == "connected" {
                    Button(store.t("断开", "Disconnect")) {
                        store.disconnectAgent(agent.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.busyAgentID != nil)
                } else if agent.status == "needs_update" {
                    Button(store.t("更新", "Update")) {
                        store.connectAgent(agent.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(store.busyAgentID != nil)
                } else {
                    Button(store.t("接入", "Connect")) {
                        store.connectAgent(agent.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(store.busyAgentID != nil)
                }
            }

            if agent.id == "antigravity" {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("", selection: Binding(
                        get: { store.antigravityMode },
                        set: { store.setAntigravityMode($0) }
                    )) {
                        Text(store.t("轻量", "Light")).tag("sandbox_only")
                        Text(store.t("标准", "Standard")).tag("standard")
                        Text(store.t("严格", "Strict")).tag("strict")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.mini)
                    .disabled(store.busyAgentID != nil)

                    Text(antigravityModeHint(store.antigravityMode))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
        .padding(11)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8)
        )
    }

    private func antigravityModeHint(_ mode: String) -> String {
        switch mode {
        case "sandbox_only": return store.t("轻量：仅拦截绕过沙箱/高危命令与提问，普通沙箱命令自动放行", "Light: Only bypass-sandbox/high-risk commands & questions")
        case "strict": return store.t("严格：全量拦截命令、提问、文件修改、浏览器、MCP 及其他非只读工具", "Strict: Intercepts all non-read-only tools (commands, edits, questions, browser, MCP, etc.)")
        default: return store.t("标准：拦截命令、提问、浏览器与 MCP 工具（不打扰日常改文件）", "Standard: Commands, questions, browser & MCP (skips routine file edits)")
        }
    }
}

// MARK: - Settings Tab

struct SettingsTabView: View {
    @ObservedObject var store: DeskStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Core preferences
                VStack(spacing: 0) {
                    toggleRow(
                        store.t("收到新请求时自动展开", "Auto-open on New Request"),
                        subtitle: store.t("关闭后仅在菜单栏显示待批角标", "When off, only updates the menu bar badge"),
                        isOn: $store.autoShowOnRequest
                    )
                    Divider().padding(.leading, 12).opacity(0.45)
                    toggleRow(
                        store.t("待批时点击外部折叠为悬浮条", "Collapse to Floating Pill on Pending"),
                        subtitle: store.t("有待审批项时点窗外折叠为迷你悬浮条，不直接收进菜单栏", "Click outside folds into a slim floating pill while approvals wait"),
                        isOn: $store.collapseToPillOnPending
                    )
                    Divider().padding(.leading, 12).opacity(0.45)
                    toggleRow(
                        store.t("新请求提示音", "Sound Notification"),
                        subtitle: store.t("播放轻柔的系统提示音", "Play a subtle system sound on arrival"),
                        isOn: $store.playSound
                    )
                    Divider().padding(.leading, 12).opacity(0.45)
                    toggleRow(
                        store.t("自动放行只读命令", "Auto-allow Read-only Commands"),
                        subtitle: store.t("静默放行 git status/ls/pwd 等单条只读命令并记入日志", "Silently allow single read-only commands (logged in History)"),
                        isOn: $store.autoAllowReadonly
                    )
                    Divider().padding(.leading, 12).opacity(0.45)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(store.t("自定义高危关键词", "Custom High-Risk Keywords"))
                            .font(.system(size: 12.5, weight: .medium))
                        TextField(
                            store.t("逗号分隔，如 terraform apply, kubectl delete, prod", "Comma-separated, e.g. terraform apply, kubectl delete, prod"),
                            text: $store.customDangerKeywordsText
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    Divider().padding(.leading, 12).opacity(0.45)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.t("登录时自动启动", "Launch at Login"))
                                .font(.system(size: 12.5, weight: .medium))
                            Text(store.t("开机后常驻菜单栏监听", "Start Zhun automatically when you log in"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { store.launchAtLogin },
                            set: { store.setLaunchAtLogin($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    Divider().padding(.leading, 12).opacity(0.45)

                    // Customizable Global Hotkey Recorder
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.t("全局呼出快捷键", "Global Shortcut"))
                                .font(.system(size: 12.5, weight: .medium))
                            Text(store.isRecordingHotKey
                                 ? store.t("请按下组合键（含 ⌘/⌃/⌥），Esc 取消", "Press key combo (⌘/⌃/⌥ + key), Esc to cancel")
                                 : store.t("点击右侧按钮重新录制，避免冲突", "Click badge to record a custom shortcut"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(store.isRecordingHotKey ? Color.accentColor : Color.secondary)
                        }
                        Spacer(minLength: 4)

                        Button {
                            store.isRecordingHotKey.toggle()
                        } label: {
                            Text(store.isRecordingHotKey ? store.t("按键中…", "Press…") : store.hotKey.displayString)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    store.isRecordingHotKey ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .foregroundStyle(store.isRecordingHotKey ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .help(store.t("点击录制新的全局快捷键", "Click to record a new global shortcut"))

                        if store.hotKey.enabled {
                            Button {
                                store.isRecordingHotKey = false
                                var next = store.hotKey
                                next.enabled = false
                                store.hotKey = next
                            } label: {
                                Image(systemName: "nosign")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(store.t("停用全局快捷键", "Disable global shortcut"))
                        }

                        if store.hotKey != HotKeyConfig.defaultConfig {
                            Button {
                                store.isRecordingHotKey = false
                                store.hotKey = .defaultConfig
                                store.showToast(store.t("已恢复默认快捷键 ⌃⌥Z", "Reset shortcut to ⌃⌥Z"), kind: .info)
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(store.t("恢复默认 ⌃⌥Z", "Reset to ⌃⌥Z"))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)

                    Divider().padding(.leading, 12).opacity(0.45)

                    // Interface Language Picker
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.t("界面语言", "Language"))
                                .font(.system(size: 12.5, weight: .medium))
                            Text(store.t("即时切换中英文界面", "Switch UI language instantly"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: $store.language) {
                            Text(store.t("自动", "Auto")).tag(AppLanguage.system)
                            Text("中文").tag(AppLanguage.zh)
                            Text("EN").tag(AppLanguage.en)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.mini)
                        .frame(width: 142)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)

                    Divider().padding(.leading, 12).opacity(0.45)

                    // GitHub Releases Update Checker
                    toggleRow(
                        store.t("自动检查新版本", "Auto-check for Updates"),
                        subtitle: store.t("每日最多检查一次 GitHub Releases，关闭后完全离线", "Checks GitHub Releases at most once daily (off = 100% offline)"),
                        isOn: $store.autoCheckUpdates
                    )
                }
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                // Quick Demo Triggers
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Button {
                            store.addDemoCard(.operation)
                        } label: {
                            Label(store.t("一般操作示例", "Action Demo"), systemImage: "doc.badge.gearshape")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            store.addDemoCard(.question)
                        } label: {
                            Label(store.t("询问建议示例", "Question Demo"), systemImage: "questionmark.bubble")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 8) {
                        Button {
                            store.addDemoCard(.plan)
                        } label: {
                            Label(store.t("方案审批示例", "Plan Demo"), systemImage: "list.bullet.clipboard")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            store.addDemoCard(.highRisk)
                        } label: {
                            Label(store.t("高危命令示例", "High-Risk Demo"), systemImage: "exclamationmark.triangle")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                // Footer & Cleanup / Quit
                HStack(spacing: 8) {
                    Text(store.t("Zhun \(store.currentVersion) · 本机安全管道", "Zhun \(store.currentVersion) · Local IPC"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    if let update = store.availableUpdate {
                        switch store.updateState {
                        case .downloading(let progress):
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.mini)
                                if let progress = progress {
                                    Text(store.t("下载 \(Int(round(progress * 100)))%", "\(Int(round(progress * 100)))%"))
                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(store.t("下载中…", "Downloading…"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        case .verifying:
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.mini)
                                Text(store.t("校验中…", "Verifying…"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        case .installing:
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.mini)
                                Text(store.t("重启中…", "Restarting…"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        case .failed:
                            Button(store.t("重试更新", "Retry Update")) {
                                store.installAvailableUpdate()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            Button(store.t("手动", "Manual")) {
                                store.openUpdateDownload()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        case .idle:
                            Button(store.t("更新 \(update.tagName)", "Update \(update.tagName)")) {
                                store.installAvailableUpdate()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                    } else {
                        Button {
                            store.checkForUpdates(manual: true)
                        } label: {
                            if store.isCheckingUpdate {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text(store.t("检查更新", "Check Updates"))
                                    .font(.system(size: 10.5))
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(store.isCheckingUpdate)
                    }
                    Spacer()
                    if !store.connectedAgentNames.isEmpty || store.needsUpdateCount > 0 {
                        Button(store.t("断开全部接入", "Disconnect All")) {
                            store.disconnectAllAgents()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.busyAgentID != nil)
                        .help(store.t("移除所有已写入的 Agent 钩子配置，方便卸载", "Remove all Zhun hooks cleanly before uninstalling"))
                    }
                    Button(store.t("退出 Zhun", "Quit Zhun")) {
                        NSApp.terminate(nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)
                }
                .padding(.top, 2)
            }
            .padding(14)
        }
    }

    private func toggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

// MARK: - Toast Pill

struct ToastPill: View {
    let toast: ToastMessage

    private var iconName: String {
        switch toast.kind {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .error: return "xmark.octagon.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var iconColor: Color {
        switch toast.kind {
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        case .info: return .accentColor
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: iconName)
                .font(.system(size: 12.5))
                .foregroundStyle(iconColor)
            Text(toast.text)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }
}
