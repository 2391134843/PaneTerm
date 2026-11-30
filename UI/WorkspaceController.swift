import AppKit

final class WorkspaceController: NSObject {
    private var windows = [WorkspaceWindow]()
    private weak var front: WorkspaceWindow?
    private var nextWindow = 1
    private var nextPane = 1

    private func makeWindow(after previous: NSWindow?) -> WorkspaceWindow {
        let board = WorkspaceWindow(number: nextWindow, owner: self)
        nextWindow += 1
        windows.append(board)
        front = board
        board.show(after: previous)
        return board
    }

    func openWindow(after origin: WorkspaceWindow? = nil) {
        let board = makeWindow(after: (origin ?? front)?.window)
        board.add(makePane(), beside: nil)
    }

    @discardableResult
    func detach(_ pane: TerminalPaneView, from board: WorkspaceWindow) -> WorkspaceWindow? {
        guard windows.contains(where: { $0 === board }), board.panes[pane.number] === pane else { return nil }
        if board.panes.count == 1 {
            reveal(board, pane: pane)
            return board
        }
        guard board.releaseForMove(pane) else { return nil }
        let destination = makeWindow(after: board.window)
        destination.add(pane, beside: nil, startShell: false)
        reveal(destination, pane: pane)
        return destination
    }

    private func makePane() -> TerminalPaneView {
        defer { nextPane += 1 }
        return TerminalPaneView(number: nextPane)
    }

    func activated(_ board: WorkspaceWindow) { front = board }
    func closed(_ board: WorkspaceWindow) {
        windows.removeAll { $0 === board }
        if front === board { front = windows.first(where: { $0.window.isKeyWindow }) ?? windows.last }
    }

    func confirmQuit() -> Bool {
        let live = windows.reduce(0) { $0 + $1.liveCount }
        return live == 0 || confirmEnd("退出栖窗？", details: "将结束 \(windows.count) 个窗口内的 \(live) 个终端会话。")
    }

    func shutdown() {
        for board in windows { board.stopAll() }
    }

    private func locate(_ id: Int?, from origin: WorkspaceWindow?) throws -> (WorkspaceWindow, TerminalPaneView) {
        if let id {
            for board in windows {
                if let pane = board.panes[id] { return (board, pane) }
            }
            throw PaneControlError("找不到面板 #\(id)。输入 list 查看当前面板。")
        }
        guard let board = origin ?? front ?? windows.last, windows.contains(where: { $0 === board }),
              let pane = board.selected else {
            throw PaneControlError("当前没有窗口。请先新建窗口。")
        }
        return (board, pane)
    }

