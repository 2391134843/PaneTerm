import AppKit
import Darwin
import SwiftTerm

/// A controlling terminal, including asynchronous, bounded PTY reads and child reaping.
/// Process and I/O callbacks are serialized on the main queue with the view.
final class PaneProcess {
    private var descriptor: Int32 = -1
    private var pid: pid_t = 0
    private var channel: DispatchIO?
    private var monitor: DispatchSourceProcess?
    private var exited: Int32?
    private var reachedEOF = false
    private var outputGeneration: UInt64 = 0
    private var onOutput: ((ArraySlice<UInt8>) -> Void)?
    private var onExit: ((Int32) -> Void)?

    init(executable: String, arguments: [String], environment: [String], directory: String,
         columns: Int, rows: Int, output: @escaping (ArraySlice<UInt8>) -> Void,
         exit: @escaping (Int32) -> Void) throws {
        var size = Self.windowSize(columns, rows)
        guard let child = PseudoTerminalHelpers.fork(andExec: executable, args: [executable] + arguments,
            env: environment, currentDirectory: directory, desiredWindowSize: &size) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        pid = child.pid
        descriptor = child.masterFd
        let fd = child.masterFd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .main) { _ in
            Darwin.close(fd)
        }
        channel?.setLimit(lowWater: 1)
        onOutput = output
        onExit = exit
        // Keep the reaper alive when a pane closes before its child.
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        monitor = source
        source.setEventHandler { [self] in reap() }
        source.activate()
        readNext()
        // Handles children that exit before the process source is registered.
        DispatchQueue.main.async { [weak self] in self?.reap() }
    }

    private static func windowSize(_ columns: Int, _ rows: Int) -> winsize {
        winsize(ws_row: UInt16(clamping: max(rows, 1)), ws_col: UInt16(clamping: max(columns, 1)),
                ws_xpixel: 0, ws_ypixel: 0)
    }

    func resize(columns: Int, rows: Int) {
        guard descriptor >= 0 else { return }
        var size = Self.windowSize(columns, rows)
        _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: descriptor, windowSize: &size)
    }

    func send(_ bytes: ArraySlice<UInt8>) {
        guard !bytes.isEmpty, let channel else { return }
        let data = bytes.withUnsafeBytes { DispatchData(bytes: $0) }
        channel.write(offset: 0, data: data, queue: .main) { _, _, _ in }
    }

    private func readNext() {
        channel?.read(offset: 0, length: 32 * 1024, queue: .main) { [weak self] done, data, error in
            guard let self, channel != nil else { return }
            if let data, !data.isEmpty {
                outputGeneration &+= 1
                onOutput?(Array(data)[...])
            }
            guard done else { return }
            if error != 0 || data == nil || data?.isEmpty == true {
                reachedEOF = true
                finishIfReady()
            } else {
                readNext()
            }
        }
    }

    private func reap() {
        guard pid > 0 else { return }
        var status: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(pid, &status, WNOHANG) } while result == -1 && errno == EINTR
        guard result == pid || (result < 0 && errno == ECHILD) else { return }
        pid = 0
        monitor?.cancel()
        monitor = nil
        let signal = status & 0x7f
        exited = result < 0 ? 1 : (signal == 0 ? (status >> 8) & 0xff : 128 + signal)
        finishIfReady()
        if !reachedEOF { finishAfterQuietPeriod() }
    }

    // A background descendant can inherit the slave PTY even after the login shell
    // exits. Preserve queued output, then report the exit once the terminal is quiet.
    private func finishAfterQuietPeriod() {
        let generation = outputGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !reachedEOF else { return }
            if generation != outputGeneration {
                finishAfterQuietPeriod()
            } else {
                reachedEOF = true
                finishIfReady()
            }
        }
    }

    private func finishIfReady() {
        guard let status = exited, reachedEOF else { return }
        closeChannel()
        let completion = onExit
        onExit = nil
        onOutput = nil
        completion?(status)
    }

    private func closeChannel() {
        descriptor = -1
        channel?.close(flags: .stop)
        channel = nil
    }

    func stop() {
        onOutput = nil
        onExit = nil
        if pid > 0 {
            // A foreground job in an interactive shell may have its own process group.
            let foreground = descriptor >= 0 ? tcgetpgrp(descriptor) : -1
            if foreground > 0 && foreground != getpgrp() { kill(-foreground, SIGHUP) }
            kill(pid, SIGHUP)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, pid > 0 else { return }
                kill(pid, SIGKILL)
            }
        }
        reachedEOF = true
        closeChannel()
    }
}

