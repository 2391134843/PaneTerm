import AppKit

private enum SessionKind: Equatable {
    case shell
    case ssh(String)
    case gpu(String)

    var destination: String? {
        switch self {
        case .shell: return nil
        case .ssh(let host), .gpu(let host): return host
        }
    }

    var label: String {
        switch self {
        case .shell: return "本地终端"
        case .ssh(let host), .gpu(let host): return host
        }
    }

    var mode: String {
        switch self {
        case .shell: return "SHELL"
        case .ssh: return "SSH"
        case .gpu: return "NVITOP"
        }
    }
}

private final class TerminalSession {
    let kind: SessionKind
    let batchMode: Bool
    var modeLabel: String { batchMode ? "免密 " + kind.mode : kind.mode }
    let terminal = PaneTerminal()
    var exitCode: Int32?

    init(kind: SessionKind, batchMode: Bool) {
        self.kind = kind
        self.batchMode = batchMode
    }

    func start() {
        switch kind {
        case .shell: terminal.startShell()
        case .ssh(let host): terminal.startSSH(destination: host, monitor: false, batchMode: batchMode)
        case .gpu(let host): terminal.startSSH(destination: host, monitor: true, batchMode: batchMode)
        }
    }
}

final class TerminalPaneView: NSView {
    let number: Int
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onChange: (() -> Void)?
    var onCommand: ((PaneCommand) throws -> String)?
    var onDetach: (() -> Void)?
    var commandDraft = ""