    private func reveal(_ board: WorkspaceWindow, pane: TerminalPaneView) {
        front = board
        if board.window.isMiniaturized { board.window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        board.window.makeKeyAndOrderFront(nil)
        board.select(pane, focus: true)
    }

    @discardableResult
    func execute(_ command: PaneCommand, from origin: WorkspaceWindow? = nil) throws -> String {
        switch command {
        case .list:
            if windows.isEmpty { return "当前没有终端窗口。" }
            return windows.flatMap { board in
                board.panes.values.sorted { $0.number < $1.number }.map { pane in
                    let active = (origin ?? front) === board && board.selectedID == pane.number ? "  *" : ""
                    return "窗口 \(board.number)  #\(pane.number)  \(pane.summary)\(active)"
                }
            }.joined(separator: "\n")
        case .newWindow:
            NSApp.activate(ignoringOtherApps: true)
            openWindow(after: origin)
            return "已创建窗口 \(nextWindow - 1)，面板 #\(nextPane - 1)。"
        case .detach(let id):
            let (board, pane) = try locate(id, from: origin)
            guard let moved = detach(pane, from: board) else {
                throw PaneControlError("无法将面板 #\(pane.number) 移到独立窗口。")
            }
            if moved === board { return "面板 #\(pane.number) 已单独位于窗口 \(board.number)。" }
            return "已将面板 #\(pane.number) 移到独立窗口 \(moved.number)。"
        case let .split(direction, id):
            let (board, pane) = try locate(id, from: origin)
            let new = makePane()
            reveal(board, pane: pane)
            board.add(new, beside: pane, direction: direction)
            return "已在窗口 \(board.number) 创建面板 #\(new.number)。"
        case let .focus(id):
            let (board, pane) = try locate(id, from: origin)
            reveal(board, pane: pane)
            return "已选中窗口 \(board.number) 的面板 #\(pane.number)。"
        case let .ssh(destination, id):
            let (board, pane) = try locate(id, from: origin)
            let host = try PaneCommand.destination(destination)
            reveal(board, pane: pane)
            pane.connect(host: host, monitor: false)
            return "已在面板 #\(pane.number) 打开 SSH 会话 \(host)。"
        case let .direct(destination, monitor, id):
            let (board, pane) = try locate(id, from: origin)
            let host = try PaneCommand.destination(destination)
            reveal(board, pane: pane)
            pane.connect(host: host, monitor: monitor, batchMode: true)
            let mode = monitor ? "nvitop" : "SSH"
            return "已在面板 #\(pane.number) 选择 \(host) 的 \(mode) 会话。"
        case let .gpu(destination, id):
            let (board, pane) = try locate(id, from: origin)
            guard let value = destination ?? pane.destination else {
                throw PaneControlError("面板 #\(pane.number) 当前是本地终端。请指定主机，例如「在 \(pane.number) 号面板监控 gpu-lab」。")
            }
            let host = try PaneCommand.destination(value)
            reveal(board, pane: pane)
            pane.connect(host: host, monitor: true)
            return "已在面板 #\(pane.number) 打开 \(host) 的 nvitop 会话。"
        }
    }

    func installMenus() {
        NSApp.appearance = PaneTheme.current.appearance
        let main = NSMenu()
        let app = submenu("栖窗", main)
        item("关于栖窗", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), in: app, target: NSApp)
        app.addItem(.separator())
        item("隐藏栖窗", #selector(NSApplication.hide(_:)), "h", in: app, target: NSApp)
        item("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], in: app, target: NSApp)
        item("显示全部", #selector(NSApplication.unhideAllApplications(_:)), in: app, target: NSApp)
        app.addItem(.separator())
        item("退出栖窗", #selector(NSApplication.terminate(_:)), "q", in: app, target: NSApp)

        let file = submenu("文件", main)
        item("新建窗口", #selector(newWindowAction), "n", in: file, target: self)
        item("关闭面板", #selector(closeActivePane), "w", in: file, target: self)
        item("关闭窗口", #selector(closeActiveWindow), "w", [.command, .shift], in: file, target: self)

        let edit = submenu("编辑", main)
        item("撤销", Selector(("undo:")), "z", in: edit)
        item("重做", Selector(("redo:")), "z", [.command, .shift], in: edit)
        edit.addItem(.separator())
        item("剪切", #selector(NSText.cut(_:)), "x", in: edit)
        item("复制", #selector(NSText.copy(_:)), "c", in: edit)
        item("粘贴", #selector(NSText.paste(_:)), "v", in: edit)
        item("全选", #selector(NSText.selectAll(_:)), "a", in: edit)

        let panes = submenu("面板", main)
        item("向右分屏", #selector(splitRight), "d", in: panes, target: self)
        item("向下分屏", #selector(splitDown), "d", [.command, .shift], in: panes, target: self)
        item("向左分屏", #selector(splitLeft), in: panes, target: self)
        item("向上分屏", #selector(splitUp), in: panes, target: self)
        item("移到独立窗口", #selector(detachActivePane), in: panes, target: self)
        panes.addItem(.separator())
        item("上一个面板", #selector(previousPane), "[", in: panes, target: self)
        item("下一个面板", #selector(nextPaneAction), "]", in: panes, target: self)
        panes.addItem(.separator())
        item("输入指令", #selector(commandAction), "k", in: panes, target: self)
        item("选择 SSH 主机", #selector(hostAction), "l", in: panes, target: self)

        let appearance = submenu("外观", main)
        for theme in PaneTheme.allCases {
            let option = NSMenuItem(title: theme.title, action: #selector(chooseTheme(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = theme.rawValue
            option.state = theme == PaneTheme.current ? .on : .off
            appearance.addItem(option)
        }
        appearance.addItem(.separator())
        let highlight = NSMenuItem(title: "高亮警告与错误", action: #selector(toggleHighlighting(_:)), keyEquivalent: "")
        highlight.target = self
        highlight.state = PaneTheme.highlightingEnabled ? .on : .off
        appearance.addItem(highlight)

        let window = submenu("窗口", main)
        item("最小化", #selector(NSWindow.performMiniaturize(_:)), "m", in: window)
        item("缩放", #selector(NSWindow.performZoom(_:)), in: window)
        item("切换全屏", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], in: window)
        window.addItem(.separator())
        item("全部置于最前", #selector(NSApplication.arrangeInFront(_:)), in: window, target: NSApp)
        NSApp.windowsMenu = window
        let help = submenu("帮助", main)
        item("面板指令示例", #selector(commandHelp), in: help, target: self)
        NSApp.mainMenu = main
    }

    private func submenu(_ name: String, _ main: NSMenu) -> NSMenu {
        let entry = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: name)
        entry.submenu = menu
        main.addItem(entry)
        return menu
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, in menu: NSMenu, target: AnyObject? = nil) {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.keyEquivalentModifierMask = modifiers
        entry.target = target
        menu.addItem(entry)
    }

    private func perform(_ request: PaneCommand) {
        do { _ = try execute(request) }
        catch { front?.showMessage(error.localizedDescription) }
    }
    private func cycle(_ offset: Int) {
        guard let board = front, let active = board.selectedID else { return }
        let numbers = board.panes.keys.sorted()
        guard let index = numbers.firstIndex(of: active) else { return }
        perform(.focus(numbers[(index + offset + numbers.count) % numbers.count]))
    }

    @objc private func chooseTheme(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let theme = PaneTheme(rawValue: value) else { return }
        theme.select()
        for option in item.menu?.items ?? [] where option.action == item.action {
            option.state = option === item ? .on : .off
        }
    }

    @objc private func toggleHighlighting(_ item: NSMenuItem) {
        PaneTheme.setHighlighting(!PaneTheme.highlightingEnabled)
        item.state = PaneTheme.highlightingEnabled ? .on : .off
    }

    @objc private func newWindowAction() { perform(.newWindow) }
    @objc private func splitRight() { perform(.split(.right, nil)) }
    @objc private func splitLeft() { perform(.split(.left, nil)) }
    @objc private func splitDown() { perform(.split(.down, nil)) }
    @objc private func splitUp() { perform(.split(.up, nil)) }
    @objc private func detachActivePane() {
        if let board = front, let pane = board.selected { detach(pane, from: board) }
    }
    @objc private func previousPane() { cycle(-1) }
    @objc private func nextPaneAction() { cycle(1) }
    @objc private func commandAction() { front?.focusCommand() }
    @objc private func hostAction() { front?.focusHost() }
    @objc private func closeActiveWindow() { front?.window.performClose(nil) }
    @objc private func closeActivePane() {
        if let board = front, let pane = board.selected { board.closePane(pane) }
    }
    @objc private func commandHelp() {
        front?.showMessage("向右分屏\n在 2 号面板免密监控 gpu-lab\n把 2 号面板移到独立窗口\nssh gpu-lab\nfocus 2\nlist\n\n按 ⌘K 输入指令。省略编号时，指令作用于本窗口选中的面板。\n也可在「面板」菜单选择「移到独立窗口」。面板编号和会话都会保留。")
    }
}
