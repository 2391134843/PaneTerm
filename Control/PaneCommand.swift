import Foundation
import Darwin

struct PaneControlError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum PaneDirection: String, Equatable {
    case left, right, up, down

    fileprivate init?(word: String) {
        switch word.lowercased() {
        case "left", "左", "左侧", "左边": self = .left
        case "right", "右", "右侧", "右边", "左右", "水平": self = .right
        case "up", "上", "上方", "上边": self = .up
        case "down", "下", "下方", "下边", "上下", "垂直": self = .down
        default: return nil
        }
    }
}

enum PaneCommand: Equatable {
    case list
    case newWindow
    case detach(Int?)
    case split(PaneDirection, Int?)
    case focus(Int)
    case ssh(destination: String, pane: Int?)
    case gpu(destination: String?, pane: Int?)
    case direct(destination: String, monitor: Bool, pane: Int?)

    static let help = """
    list                         列出所有窗口和面板
    window                       在新窗口打开终端
    detach [ID]                  把已有面板和会话移到独立窗口
    split left|right|up|down [ID] 在选中或指定的面板旁分屏
    focus ID                     选中面板
    ssh HOST [ID]                在选中或指定的面板连接 SSH
    gpu [HOST] [ID]              在服务器持续运行 nvitop
    direct HOST [ID]             使用已有 SSH 凭据免密直连
    direct-gpu HOST [ID]         免密直连并持续运行 nvitop
    也可输入「在 2 号面板直连 gpu-lab」「在 2 号面板免密监控 gpu-lab」「向右分屏」。
    """

    private static let unknown = PaneControlError("无法识别指令。可输入「向右分屏」「在 2 号面板免密监控 gpu-lab」或「列出面板」。")
    private static let panelLabel = #"(?:面板|分屏|终端|窗格)"#
    private static let panelNumber = #"(?:#?\s*([0-9]+)\s*号?\s*"# + panelLabel + "|" + panelLabel + #"\s*#?\s*([0-9]+)\s*号?)"#
    private static let directions = #"(左右|上下|水平|垂直|左侧|左边|右侧|右边|上方|上边|下方|下边|左|右|上|下)"#