/// A renderer decoration for a leading log level. Match only a short ASCII
/// prefix of a candidate row. Shell prompts, soft wraps and styled tokens keep
/// their own appearance; the backing terminal cell data is never edited.
private enum LogPrefixInk {
    private static let pattern: NSRegularExpression = {
        let time = #"(?:[0-9]{4}[-/][0-9]{2}[-/][0-9]{2}[T ])?[0-9]{2}:[0-9]{2}:[0-9]{2}(?:[.,][0-9]{1,9})?(?:Z|[+-][0-9]{2}:?[0-9]{2})?"#
        let levels = "ERROR|FATAL|WARNING|WARN"
        let prefix = #"^(?:(?:\["# + time + #"\]|"# + time + #") {1,4})?(?:\[("# + levels + #")\]|("# + levels + #"))(?=[ :\t\x00]|$)"#
        return try! NSRegularExpression(pattern: prefix)
    }()

    static func match(_ line: BufferLine, columns: Int, error: Attribute.Color,
                      warning: Attribute.Color) -> (columns: Range<Int>, color: Attribute.Color)? {
        let width = min(columns, line.count)
        var start = 0
        while start < min(4, width), line[start].getCharacter() == " " { start += 1 }
        guard start < width, let first = line[start].getCharacter().asciiValue else { return nil }
        let digit = (48...57).contains(first)
        guard digit || first == 91 || first == 69 || first == 70 || first == 87 else { return nil }
        // Only a timestamp needs more than the longest bracketed level and its delimiter.
        let timestamp = digit || (first == 91 && start + 1 < width &&
            (48...57).contains(line[start + 1].getCharacter().asciiValue ?? 0))
        let snippet = line.translateToString(startCol: start, endCol: min(width, start + (timestamp ? 64 : 10)))
        let text = snippet as NSString
        guard let match = pattern.firstMatch(in: snippet, range: NSRange(location: 0, length: text.length)) else { return nil }
        let bracketed = match.range(at: 1)
        let token = bracketed.location == NSNotFound ? match.range(at: 2) : bracketed
        // All characters through the matched word are ASCII, so UTF-16 offsets equal cell columns.
        let lo = start + token.location
        let span = lo..<(lo + token.length)
        for column in span {
            let cell = line[column]
            guard cell.attribute.fg == .defaultColor, cell.attribute.bg == .defaultColor,
                  cell.attribute.style.isEmpty, !cell.hasPayload else { return nil }
            switch cell.semanticContent {
            case .input, .prompt: return nil
            default: break
            }
        }
        return (span, line[lo].getCharacter() == "W" ? warning : error)
    }

    static func color(_ color: NSColor) -> Attribute.Color {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return .trueColor(red: UInt8((rgb.redComponent * 255).rounded()),
                          green: UInt8((rgb.greenComponent * 255).rounded()),
                          blue: UInt8((rgb.blueComponent * 255).rounded()))
    }
}

private final class InteractiveTerminalView: TerminalView {
    var activated: (() -> Void)?
    private lazy var scrollIndicator = subviews.first { $0 is NSScroller } as? NSScroller

    override func viewWillDraw() {
        super.viewWillDraw()
        // Keep the grid width stable when scrollback first becomes available.
        if let indicator = scrollIndicator {
            let opacity: CGFloat = canScroll ? 1 : 0
            if indicator.alphaValue != opacity { indicator.alphaValue = opacity }
        }
    }

    override func mouseDown(with event: NSEvent) {
        activated?()
        super.mouseDown(with: event)
    }
}

