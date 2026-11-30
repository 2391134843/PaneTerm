import AppKit

private final class ConnectionFormView: NSView {
    override var isFlipped: Bool { true }
}

private final class AliasTableView: NSTableView {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0 {
            _ = sendAction(action, to: target)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Retained by one pane so an unfinished host entry survives closing the popover or moving the pane.
final class PaneConnection: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var didConnect: (() -> Void)?
    private let number: Int
    private let execute: (PaneCommand) throws -> String
    private let popover = NSPopover()
    private let form = ConnectionFormView()
    private let heading = PaneStyle.label("", size: 13)
    private let host = NSTextField()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let aliasTitle = PaneStyle.label("免密直连", size: 12)
    private let optionHint = PaneStyle.label("按住 ⌥ 选择以监控 GPU", size: 11, color: .secondaryLabelColor)
    private let emptyHint = PaneStyle.label("SSH 配置中还没有主机别名", size: 12, color: .secondaryLabelColor)
    private let scroll = NSScrollView()
    private let table = AliasTableView()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("host"))
    private lazy var ssh = PaneStyle.button("SSH", icon: "arrow.up.right", tip: "连接此主机", target: self, action: #selector(typedSSH))
    private lazy var direct = PaneStyle.button("免密直连", icon: "key", tip: "使用已有凭据直连此主机", target: self, action: #selector(typedDirect))
    private lazy var gpu = PaneStyle.button("nvitop", icon: "waveform.path.ecg", tip: "监控此主机 GPU，按住 ⌥ 使用免密连接", target: self, action: #selector(typedGPU))
    private var aliases = [String]()
    private var dirty = false
    private var monitor = false
    private weak var lastAnchor: NSView?

    init(number: Int, execute: @escaping (PaneCommand) throws -> String) {
        self.number = number
        self.execute = execute
        super.init()
        let controller = NSViewController()
        controller.view = form
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = false

        host.placeholderString = "SSH 别名或 user@host"
        host.setAccessibilityLabel("面板 #\(number) 的主机")
        host.target = self
        host.action = #selector(submit)
        host.delegate = self
        notice.font = .systemFont(ofSize: 11)
        notice.textColor = .systemRed
        notice.isSelectable = true
        notice.maximumNumberOfLines = 3
        optionHint.alignment = .right
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.rowHeight = 25
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(chooseAlias)
        table.setAccessibilityLabel("免密直连主机，按住 Option 选择以监控 GPU")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .bezelBorder
        for part in [heading, host, notice, ssh, direct, gpu, aliasTitle, optionHint, scroll, emptyHint] as [NSView] {
            form.addSubview(part)
        }
    }

    func updateDestination(_ value: String?) {
        if !dirty, host.stringValue != (value ?? "") { host.stringValue = value ?? "" }
    }

    func controlTextDidChange(_ notification: Notification) {
        dirty = true
        if !notice.stringValue.isEmpty { setError("") }
    }

    func show(anchor: NSView, destination: String?, monitor: Bool = false, error: String = "") {
        self.monitor = monitor
        lastAnchor = anchor
        updateDestination(destination)
        aliases = SSHHostMenu.aliases()
        table.reloadData()
        table.deselectAll(nil)
        if !aliases.isEmpty { table.scrollRowToVisible(0) }
        heading.stringValue = monitor ? "监控 GPU · 面板 #\(number)" : "连接面板 #\(number)"
        aliasTitle.stringValue = monitor ? "免密监控" : "免密直连"
        optionHint.isHidden = monitor
        setError(error)
        if !popover.isShown {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
        form.window?.makeFirstResponder(host)
        host.selectText(nil)
    }

    func dismiss() { popover.close() }

    func updateTheme() {
        form.appearance = PaneTheme.current.appearance
        direct.contentTintColor = PaneTheme.current.accent
    }

    private func setError(_ text: String) {
        notice.stringValue = text
        notice.toolTip = text.isEmpty ? nil : text
        notice.isHidden = text.isEmpty
        let width: CGFloat = 318
        let inset: CGFloat = 14
        let inner = width - 2 * inset
        heading.frame = NSRect(x: inset, y: 12, width: inner, height: 18)
        host.frame = NSRect(x: inset, y: 39, width: inner, height: 24)
        let errorHeight: CGFloat = text.isEmpty ? 0 : min(48, max(19, notice.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 1000)).height ?? 34))
        notice.frame = NSRect(x: inset, y: 66, width: inner, height: errorHeight)
        let buttonsY = 68 + errorHeight
        var x: CGFloat = inset
        for button in [ssh, direct, gpu] {
            button.sizeToFit()
            let bWidth = max(58, button.frame.width + 3)
            button.frame = NSRect(x: x, y: buttonsY, width: bWidth, height: 25)
            x += bWidth + 5
        }
        let titleY = buttonsY + 39
        aliasTitle.frame = NSRect(x: inset, y: titleY, width: 94, height: 18)
        optionHint.frame = NSRect(x: inset + 95, y: titleY + 1, width: inner - 95, height: 16)
        let listY = titleY + 24
        let listHeight = CGFloat(max(1, min(6, aliases.count))) * table.rowHeight + 2
        scroll.frame = NSRect(x: inset, y: listY, width: inner, height: listHeight)
        column.width = inner - 6
        scroll.isHidden = aliases.isEmpty
        emptyHint.frame = NSRect(x: inset, y: listY + 3, width: inner, height: 20)
        emptyHint.isHidden = !aliases.isEmpty
        let size = NSSize(width: width, height: listY + listHeight + 12)
        form.setFrameSize(size)
        popover.contentSize = size
        updateTheme()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { aliases.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("alias-label")
        let label = (tableView.makeView(withIdentifier: id, owner: self) as? NSTextField) ?? PaneStyle.label("", size: 12, mono: true)
        label.identifier = id
        label.stringValue = aliases[row]
        label.toolTip = aliases[row]
        return label
    }

    @objc private func submit() { attempt(host.stringValue, monitor: monitor, direct: optionDown) }
    @objc private func typedSSH() { attempt(host.stringValue, monitor: false, direct: false) }
    @objc private func typedDirect() { attempt(host.stringValue, monitor: monitor || optionDown, direct: true) }
    @objc private func typedGPU() { attempt(host.stringValue, monitor: true, direct: optionDown) }

    private var optionDown: Bool { NSApp.currentEvent?.modifierFlags.contains(.option) == true }

    @objc private func chooseAlias() {
        let mouse = NSApp.currentEvent?.type == .leftMouseUp || NSApp.currentEvent?.type == .leftMouseDown
        let row = mouse ? table.clickedRow : table.selectedRow
        guard aliases.indices.contains(row) else { return }
        attempt(aliases[row], monitor: monitor || optionDown, direct: true)
    }

    private func attempt(_ text: String, monitor: Bool, direct: Bool) {
        do {
            let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty else { throw PaneControlError("请输入主机名，或从下方选择 SSH 别名。") }
            let value = try PaneCommand.destination(input)
            let command: PaneCommand
            if direct { command = .direct(destination: value, monitor: monitor, pane: number) }
            else if monitor { command = .gpu(destination: value, pane: number) }
            else { command = .ssh(destination: value, pane: number) }
            _ = try execute(command)
            dirty = false
            host.stringValue = value
            dismiss()
            didConnect?()
        } catch {
            if !popover.isShown, let anchor = lastAnchor {
                show(anchor: anchor, destination: nil, monitor: self.monitor, error: error.localizedDescription)
            } else { setError(error.localizedDescription) }
        }
    }
}