    static func parse(_ input: String) throws -> PaneCommand {
        guard input.utf8.count <= 8192, !input.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) && $0 != "\t"
        }) else { throw PaneControlError("指令过长或包含换行、控制字符。") }
        var command = input.trimmingCharacters(in: .whitespaces)
        if command.hasSuffix("。") { command.removeLast() }
        command = command.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { throw unknown }

        if match(#"^(?:list|ls|列出(?:全部|所有)?(?:面板|窗口|终端)|查看(?:面板|窗口)列表)$"#, command) != nil { return .list }
        if match(#"^(?:window|new(?:\s+window)?|(?:打开|新建|创建|新开)?(?:一个)?新?窗口)$"#, command) != nil { return .newWindow }
        if let groups = match(#"^(?:切换到?|选中|选择|聚焦|转到|进入)\s*"# + panelNumber + "$", command) {
            return .focus(try number(groups[0] ?? groups[1]))
        }

        var target: Int?
        if let groups = match(#"^(?:请\s*)?(?:在|给|把|让|用)?\s*"# + panelNumber + #"\s*(?:中|里|上)?\s*[,，]?\s*(.+)$"#, command) {
            target = try number(groups[0] ?? groups[1])
            command = groups[2]!
        }
        if match(#"^(?:移到|移至|移动到|拆到)\s*(?:独立|单独|新)窗口$"#, command) != nil {
            return .detach(target)
        }

        if let groups = match(#"^(?:向|往|在)?\s*"# + directions + #"\s*(?:分屏|拆分|切分|新建面板|打开面板)$"#, command) {
            if let direction = PaneDirection(word: groups[0]!) { return .split(direction, target) }
        }
        if let groups = match(#"^(?:分屏|切分|拆分)\s*(?:到|向)?\s*"# + directions + "$", command) {
            if let direction = PaneDirection(word: groups[0]!) { return .split(direction, target) }
        }

        if match(#"^(?:持续\s*)?(?:监控|查看|监测)\s*(?:当前|这台|本)(?:服务器|主机)(?:\s*的?\s*(?:显卡|GPU)(?:\s*使用(?:情况|率)?)?)?$"#, command) != nil {
            return .gpu(destination: nil, pane: target)
        }
        let hostWord = #"([^\s，,]+?)"#
        let connect = #"(?:(?:SSH\s*)?(?:连接|登录)(?:到)?|ssh\s+)"#
        let monitor = #"(?:持续\s*)?(?:监控|查看|监测)(?:\s*(?:显卡|GPU(?![A-Za-z0-9_.@:%\[\]-]))(?:\s*使用(?:情况|率)?)?)?"#
        let runMonitor = #"(?:持续\s*)?(?:运行|打开|启动)?\s*nvitop"#
        if let groups = match(#"^(?:(?:免密\s*)?直连|免密\s*连接)(?:到)?\s*"# + hostWord + "$", command) {
            return .direct(destination: try destination(groups[0]!), monitor: false, pane: target)
        }
        if let groups = match(#"^免密\s*"# + monitor + #"\s*"# + hostWord + "$", command) {
            return .direct(destination: try destination(groups[0]!), monitor: true, pane: target)
        }
        if let groups = match("^" + connect + #"\s*"# + hostWord + #"\s*[,，]?\s*(?:并(?:且)?|然后|后|再)\s*(?:"# + monitor + "|" + runMonitor + ")$", command) {
            return .gpu(destination: try destination(groups[0]!), pane: target)
        }
        if let groups = match("^" + monitor + #"\s*"# + hostWord + #"\s*的\s*(?:显卡|GPU)(?:\s*使用(?:情况|率)?)?$"#, command) {
            return .gpu(destination: try destination(groups[0]!), pane: target)
        }
        if let groups = match("^" + monitor + #"(?:\s*"# + hostWord + #")?$"#, command) {
            return .gpu(destination: try groups[0].map(destination), pane: target)
        }
        if let groups = match(#"^(?:SSH\s*)?(?:连接|登录)(?:到)?\s*"# + hostWord + "$", command) {
            return .ssh(destination: try destination(groups[0]!), pane: target)
        }
        if match("^" + runMonitor + "$", command) != nil { return .gpu(destination: nil, pane: target) }

        let words = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var args = Array(words.dropFirst())
        if args.count >= 2 && args[args.count - 2] == "--pane" {
            guard target == nil else { throw PaneControlError("请只指定一个面板。") }
            target = try number(args.removeLast())
            args.removeLast()
        }
        func positionalTarget(_ id: String?) throws -> Int? {
            if let id = id {
                guard target == nil else { throw PaneControlError("请只指定一个面板。") }
                return try number(id)
            }
            return target
        }
        switch words.first?.lowercased() {
        case "detach" where args.count <= 1:
            return .detach(try positionalTarget(args.first))
        case "focus" where args.count == 1 && target == nil:
            return .focus(try number(args[0]))
        case "split" where (1...2).contains(args.count):
            guard let direction = PaneDirection(word: args[0]) else { throw PaneControlError("分屏方向可选 left、right、up 或 down。") }
            return .split(direction, try positionalTarget(args.count == 2 ? args[1] : nil))
        case "ssh" where (1...2).contains(args.count):
            return .ssh(destination: try destination(args[0]), pane: try positionalTarget(args.count == 2 ? args[1] : nil))
        case "direct", "direct-gpu":
            guard (1...2).contains(args.count) else { throw PaneControlError("免密连接需要指定 SSH 主机，例如 direct gpu-lab 或 direct-gpu gpu-lab 2。") }
            let pane = try positionalTarget(args.count == 2 ? args[1] : nil)
            return .direct(destination: try destination(args[0]), monitor: words[0].lowercased() == "direct-gpu", pane: pane)
        case "gpu", "nvitop":
            guard args.count <= 2 else { throw unknown }
            if args.count == 1 && (args[0].hasPrefix("#") || args[0].allSatisfy({ $0.isNumber })) {
                return .gpu(destination: nil, pane: try positionalTarget(args[0]))
            }
            return .gpu(destination: try args.first.map(destination), pane: try positionalTarget(args.count == 2 ? args[1] : nil))
        default: throw unknown
        }
    }

    private static func number(_ text: String?) throws -> Int {
        let label = text ?? ""
        let digits = label.dropFirst(label.hasPrefix("#") ? 1 : 0)
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let id = Int(digits), id > 0 else { throw PaneControlError("面板编号须为正整数，例如 2 或 #2。") }
        return id
    }

    static func destination(_ text: String) throws -> String {
        let error = PaneControlError("SSH 地址无效。请输入 ~/.ssh/config 中的主机名、user@host 或 IPv6 地址。")
        guard text.utf8.count <= 512, text.utf8.allSatisfy({ $0 < 128 }) else { throw error }
        let parts = text.components(separatedBy: "@")
        guard parts.count == 1 || parts.count == 2, var host = parts.last, !host.isEmpty else { throw error }
        if parts.count == 2, match(#"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, parts[0]) == nil { throw error }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
            guard host.contains(":") else { throw error }
        }
        if host.contains(":") {
            let scoped = host.components(separatedBy: "%")
            guard scoped.count <= 2, scoped.count == 1 || match(#"^[A-Za-z0-9_.-]+$"#, scoped[1]) != nil else { throw error }
            var raw = in6_addr()
            guard inet_pton(AF_INET6, scoped[0], &raw) == 1 else { throw error }
        } else {
            guard host.utf8.count <= 255, match(#"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, host) != nil else { throw error }
        }
        return text
    }

    // All patterns are anchored literals supplied by this parser.
    private static func match(_ pattern: String, _ text: String) -> [String?]? {
        let source = text as NSString
        let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        guard let result = regex.firstMatch(in: text, range: NSRange(location: 0, length: source.length)),
              result.range.length == source.length else { return nil }
        return (1..<result.numberOfRanges).map {
            let range = result.range(at: $0)
            return range.location == NSNotFound ? nil : source.substring(with: range)
        }
    }
}
