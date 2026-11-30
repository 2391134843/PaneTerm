import AppKit

final class WorkspaceWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    let number: Int
    weak var owner: WorkspaceController?
    private let surface = NSView()
    private let backdrop = NSView()
    private let footer = NSView()
    private let footerRule = NSView()
    private let command = NSTextField()
    private let targetLabel = PaneStyle.label("", size: 11, color: PaneTheme.current.accent, mono: true)
    private var message: NSPopover?
    private(set) var panes = [Int: TerminalPaneView]()
    private(set) var selectedID: Int?
    var selected: TerminalPaneView? { selectedID.flatMap { panes[$0] } }
    var liveCount: Int { panes.values.reduce(0) { $0 + $1.liveCount } }

    init(number: Int, owner: WorkspaceController) {
        self.number = number
        self.owner = owner
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1032, height: 650),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.delegate = self
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 605, height: 300)
        window.isReleasedWhenClosed = false
        window.title = "栖窗 · 窗口 \(number)"
        window.titlebarSeparatorStyle = .line
        build()
        applyTheme()
        NotificationCenter.default.addObserver(self, selector: #selector(applyTheme), name: .paneThemeDidChange, object: nil)
    }

    private func build() {
        let base = NSView()
        window.contentView = base
        for item in [backdrop, footer] {
            item.translatesAutoresizingMaskIntoConstraints = false
            base.addSubview(item)
            item.leadingAnchor.constraint(equalTo: base.leadingAnchor).isActive = true
            item.trailingAnchor.constraint(equalTo: base.trailingAnchor).isActive = true
        }
        surface.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(surface)
        footerRule.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(footerRule)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: base.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: footer.topAnchor),
            surface.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 8),
            surface.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -8),
            surface.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 8),
            surface.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -8),
            footer.bottomAnchor.constraint(equalTo: base.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 39),
            footerRule.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            footerRule.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            footerRule.heightAnchor.constraint(equalToConstant: 1),
            footerRule.topAnchor.constraint(equalTo: footer.topAnchor)
        ])

        command.placeholderString = "向右分屏  /  在 2 号面板监控 gpu-lab"
        command.toolTip = "输入面板指令，按回车执行 (⌘K)"
        command.setAccessibilityLabel("面板指令")
        command.delegate = self
        command.target = self
        command.action = #selector(submitCommand)
        command.isBordered = false
        command.drawsBackground = false
        command.focusRingType = .none
        command.font = .systemFont(ofSize: 12)
        command.setContentHuggingPriority(.defaultLow, for: .horizontal)
        command.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        targetLabel.toolTip = "省略面板号时，指令会作用于此面板"
        let run = PaneStyle.button(icon: "return", tip: "执行面板指令", target: self, action: #selector(submitCommand))
        run.isBordered = false
        let key = PaneStyle.button("⌘K", icon: "text.cursor", tip: "聚焦指令栏", target: self, action: #selector(focusCommand))
        key.isBordered = false
        key.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        key.contentTintColor = .secondaryLabelColor
        let right = PaneStyle.button(icon: "rectangle.split.2x1", tip: "在选中面板右侧分屏 (⌘D)", target: self, action: #selector(splitRight))
        let down = PaneStyle.button(icon: "rectangle.split.1x2", tip: "在选中面板下方分屏 (⇧⌘D)", target: self, action: #selector(splitDown))
        _ = PaneStyle.row(in: footer, views: [targetLabel, command, key, run, right, down])
    }

    @objc private func applyTheme() {
        let theme = PaneTheme.current
        window.appearance = theme.appearance
        window.backgroundColor = theme.chrome
        PaneStyle.fill(backdrop, theme.workspace)
        PaneStyle.fill(surface, theme.workspace)
        PaneStyle.fill(footer, theme.chrome)
        PaneStyle.fill(footerRule, theme.border)
        targetLabel.textColor = theme.accent
        command.textColor = theme.terminalForeground
        for pane in panes.values { pane.applyTheme() }
        window.contentView?.setNeedsDisplay(window.contentView?.bounds ?? .zero)
    }

    func show(after previous: NSWindow?) {
        if let frame = previous?.frame {
            window.setFrameOrigin(NSPoint(x: frame.minX + 24, y: frame.minY - 24))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func add(_ pane: TerminalPaneView, beside target: TerminalPaneView?, direction: PaneDirection = .right, startShell: Bool = true) {
        window.contentView?.layoutSubtreeIfNeeded()
        panes[pane.number] = pane
        pane.onSelect = { [weak self, weak pane] in
            if let pane { self?.select(pane, focus: false) }
        }
        pane.onClose = { [weak self, weak pane] in
            if let pane { self?.closePane(pane) }
        }
        pane.onChange = { [weak self] in self?.refresh() }
        pane.onCommand = { [weak self] request in
            guard let self, let owner else { throw PaneControlError("这个窗口已关闭。") }
            return try owner.execute(request, from: self)
        }
        pane.onDetach = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.owner?.detach(pane, from: self)
        }
        if let target, let parent = target.superview {
            let vertical = direction == .left || direction == .right
            let branch = PaneSplitView(vertical: vertical)
            let original = target.frame
            parent.replaceSubview(target, with: branch)
            branch.frame = original
            let newFirst = direction == .left || direction == .up
            // A horizontal NSSplitView is flipped, so its first subview is the upper pane.
            let before = newFirst ? pane : target
            let after = newFirst ? target : pane
            before.frame = branch.bounds
            after.frame = branch.bounds
            branch.addArrangedSubview(before)
            branch.addArrangedSubview(after)
            branch.adjustSubviews()
            let size = vertical ? original.width : original.height
            branch.setPosition((size - branch.dividerThickness) / 2, ofDividerAt: 0)
        } else {
            pane.frame = surface.bounds
            surface.addSubview(pane)
        }
        select(pane, focus: false)
        pane.layoutSubtreeIfNeeded()
        if startShell { pane.startShell() } else { pane.focus() }
    }

    func select(_ pane: TerminalPaneView, focus: Bool) {
        if selectedID != pane.number {
            selected?.selected = false
            selectedID = pane.number
            pane.selected = true
            command.stringValue = pane.commandDraft
            refresh()
        }
        if focus { pane.focus() }
    }

    private func refresh() {
        guard let pane = selected else { return }
        targetLabel.stringValue = "#\(pane.number)  ›"
        window.title = "栖窗 · 窗口 \(number) · \(pane.displayTitle)"
    }

    func closePane(_ pane: TerminalPaneView) {
        if panes.count == 1 { window.performClose(nil); return }
        if pane.liveCount > 0 && !confirmEnd("关闭面板 #\(pane.number)？", details: "将结束面板内的 \(pane.liveCount) 个终端会话。") { return }
        if releaseForMove(pane) { pane.endAll() }
    }

    // Remove only the split-tree node. The caller owns the terminal's lifetime.
    @discardableResult
    func releaseForMove(_ pane: TerminalPaneView) -> Bool {
        guard panes.count > 1, panes[pane.number] === pane,
              let split = pane.superview as? PaneSplitView, let parent = split.superview,
              let sibling = split.arrangedSubviews.first(where: { $0 !== pane }),
              let neighbor = firstPane(in: sibling) else { return false }
        let original = split.frame
        sibling.removeFromSuperview()
        parent.replaceSubview(split, with: sibling)
        sibling.autoresizingMask = [.width, .height]
        sibling.frame = original
        pane.removeFromSuperview()
        panes.removeValue(forKey: pane.number)
        pane.selected = false
        pane.onSelect = nil
        pane.onClose = nil
        pane.onChange = nil
        pane.onCommand = nil
        pane.onDetach = nil
        if selectedID == pane.number {
            select(neighbor, focus: true)
        } else {
            selected?.focus()
        }
        return true
    }

    private func firstPane(in node: NSView) -> TerminalPaneView? {
        if let pane = node as? TerminalPaneView { return pane }
        if let split = node as? PaneSplitView {
            return split.arrangedSubviews.compactMap { firstPane(in: $0) }.first
        }
        return nil
    }

    func stopAll() {
        for pane in panes.values { pane.endAll() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        liveCount == 0 || confirmEnd("关闭窗口 \(number)？", details: "将结束此窗口 \(panes.count) 个面板中的 \(liveCount) 个终端会话。")
    }
    func windowWillClose(_ notification: Notification) {
        stopAll()
        owner?.closed(self)
    }
    func windowDidBecomeKey(_ notification: Notification) { owner?.activated(self) }

    @objc func focusCommand() {
        window.makeFirstResponder(command)
        command.selectText(nil)
    }

    @objc func focusHost() { selected?.focusHost() }

    func controlTextDidChange(_ notification: Notification) {
        selected?.commandDraft = command.stringValue
    }

    @objc private func submitCommand() {
        guard let source = selected else { return }
        let text = command.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { focusCommand(); return }
        do {
            let parsed = try PaneCommand.parse(text)
            // A detach can rebind this pane to its new window during execute.
            source.commandDraft = ""
            guard let reply = try owner?.execute(parsed, from: self) else { return }
            if selected === source { command.stringValue = "" }
            if case .list = parsed { showMessage(reply, anchor: command) }
            else if window.isKeyWindow && window.firstResponder === command.currentEditor() { selected?.focus() }
        } catch {
            source.commandDraft = command.stringValue
            showMessage(error.localizedDescription, anchor: command)
        }
    }

    @objc private func splitRight() { _ = try? owner?.execute(.split(.right, selectedID)) }
    @objc private func splitDown() { _ = try? owner?.execute(.split(.down, selectedID)) }

    func showMessage(_ text: String, anchor: NSView? = nil) {
        message?.close()
        let view = NSViewController()
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 12)
        field.isSelectable = true
        field.preferredMaxLayoutWidth = 370
        let size = field.fittingSize
        let width = min(max(size.width, 175), 370)
        let height = max(25, min(size.height + 4, 275))
        let scroll = NSScrollView(frame: NSRect(x: 14, y: 9, width: width, height: height))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = size.height > height
        field.frame = NSRect(x: 0, y: 0, width: width, height: max(size.height, height))
        scroll.documentView = field
        view.view = NSView(frame: NSRect(x: 0, y: 0, width: width + 28, height: height + 18))
        view.view.addSubview(scroll)
        let popover = NSPopover()
        popover.contentViewController = view
        popover.behavior = .transient
        message = popover
        let target = anchor ?? command
        popover.show(relativeTo: target.bounds, of: target, preferredEdge: .maxY)
    }
}
