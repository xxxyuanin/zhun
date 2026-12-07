import AppKit
import Carbon.HIToolbox
import SwiftUI

final class ZhunPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class PanelController: NSObject, NSApplicationDelegate {
    let store = DeskStore()
    private var panel: ZhunPanel!
    private var statusItem: NSStatusItem!
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    private var isDetached = false
    private var openedAutomatically = false
    private var autoHideWorkItem: DispatchWorkItem?
    private var lastAutoShowTime: Date = .distantPast
    private var visibilityGeneration: Int = 0
    private var lastExpandedHeight: CGFloat = 340
    private let panelWidth: CGFloat = 420
    private let pillWidth: CGFloat = 400
    private let pillHeight: CGFloat = 52
    private let clickOutsideGraceInterval: TimeInterval = 0.6

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupPanel()
        setupCallbacks()
        setupMonitors()
        registerGlobalHotKey()
        store.start()
        showPanel(automatic: false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel(automatic: false)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m) }
        if let hk = hotKeyRef { UnregisterEventHotKey(hk) }
        if let eh = eventHandlerRef { RemoveEventHandler(eh) }
        store.stop()
    }

    // MARK: - Status Bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusIcon()
        updateStatusToolTip()
    }

    private func updateStatusToolTip() {
        guard let button = statusItem?.button else { return }
        if store.hotKey.enabled {
            button.toolTip = L10n.t(
                "Zhun（准）· AI 操作统一批复（\(store.hotKey.displayString)）",
                "Zhun · AI Approval Hub (\(store.hotKey.displayString))"
            )
        } else {
            button.toolTip = L10n.t("Zhun（准）· AI 操作统一批复", "Zhun · AI Approval Hub")
        }
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let count = store.allCards.count
        if store.serviceError != nil && !store.connected {
            let errImg = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Zhun Error")
            errImg?.isTemplate = true
            button.image = errImg
        } else if let custom = MenuBarIconLoader.templateImage() {
            button.image = custom
        } else {
            let symbolName = count > 0 ? "checkmark.shield.fill" : "checkmark.shield"
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Zhun")
            img?.isTemplate = true
            button.image = img
        }
        button.title = count > 0 ? " \(count)" : ""
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let toggleTitle = (panel.isVisible && !store.isCompactPill) ? L10n.t("收起 Zhun", "Hide Zhun") : L10n.t("打开 Zhun", "Open Zhun")
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggle), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        if let update = store.availableUpdate {
            let updateTitle = store.isUpdating
                ? L10n.t("正在更新 \(update.tagName)…", "Updating to \(update.tagName)…")
                : L10n.t("更新到 \(update.tagName) 并重启", "Update to \(update.tagName) & Restart")
            let updateItem = NSMenuItem(title: updateTitle, action: #selector(menuInstallUpdate), keyEquivalent: "")
            updateItem.target = self
            updateItem.isEnabled = !store.isUpdating
            menu.addItem(updateItem)
        }

        let demoItem = NSMenuItem(title: L10n.t("发送示例审批", "Send Demo Card"), action: #selector(menuDemo), keyEquivalent: "")
        demoItem.target = self
        menu.addItem(demoItem)

        menu.addItem(.separator())

        let autoItem = NSMenuItem(title: L10n.t("新请求时自动展开", "Auto-open on New Request"), action: #selector(menuToggleAutoShow), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = store.autoShowOnRequest ? .on : .off
        menu.addItem(autoItem)

        let soundItem = NSMenuItem(title: L10n.t("新请求提示音", "Sound Notification"), action: #selector(menuToggleSound), keyEquivalent: "")
        soundItem.target = self
        soundItem.state = store.playSound ? .on : .off
        menu.addItem(soundItem)

        let pillItem = NSMenuItem(title: L10n.t("待批时折叠为悬浮条", "Collapse to Pill on Pending"), action: #selector(menuToggleCollapseToPill), keyEquivalent: "")
        pillItem.target = self
        pillItem.state = store.collapseToPillOnPending ? .on : .off
        menu.addItem(pillItem)

        let pinItem = NSMenuItem(title: L10n.t("固定为悬浮窗", "Pin Floating Window"), action: #selector(menuTogglePin), keyEquivalent: "")
        pinItem.target = self
        pinItem.state = store.isPinned ? .on : .off
        menu.addItem(pinItem)

        menu.addItem(.separator())

        let agentsItem = NSMenuItem(title: L10n.t("Agent 接入管理…", "Manage Agents…"), action: #selector(menuOpenAgents), keyEquivalent: "")
        agentsItem.target = self
        menu.addItem(agentsItem)

        let quitItem = NSMenuItem(title: L10n.t("退出 Zhun", "Quit Zhun"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuToggle() { togglePanel() }
    @objc private func menuInstallUpdate() {
        if panel.isVisible && store.isCompactPill {
            expandFromPill(switchToQueue: false)
        } else {
            showPanel(automatic: false)
        }
        store.installAvailableUpdate()
    }
    @objc private func menuDemo() { store.addDemoCard(.operation) }
    @objc private func menuToggleAutoShow() { store.autoShowOnRequest.toggle() }
    @objc private func menuToggleSound() { store.playSound.toggle() }
    @objc private func menuToggleCollapseToPill() { store.collapseToPillOnPending.toggle() }
    @objc private func menuTogglePin() { store.isPinned.toggle() }
    @objc private func menuOpenAgents() {
        store.activeTab = .agents
        store.refreshAgents()
        if panel.isVisible && store.isCompactPill {
            expandFromPill(switchToQueue: false)
        } else {
            showPanel(automatic: false)
        }
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    // MARK: - Panel Setup & Positioning

    private func setupPanel() {
        panel = ZhunPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 340),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false

        let rootView = ZhunRootView(
            store: store,
            isDetached: { [weak self] in self?.isDetached ?? false },
            onClose: { [weak self] in self?.hidePanel() },
            onCollapseToPill: { [weak self] in self?.collapseToPill() },
            onExpandFromPill: { [weak self] in self?.expandFromPill() },
            onDetachedByDrag: { [weak self] in self?.markDetached(autoPin: true) },
            onPillDetachedByDrag: { [weak self] in self?.markDetached(autoPin: false) },
            onReanchor: { [weak self] in self?.reanchorPanel() },
            onPreferredHeight: { [weak self] height in self?.updatePanelHeight(height) }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
    }

    private func setupCallbacks() {
        store.onBadgeChanged = { [weak self] in
            self?.updateStatusIcon()
        }
        store.onNewCards = { [weak self] in
            self?.autoHideWorkItem?.cancel()
            self?.showPanel(automatic: true)
        }
        store.onPinChanged = { [weak self] pinned in
            guard let self = self else { return }
            if !pinned && self.isDetached && !self.store.isCompactPill {
                self.reanchorPanel()
            }
        }
        store.onAllCardsHandled = { [weak self] in
            guard let self = self else { return }
            if self.store.isCompactPill {
                self.autoHideWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.store.allCards.isEmpty, self.store.isCompactPill else { return }
                    self.hidePanel()
                }
                self.autoHideWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
                return
            }
            guard self.openedAutomatically && !self.store.isPinned && self.store.activeTab == .queue else { return }
            self.autoHideWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.store.allCards.isEmpty, !self.store.isPinned else { return }
                self.hidePanel()
            }
            self.autoHideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
        }
        store.onHotKeyChanged = { [weak self] in
            self?.registerGlobalHotKey()
            self?.updateStatusToolTip()
        }
        store.onLanguageChanged = { [weak self] in
            self?.updateStatusToolTip()
        }
    }

    private func anchoredFrame(width: CGFloat, height: CGFloat) -> NSRect {
        if let buttonWindow = statusItem.button?.window {
            let btnFrame = buttonWindow.frame
            let screen = buttonWindow.screen ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let desiredX = btnFrame.midX - width / 2
            let x = min(max(visible.minX + 10, desiredX), visible.maxX - width - 10)
            let topY = min(btnFrame.minY - 6, visible.maxY - 6)
            return NSRect(x: round(x), y: round(topY - height), width: width, height: height)
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(
            x: round(visible.maxX - width - 12),
            y: round(visible.maxY - 10 - height),
            width: width,
            height: height
        )
    }

    private func clampedFrame(_ rect: NSRect, on screen: NSScreen?) -> NSRect {
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(max(visible.minX + 10, rect.origin.x), visible.maxX - rect.width - 10)
        let y = min(max(visible.minY + 10, rect.origin.y), visible.maxY - rect.height - 6)
        return NSRect(x: round(x), y: round(y), width: rect.width, height: rect.height)
    }

    func showPanel(automatic: Bool) {
        autoHideWorkItem?.cancel()
        if automatic {
            lastAutoShowTime = Date()
            if panel.isVisible && store.isCompactPill {
                store.pillPulseToken += 1
                panel.orderFrontRegardless()
                return
            }
        }

        if panel.isVisible && store.isCompactPill {
            expandFromPill(switchToQueue: true)
            return
        }

        visibilityGeneration += 1
        if store.isCompactPill {
            store.isCompactPill = false
        }

        let wasVisible = panel.isVisible
        if !wasVisible {
            openedAutomatically = automatic
        } else if !automatic {
            openedAutomatically = false
        }

        let targetHeight = min(620, max(260, lastExpandedHeight))

        if wasVisible {
            if !isDetached {
                let target = anchoredFrame(width: panelWidth, height: targetHeight)
                if abs(panel.frame.origin.x - target.origin.x) > 1
                    || abs(panel.frame.origin.y - target.origin.y) > 1
                    || abs(panel.frame.width - target.width) > 1 {
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.14
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panel.animator().setFrame(target, display: true)
                    }, completionHandler: { [weak self] in
                        self?.panel.invalidateShadow()
                    })
                }
            }
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            if !automatic {
                panel.makeKey()
            }
            return
        }

        if !isDetached {
            let target = anchoredFrame(width: panelWidth, height: targetHeight)
            var start = target
            start.origin.y += 8
            panel.setFrame(start, display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            if !automatic {
                panel.makeKey()
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }, completionHandler: { [weak self] in
                self?.panel.invalidateShadow()
            })
        } else {
            if abs(panel.frame.width - panelWidth) > 1 || panel.frame.height < 260 {
                let current = panel.frame
                let raw = NSRect(
                    x: round(current.midX - panelWidth / 2),
                    y: round(current.maxY - targetHeight),
                    width: panelWidth,
                    height: targetHeight
                )
                panel.setFrame(clampedFrame(raw, on: panel.screen ?? NSScreen.main), display: false)
            }
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            if !automatic {
                panel.makeKey()
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = 1
            }, completionHandler: { [weak self] in
                self?.panel.invalidateShadow()
            })
        }
    }

    func collapseToPill() {
        guard panel.isVisible, !store.isCompactPill else { return }
        visibilityGeneration += 1
        autoHideWorkItem?.cancel()
        store.isRecordingHotKey = false
        store.isCompactPill = true

        let target: NSRect
        if isDetached {
            let current = panel.frame
            let raw = NSRect(
                x: round(current.midX - pillWidth / 2),
                y: round(current.maxY - pillHeight),
                width: pillWidth,
                height: pillHeight
            )
            target = clampedFrame(raw, on: panel.screen ?? NSScreen.main)
        } else {
            target = anchoredFrame(width: pillWidth, height: pillHeight)
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            self?.panel.invalidateShadow()
        })
    }

    func expandFromPill(switchToQueue: Bool = true) {
        guard panel.isVisible else {
            showPanel(automatic: false)
            return
        }
        guard store.isCompactPill else {
            panel.orderFrontRegardless()
            panel.makeKey()
            return
        }
        visibilityGeneration += 1
        autoHideWorkItem?.cancel()
        openedAutomatically = false
        if switchToQueue && !store.allCards.isEmpty {
            store.activeTab = .queue
        }
        store.isCompactPill = false

        let targetHeight = min(620, max(260, lastExpandedHeight))
        let target: NSRect
        if isDetached {
            let current = panel.frame
            let raw = NSRect(
                x: round(current.midX - panelWidth / 2),
                y: round(current.maxY - targetHeight),
                width: panelWidth,
                height: targetHeight
            )
            target = clampedFrame(raw, on: panel.screen ?? NSScreen.main)
        } else {
            target = anchoredFrame(width: panelWidth, height: targetHeight)
        }

        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            self?.panel.invalidateShadow()
        })
    }

    func hidePanel() {
        guard panel.isVisible else { return }
        visibilityGeneration += 1
        let gen = visibilityGeneration
        store.isRecordingHotKey = false
        autoHideWorkItem?.cancel()
        openedAutomatically = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self = self, self.visibilityGeneration == gen else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
            if self.store.isCompactPill {
                self.store.isCompactPill = false
            }
            if !self.store.isPinned {
                self.isDetached = false
            }
        })
    }

    func togglePanel() {
        if panel.isVisible {
            if store.isCompactPill {
                expandFromPill(switchToQueue: true)
            } else {
                hidePanel()
            }
        } else {
            showPanel(automatic: false)
        }
    }

    private func markDetached(autoPin: Bool = true) {
        if !isDetached {
            isDetached = true
        }
        if autoPin && !store.isPinned {
            store.isPinned = true
        }
    }

    private func reanchorPanel() {
        isDetached = false
        let width = store.isCompactPill ? pillWidth : panelWidth
        let height = store.isCompactPill ? pillHeight : min(620, max(260, lastExpandedHeight))
        let target = anchoredFrame(width: width, height: height)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            self?.panel.invalidateShadow()
        })
    }

    private func updatePanelHeight(_ preferredHeight: CGFloat) {
        let clamped = round(min(620, max(260, preferredHeight)))
        lastExpandedHeight = clamped
        guard !store.isCompactPill else { return }
        let current = panel.frame
        if abs(current.height - clamped) < 4 { return }
        var next = current
        next.origin.y += (current.height - clamped)
        next.size.height = clamped
        if let screen = panel.screen ?? NSScreen.main {
            let minY = screen.visibleFrame.minY + 10
            if next.origin.y < minY {
                next.origin.y = minY
            }
        }
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(next, display: true)
            }, completionHandler: { [weak self] in
                self?.panel.invalidateShadow()
            })
        } else {
            panel.setFrame(next, display: false)
        }
    }

    // MARK: - Click-Outside & Keyboard Shortcuts

    private func setupMonitors() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self, self.panel.isVisible, !self.store.isPinned else { return }
            if Date().timeIntervalSince(self.lastAutoShowTime) < self.clickOutsideGraceInterval {
                return
            }
            let loc = NSEvent.mouseLocation
            if self.panel.frame.contains(loc) { return }
            if let btnWindow = self.statusItem.button?.window, btnWindow.frame.contains(loc) { return }

            if !self.store.allCards.isEmpty && self.store.collapseToPillOnPending {
                if !self.store.isCompactPill {
                    self.collapseToPill()
                }
            } else {
                self.hidePanel()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.panel.isVisible else { return event }

            // Interactive global hotkey recorder mode
            if self.store.isRecordingHotKey {
                if event.keyCode == 53 {
                    self.store.isRecordingHotKey = false
                    return nil
                }
                if let captured = HotKeyConfig.from(event: event) {
                    self.store.hotKey = captured
                    self.store.isRecordingHotKey = false
                    self.store.showToast(
                        self.store.t("全局快捷键已设为 \(captured.displayString)", "Global shortcut set to \(captured.displayString)"),
                        kind: .success
                    )
                } else {
                    self.store.showToast(
                        self.store.t("请包含 ⌘ / ⌃ / ⌥ 修饰键与字母或数字", "Include ⌘ / ⌃ / ⌥ with a letter or number"),
                        kind: .warning
                    )
                }
                return nil
            }

            let isTyping = self.panel.firstResponder is NSTextView
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Escape: cancel deny-reason input first, otherwise close panel
            if event.keyCode == 53 {
                if self.store.denyingCardID != nil {
                    self.store.denyingCardID = nil
                    self.store.denyReasonText = ""
                    return nil
                }
                self.hidePanel()
                return nil
            }

            if isTyping { return event }

            // Tab switching: Cmd+1..4
            if mods == .command, let chars = event.charactersIgnoringModifiers {
                switch chars {
                case "1": self.store.activeTab = .queue; return nil
                case "2": self.store.activeTab = .history; return nil
                case "3": self.store.activeTab = .agents; self.store.refreshAgents(); return nil
                case "4": self.store.activeTab = .settings; return nil
                default: break
                }
            }

            guard self.store.activeTab == .queue, let card = self.store.activeCard() else {
                return event
            }

            // Shift+Cmd+Return -> Always allow / accept suggestion
            if mods == [.command, .shift] && (event.keyCode == 36 || event.keyCode == 76) {
                if card.supportsAlwaysAllow {
                    self.store.decide(card, action: "allow_always")
                    return nil
                }
            }
            // Cmd+Return -> Allow once
            if mods == .command && (event.keyCode == 36 || event.keyCode == 76) {
                self.store.decide(card, action: "allow")
                return nil
            }
            // Cmd+Delete -> Deny
            if mods == .command && event.keyCode == 51 {
                self.store.decide(card, action: "deny")
                return nil
            }
            // Option+Return -> Pass to native client
            if mods == .option && (event.keyCode == 36 || event.keyCode == 76) {
                self.store.decide(card, action: "pass")
                return nil
            }
            // Up / Down arrows -> Select card
            if event.keyCode == 126 {
                self.store.moveSelection(delta: -1)
                return nil
            }
            if event.keyCode == 125 {
                self.store.moveSelection(delta: 1)
                return nil
            }
            return event
        }
    }

    // MARK: - Carbon Global Hotkey (Customizable)

    private func registerGlobalHotKey() {
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }

        guard store.hotKey.enabled && !store.isRecordingHotKey else { return }

        if eventHandlerRef == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, _, userData in
                    guard let userData = userData else { return noErr }
                    let controller = Unmanaged<PanelController>.fromOpaque(userData).takeUnretainedValue()
                    DispatchQueue.main.async {
                        controller.togglePanel()
                    }
                    return noErr
                },
                1,
                &eventType,
                selfPtr,
                &eventHandlerRef
            )
            guard status == noErr else { return }
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x5A48554E), id: 1) // 'ZHUN'
        RegisterEventHotKey(
            store.hotKey.keyCode,
            store.hotKey.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }
}
