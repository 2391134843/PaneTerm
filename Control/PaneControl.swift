import Foundation
import Darwin

private enum LocalSocket {
    // A short, stable path also works for CLI callers with a different TMPDIR.
    static let directory = "/private/tmp/mac-split-terminal-" + String(geteuid())
    static let path = directory + "/control.sock"
    static let maxRequest = 8192
    static let maxResponse = 512 * 1024

    static func failure(_ action: String, code: Int32 = errno) -> PaneControlError {
        PaneControlError(action + "（" + String(cString: strerror(code)) + "）")
    }

    static func prepareDirectory() throws {
        if mkdir(directory, 0o700) < 0 && errno != EEXIST { throw failure("无法创建本机控制目录") }
        try checkDirectory()
    }

    static func checkDirectory() throws {
        var entry = stat()
        guard lstat(directory, &entry) == 0 else { throw failure("找不到本机控制目录，请先打开应用") }
        guard entry.st_uid == geteuid(), (entry.st_mode & S_IFMT) == S_IFDIR,
              (entry.st_mode & 0o077) == 0 else { throw PaneControlError("本机控制目录权限异常。") }
    }

    static func withAddress<T>(_ operation: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count <= capacity else { throw PaneControlError("本机通信路径过长。") }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            _ = bytes.withUnsafeBytes { $0.copyBytes(to: buffer) }
        }
        let length = MemoryLayout<sa_family_t>.size + 1 + bytes.count
        address.sun_len = UInt8(length)
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try operation($0, socklen_t(length))
            }
        }
    }

    static func make() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw failure("创建本机通信失败") }
        if fcntl(descriptor, F_SETFD, FD_CLOEXEC) < 0 {
            let error = failure("设置本机通信失败")
            close(descriptor)
            throw error
        }
        return descriptor
    }

    static func prepareConnection(_ fd: Int32, timeout: Int) throws {
        var enabled: Int32 = 1
        var deadline = timeval(tv_sec: timeout, tv_usec: 0)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &deadline, socklen_t(MemoryLayout.size(ofValue: deadline))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &deadline, socklen_t(MemoryLayout.size(ofValue: deadline))) == 0
        else { throw failure("设置本机通信失败") }
    }

    static func verifyPeer(_ fd: Int32) throws {
        var user = uid_t.max
        var group = gid_t.max
        guard getpeereid(fd, &user, &group) == 0 && user == geteuid() else {
            throw PaneControlError("本机通信连接属于其他用户。")
        }
    }

    static func sendFrame(_ data: Data, to fd: Int32, limit: Int) throws {
        guard data.count <= limit else { throw PaneControlError("本机通信消息过长。") }
        var size = UInt32(data.count).bigEndian
        var frame = withUnsafeBytes(of: &size) { Data($0) }
        frame.append(data)
        try frame.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw failure("发送本机消息失败") }
                offset += n
            }
        }
    }

    static func receiveFrame(from fd: Int32, limit: Int) throws -> Data {
        func readBytes(_ length: Int) throws -> Data {
            var data = Data(count: length)
            try data.withUnsafeMutableBytes { bytes in
                var offset = 0
                while offset < length {
                    let n = Darwin.read(fd, bytes.baseAddress!.advanced(by: offset), length - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else {
                        if n == 0 { throw PaneControlError("本机通信已中断。") }
                        throw failure("读取本机消息失败")
                    }
                    offset += n
                }
            }
            return data
        }
        let header = try readBytes(4)
        let length = header.reduce(0) { $0 * 256 + Int($1) }
        guard length > 0 && length <= limit else { throw PaneControlError("本机消息大小无效。") }
        return try readBytes(length)
    }
}

private struct LocalReply: Codable {
    let ok: Bool
    let message: String
}

// start/stop are called by the AppKit delegate on the main thread. Only the
// brief execution of a parsed command runs there; socket I/O stays off it.
final class PaneControlServer {
    private let queue = DispatchQueue(label: "mac.split-terminal.control.accept")
    private let workers = DispatchQueue(label: "mac.split-terminal.control.connections", attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 8)
    private var source: DispatchSourceRead?
    private var lockFile: Int32 = -1