final class PaneTerminal: NSView, TerminalViewDelegate {
    private var terminal: InteractiveTerminalView?
    private var process: PaneProcess?
    var onExit: ((Int32) -> Void)?
    var onActivate: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        applyTheme(.current)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged),
                                               name: .paneThemeDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(highlightingChanged),
                                               name: .paneHighlightingDidChange, object: nil)
    }

    @objc private func themeChanged(_ notification: Notification) { applyTheme(.current) }

    @objc private func highlightingChanged(_ notification: Notification) { applyHighlighting(.current) }

    private func applyHighlighting(_ theme: PaneTheme) {
        guard let view = terminal else { return }
        guard PaneTheme.highlightingEnabled else {
            view.plainTextAccent = nil
            return
        }
        let error = LogPrefixInk.color(theme.errorInk)
        let warning = LogPrefixInk.color(theme.warningInk)
        view.plainTextAccent = { line, columns in
            LogPrefixInk.match(line, columns: columns, error: error, warning: warning)
        }
    }

    func applyTheme(_ theme: PaneTheme) {
        layer?.backgroundColor = theme.terminalBackground.cgColor
        guard let view = terminal else { return }
        view.nativeBackgroundColor = theme.terminalBackground
        view.nativeForegroundColor = theme.terminalForeground
        view.caretColor = theme.caret
        view.caretTextColor = theme.terminalBackground
        view.selectedTextBackgroundColor = theme.selection
        view.selectedTextForegroundColor = theme.terminalForeground
        applyHighlighting(theme)
        view.installColors(theme.ansi.map { rgb in
            SwiftTerm.Color(red8: UInt16((rgb >> 16) & 0xff),
                            green8: UInt16((rgb >> 8) & 0xff),
                            blue8: UInt16(rgb & 0xff))
        })
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }
    deinit { process?.stop() }

    func focusTerminal() {
        if let terminal { window?.makeFirstResponder(terminal) }
    }

    func startShell() {
        let accountShell = getpwuid(getuid()).flatMap { account in
            account.pointee.pw_shell.map { String(cString: $0) }
        }
        let userShell = ProcessInfo.processInfo.environment["SHELL"] ?? accountShell ?? "/bin/zsh"
        let shell = FileManager.default.isExecutableFile(atPath: userShell) ? userShell : "/bin/zsh"
        start(executable: shell, arguments: ["-l"], monitor: false)
    }

    func startSSH(destination: String, monitor: Bool) {
        startSSH(destination: destination, monitor: monitor, batchMode: false)
    }

    func startSSH(destination: String, monitor: Bool, batchMode: Bool) {
        do {
            let arguments = try Self.sshArguments(destination: destination, monitor: monitor, batchMode: batchMode)
            start(executable: "/usr/bin/ssh", arguments: arguments, monitor: monitor, batchMode: batchMode)
        } catch {
            NSSound.beep()
            onExit?(2)
        }
    }

    static func sshArguments(destination: String, monitor: Bool, batchMode: Bool) throws -> [String] {
        // Share the control interface's validation for aliases, user names, and IPv6.
        let host = try PaneCommand.destination(destination)
        var arguments = ["-t"]
        if batchMode {
            arguments += ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ConnectionAttempts=1"]
        }
        arguments += ["--", host]
        if monitor {
            // Let the remote login shell load the user's Python/conda PATH.
            arguments.append(#"exec "$SHELL" -lic 'exec nvitop -m'"#)
        }
        return arguments
    }

    private func start(executable: String, arguments: [String], monitor: Bool, batchMode: Bool = false) {
        endSession()
        terminal?.removeFromSuperview()
        // Theme only the 16 named ANSI colors. Keep the extended xterm cube for
        // explicitly indexed colors such as GPU load gradients in terminal dashboards.
        let options = TerminalOptions(cursorStyle: .steadyBlock, scrollback: 1000,
                                      kittyImageCacheLimitBytes: 8 * 1024 * 1024,
                                      ansi256PaletteStrategy: .xterm)
        // Start with usable dimensions even before the containing window is laid out.
        let initial = bounds.width >= 40 && bounds.height >= 40 ? bounds.size : NSSize(width: 640, height: 360)
        let view = InteractiveTerminalView(frame: NSRect(origin: .zero, size: initial),
            font: .monospacedSystemFont(ofSize: 13, weight: .regular), options: options)
        terminal = view
        view.terminalDelegate = self
        applyTheme(.current)
        view.activated = { [weak self] in self?.onActivate?() }
        addSubview(view)
        needsLayout = true
        layoutSubtreeIfNeeded()

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        if env["LANG", default: ""].isEmpty { env["LANG"] = "en_US.UTF-8" }
        env.removeValue(forKey: "TERM_PROGRAM")
        env.removeValue(forKey: "TERM_PROGRAM_VERSION")
        let grid = view.getTerminal()
        do {
            process = try PaneProcess(executable: executable, arguments: arguments,
                environment: env.map { "\($0.key)=\($0.value)" }, directory: NSHomeDirectory(),
                columns: grid.cols, rows: grid.rows,
                output: { [weak view] bytes in view?.feed(byteArray: bytes) },
                exit: { [weak self, weak view] status in
                    if batchMode && status == 255 {
                        view?.feed(text: "\r\n免密直连结束。请查看上方 SSH 提示，检查网络和密钥。首次连接的主机可用普通 SSH 核对指纹；需要密码时也可用普通 SSH 登录。\r\n")
                    }
                    if monitor && status == 127 {
                        view?.feed(text: "\r\n当前远端环境找不到 nvitop。请打开 SSH 面板，检查安装位置及登录 shell 的 PATH。\r\n")
                    }
                    self?.onExit?(status)
                })
        } catch {
            view.feed(text: "\r\n终端启动失败：\(error.localizedDescription)\r\n")
            onExit?(1)
        }
    }

    override func layout() {
        super.layout()
        // Avoid resizing SwiftTerm's backing grid to zero while rebuilding split views.
        guard bounds.width > 20, bounds.height > 20 else { return }
        terminal?.frame = bounds.insetBy(dx: 5, dy: 3)
    }

    func endSession() {
        process?.stop()
        process = nil
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { process?.send(data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        process?.resize(columns: newCols, rows: newRows)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }
}