    private let bar = NSView()
    private let content = NSView()
    private let numberLabel: NSTextField
    private let name = PaneStyle.label("")
    private let status = PaneStyle.label("", size: 10, color: PaneTheme.current.secondary, mono: true)
    private var sessions = [TerminalSession]()
    private var current: TerminalSession?
    private var connection: PaneConnection?
    private var headerSizeClass = -1
    private var headerFailed = false
    private var headerRow: NSStackView?
    private lazy var connectButton = PaneStyle.button("连接", icon: "network", tip: "连接面板 #\(number) 的主机", target: self, action: #selector(focusHost))
    private lazy var gpuButton = PaneStyle.button("GPU", icon: "waveform.path.ecg", tip: "监控面板 #\(number) 的主机，按住 ⌥ 使用免密连接", target: self, action: #selector(monitorGPU))
    private lazy var detachButton = PaneStyle.button(icon: "macwindow.on.rectangle", tip: "将面板 #\(number) 拆出为独立窗口", target: self, action: #selector(detachPane))
    private lazy var closeButton = PaneStyle.button(icon: "xmark", tip: "关闭面板 #\(number)", target: self, action: #selector(closePane))
    private lazy var picker = PaneStyle.button(icon: "ellipsis.circle", tip: "面板操作与会话", target: self, action: #selector(showSessions))
    private lazy var restart = PaneStyle.button(icon: "arrow.clockwise", tip: "重新启动当前会话", target: self, action: #selector(restartSession))

    var destination: String? { current?.kind.destination }
    var liveCount: Int { sessions.filter { $0.exitCode == nil }.count }
    var displayTitle: String { current?.kind.label ?? "本地终端" }
    var summary: String {
        guard let session = current else { return "本地终端" }
        let ended = session.exitCode.map { " · 已退出(\($0))" } ?? ""
        let stacked = sessions.count > 1 ? " · \(sessions.count) 个会话" : ""
        return "\(session.modeLabel) \(session.kind.label)\(ended)\(stacked)"
    }

    var selected = false {
        didSet { applyTheme() }
    }

    func applyTheme() {
        let theme = PaneTheme.current
        PaneStyle.fill(self, theme.terminalBackground)
        PaneStyle.fill(bar, selected ? theme.activeHeader : theme.inactiveHeader)
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = (selected ? theme.accentLine : theme.border).cgColor
        numberLabel.textColor = selected ? theme.accent : theme.secondary
        name.textColor = theme.terminalForeground
        updateStatus()
        [closeButton, picker, restart, detachButton, gpuButton].forEach { $0.contentTintColor = theme.secondary }
        connectButton.contentTintColor = theme.accent
        connection?.updateTheme()
    }

    init(number: Int) {
        self.number = number
        numberLabel = PaneStyle.label("#\(number)", size: 11, color: PaneTheme.current.accent, mono: true)
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        addSubview(content)
        addSubview(bar)
        for item in [bar, content] { item.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 34),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        for b in [closeButton, picker, restart, detachButton, gpuButton, connectButton] {
            b.isBordered = false
            b.controlSize = .small
            b.contentTintColor = PaneTheme.current.secondary
        }
        restart.isHidden = true
        numberLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = PaneStyle.row(in: bar, views: [numberLabel, name, status, connectButton, gpuButton, restart, detachButton, picker, closeButton], inset: 9, spacing: 5)
        headerRow = row
        row.setVisibilityPriority(.mustHold, for: numberLabel)
        row.setVisibilityPriority(.mustHold, for: picker)
        let click = NSClickGestureRecognizer(target: self, action: #selector(headerClicked))
        click.delegate = self
        bar.addGestureRecognizer(click)
        NotificationCenter.default.addObserver(self, selector: #selector(updateStatus), name: .paneHighlightingDidChange, object: nil)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        let width = bounds.width
        let sizeClass = width >= 415 ? 3 : (width >= 300 ? 2 : (width >= 175 ? 1 : 0))
        let failed = (current?.exitCode ?? 0) != 0
        if sizeClass != headerSizeClass || failed != headerFailed {
            headerSizeClass = sizeClass
            headerFailed = failed
            let compactFailure = failed && sizeClass < 3
            status.isHidden = sizeClass < 3 && !failed
            detachButton.isHidden = sizeClass < 2 || compactFailure
            closeButton.isHidden = sizeClass < 1 || compactFailure
            gpuButton.isHidden = sizeClass == 0 || compactFailure
            connectButton.isHidden = sizeClass == 0 || compactFailure
            gpuButton.imagePosition = sizeClass < 2 ? .imageOnly : .imageLeading
            connectButton.imagePosition = sizeClass < 2 ? .imageOnly : .imageLeading
            restart.isHidden = current?.exitCode == nil || sizeClass < 2
            headerRow?.spacing = sizeClass >= 2 ? 6 : 4
        }
        super.layout()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { connection?.dismiss() }
        super.viewWillMove(toWindow: newWindow)
    }

    private var connectionAnchor: NSView {
        (!connectButton.isHiddenOrHasHiddenAncestor && connectButton.window != nil) ? connectButton : picker
    }

    private func connectionForm() -> PaneConnection {
        if let connection { return connection }
        let form = PaneConnection(number: number) { [weak self] command in
            guard let execute = self?.onCommand else { throw PaneControlError("此面板已关闭。") }
            return try execute(command)
        }
        form.didConnect = { [weak self] in self?.focus() }
        connection = form
        return form
    }

    @objc func focusHost() {
        onSelect?()
        connectionForm().show(anchor: connectionAnchor, destination: destination)
    }

    @objc private func monitorGPU() {
        onSelect?()
        guard let host = destination else {
            connectionForm().show(anchor: connectionAnchor, destination: nil, monitor: true)
            return
        }
        let batch = current?.batchMode == true || NSApp.currentEvent?.modifierFlags.contains(.option) == true
        let command: PaneCommand = batch ? .direct(destination: host, monitor: true, pane: number) : .gpu(destination: host, pane: number)
        do {
            guard let execute = onCommand else { throw PaneControlError("此面板已关闭。") }
            _ = try execute(command)
        } catch {
            connectionForm().show(anchor: connectionAnchor, destination: host, monitor: true, error: error.localizedDescription)
        }
    }

    @objc private func detachPane() { onSelect?(); onDetach?() }
    func startShell() { switchTo(.shell) }

    func connect(host: String, monitor: Bool, batchMode: Bool = false) {
        switchTo(monitor ? .gpu(host) : .ssh(host), batchMode: batchMode)
    }

    private func switchTo(_ kind: SessionKind, batchMode: Bool = false) {
        if let match = sessions.first(where: { $0.kind == kind && $0.exitCode == nil }) {
            display(match)
            return
        }
        let session = TerminalSession(kind: kind, batchMode: batchMode)
        if let old = sessions.firstIndex(where: { $0.kind == kind && $0.exitCode != nil }) {
            sessions[old].terminal.endSession()
            sessions[old] = session
        } else {
            sessions.append(session)
        }
        session.terminal.onActivate = { [weak self] in self?.onSelect?() }
        session.terminal.onExit = { [weak self, weak session] code in
            DispatchQueue.main.async {
                guard let self, let session else { return }
                session.exitCode = code
                if self.current === session { self.refresh() }
                self.onChange?()
            }
        }
        display(session)
        session.start()
        focus()
    }

    private func display(_ session: TerminalSession) {
        if current !== session {
            current?.terminal.removeFromSuperview()
            current = session
            session.terminal.frame = content.bounds
            session.terminal.autoresizingMask = [.width, .height]
            content.addSubview(session.terminal)
        }
        refresh()
        onChange?()
        focus()
    }

    private func refresh() {
        guard let session = current else { return }
        name.stringValue = session.kind.label
        name.toolTip = session.kind.label
        updateStatus()
        needsLayout = true
        restart.isHidden = session.exitCode == nil || headerSizeClass < 2
        connection?.updateDestination(session.kind.destination)
        gpuButton.toolTip = session.kind.destination.map { "监控 \($0) 的 GPU，按住 ⌥ 使用免密连接" } ?? "为面板 #\(number) 选择 GPU 监控主机"
    }

    @objc private func updateStatus() {
        guard let session = current else { return }
        let text = session.exitCode.map { "已退出 \($0)" } ?? session.modeLabel
        let theme = PaneTheme.current
        let styled = NSMutableAttributedString(string: text, attributes: [
            .foregroundColor: theme.secondary, .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
        ])
        if PaneTheme.highlightingEnabled, let code = session.exitCode, code != 0 {
            let range = (text as NSString).range(of: String(code), options: .backwards)
            styled.addAttribute(.foregroundColor, value: theme.errorInk, range: range)
        }
        status.attributedStringValue = styled
        status.toolTip = session.exitCode == nil ? nil : "\(session.kind.label) · \(session.modeLabel) · \(text)"
    }

    func focus() {
        current?.terminal.focusTerminal()
    }

    func endAll() {
        connection?.dismiss()
        let old = sessions
        sessions.removeAll()
        current = nil
        for session in old {
            session.terminal.onActivate = nil
            session.terminal.onExit = nil
            session.terminal.endSession()
        }
    }

    @objc private func showSessions() {
        onSelect?()
        focus()
        let menu = NSMenu()
        func operation(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        operation("连接主机…", #selector(focusHost))
        operation("监控 GPU", #selector(monitorGPU))
        operation("拆出为独立窗口", #selector(detachPane))
        operation("关闭面板…", #selector(closePane))
        if current?.exitCode != nil { operation("重新启动当前会话", #selector(restartSession)) }
        menu.addItem(.separator())
        for session in sessions {
            let label = session.kind.label + "  ·  " + session.modeLabel + (session.exitCode == nil ? "" : "  ·  已退出")
            let item = NSMenuItem(title: label, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = session
            item.state = current === session ? .on : .off
            menu.addItem(item)
        }
        if sessions.count > 1 {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "关闭当前会话…", action: #selector(closeSession), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: picker.bounds.height), in: picker)
    }

    @objc private func pick(_ sender: NSMenuItem) {
        if let session = sender.representedObject as? TerminalSession { display(session) }
    }

    @objc private func restartSession() {
        onSelect?()
        if let session = current { switchTo(session.kind, batchMode: session.batchMode) }
    }

    @objc private func closeSession() {
        guard let session = current, sessions.count > 1 else { return }
        if session.exitCode == nil && !confirmEnd("关闭 \(session.kind.label) 的 \(session.modeLabel) 会话？", details: "在此会话内运行的前台任务可能随连接一起结束。") { return }
        session.terminal.onExit = nil
        session.terminal.endSession()
        sessions.removeAll { $0 === session }
        if let previous = sessions.last { display(previous) }
    }

    @objc private func closePane() { onClose?() }
    @objc private func headerClicked() { onSelect?(); focus() }
}

extension TerminalPaneView: NSGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        var view = bar.hitTest(bar.superview?.convert(event.locationInWindow, from: nil) ?? .zero)
        while let candidate = view, candidate !== bar {
            if candidate is NSControl && !(candidate is NSTextField) { return false }
            view = candidate.superview
        }
        return true
    }
}

func confirmEnd(_ title: String, details: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = details
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "关闭")
    alert.buttons[0].keyEquivalent = "\r"
    alert.buttons[1].keyEquivalent = ""
    return alert.runModal() == .alertSecondButtonReturn
}