    func start(handler: @escaping (PaneCommand) throws -> String) throws {
        guard source == nil else { return }
        try LocalSocket.prepareDirectory()
        let lock = Darwin.open(LocalSocket.directory + "/lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw LocalSocket.failure("无法创建控制锁") }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock)
            throw PaneControlError("已有另一个实例在接收面板指令。")
        }

        var listener: Int32 = -1
        var ownsPath = false
        do {
            // Holding the process-wide lock makes removal of a crash-stale
            // socket safe even if two copies start at once.
            if unlink(LocalSocket.path) < 0 && errno != ENOENT { throw LocalSocket.failure("无法清理旧的本机连接") }
            listener = try LocalSocket.make()
            guard try LocalSocket.withAddress({ Darwin.bind(listener, $0, $1) }) == 0 else {
                throw LocalSocket.failure("无法绑定本机通信")
            }
            ownsPath = true
            guard chmod(LocalSocket.path, 0o600) == 0, listen(listener, 16) == 0,
                  fcntl(listener, F_SETFL, O_NONBLOCK) == 0 else { throw LocalSocket.failure("无法启动本机控制") }

            let fd = listener
            let acceptSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let workers = self.workers
            let slots = self.slots
            acceptSource.setEventHandler {
                while true {
                    let client = accept(fd, nil, nil)
                    if client < 0 && errno == EINTR { continue }
                    guard client >= 0 else { return }
                    guard slots.wait(timeout: .now()) == .success else { close(client); continue }
                    workers.async {
                        defer { close(client); slots.signal() }
                        do {
                            guard fcntl(client, F_SETFL, 0) == 0 else { throw LocalSocket.failure("本机连接不可用") }
                            try LocalSocket.prepareConnection(client, timeout: 5)
                            try LocalSocket.verifyPeer(client)
                            let data = try LocalSocket.receiveFrame(from: client, limit: LocalSocket.maxRequest)
                            guard let input = String(data: data, encoding: .utf8) else { throw PaneControlError("指令应为 UTF-8 文本。") }
                            let command = try PaneCommand.parse(input)
                            let result = try DispatchQueue.main.sync { try handler(command) }
                            try Self.reply(LocalReply(ok: true, message: result), to: client)
                        } catch {
                            try? Self.reply(LocalReply(ok: false, message: error.localizedDescription), to: client)
                        }
                    }
                }
            }
            acceptSource.setCancelHandler { close(fd) }
            lockFile = lock
            source = acceptSource
            acceptSource.resume()
        } catch {
            if ownsPath { unlink(LocalSocket.path) }
            if listener >= 0 { close(listener) }
            close(lock)
            throw error
        }
    }

    private static func reply(_ reply: LocalReply, to client: Int32) throws {
        try LocalSocket.sendFrame(JSONEncoder().encode(reply), to: client, limit: LocalSocket.maxResponse)
    }

    func stop() {
        guard let source = source else { return }
        source.cancel()
        self.source = nil
        unlink(LocalSocket.path)
        close(lockFile)
        lockFile = -1
    }

    deinit { stop() }
}

enum PaneControlCLI {
    // Return codes follow sysexits conventions for usage and unavailability.
    static func run(_ arguments: [String]) -> Int32 {
        if arguments.isEmpty || arguments == ["help"] || arguments == ["--help"] || arguments == ["-h"] {
            print(PaneCommand.help)
            return 0
        }
        let input = arguments.joined(separator: " ")
        do { _ = try PaneCommand.parse(input) }
        catch { return fail(error.localizedDescription, 64) }
        do {
            try LocalSocket.checkDirectory()
            let fd = try LocalSocket.make()
            defer { close(fd) }
            try LocalSocket.prepareConnection(fd, timeout: 30)
            guard try LocalSocket.withAddress({ Darwin.connect(fd, $0, $1) }) == 0 else {
                throw LocalSocket.failure("无法连接应用，请先打开应用再执行指令")
            }
            try LocalSocket.verifyPeer(fd)
            try LocalSocket.sendFrame(Data(input.utf8), to: fd, limit: LocalSocket.maxRequest)
            let data = try LocalSocket.receiveFrame(from: fd, limit: LocalSocket.maxResponse)
            let result = try JSONDecoder().decode(LocalReply.self, from: data)
            if result.ok { print(result.message); return 0 }
            return fail(result.message, 1)
        } catch { return fail(error.localizedDescription, 69) }
    }

    private static func fail(_ text: String, _ code: Int32) -> Int32 {
        FileHandle.standardError.write(Data((text + "\n").utf8))
        return code
    }
}
