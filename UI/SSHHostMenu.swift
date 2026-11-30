import Foundation
import Darwin

enum SSHHostMenu {
    // OpenSSH resolves relative Include paths in a user's config from ~/.ssh.
    // Reading only config files keeps opening the menu independent of the network.
    static func aliases(config: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".ssh/config")) -> [String] {
        let base = config.deletingLastPathComponent()
        var visited = Set<String>()
        var seen = Set<String>()
        var hosts = [String]()

        func read(_ url: URL, depth: Int) {
            let file = url.standardizedFileURL.resolvingSymlinksInPath()
            guard depth <= 16, visited.insert(file.path).inserted,
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let content = try? String(contentsOf: file, encoding: .utf8) else { return }
            for line in content.split(whereSeparator: { $0.isNewline }) {
                let directive = line.drop(while: { $0.isWhitespace })
                let key = directive.prefix { !$0.isWhitespace && $0 != "=" }.lowercased()
                guard key == "host" || key == "include" else { continue }
                var rest = directive.dropFirst(key.count).drop(while: { $0.isWhitespace })
                if rest.first == "=" { rest = rest.dropFirst() }
                let values = tokens(rest)
                if key == "include" {
                    for pattern in values {
                        let expanded = (pattern as NSString).expandingTildeInPath
                        let path = expanded.hasPrefix("/") ? expanded : base.appendingPathComponent(expanded).path
                        for match in matches(path) { read(URL(fileURLWithPath: match), depth: depth + 1) }
                    }
                } else {
                    for host in values where (try? PaneCommand.destination(host)) != nil {
                        if seen.insert(host.lowercased()).inserted { hosts.append(host) }
                    }
                }
            }
        }
        read(config, depth: 0)
        return hosts
    }

    private static func tokens(_ text: Substring) -> [String] {
        var parts = [String]()
        var token = ""
        var quoted: Character?
        var escaped = false
        for char in text {
            if escaped { token.append(char); escaped = false; continue }
            if char == "\\" { escaped = true; continue }
            if let mark = quoted {
                if char == mark { quoted = nil } else { token.append(char) }
            } else if char == "\"" || char == "'" {
                quoted = char
            } else if char == "#" && token.isEmpty {
                break
            } else if char.isWhitespace {
                if !token.isEmpty { parts.append(token); token = "" }
            } else {
                token.append(char)
            }
        }
        if !token.isEmpty { parts.append(token) }
        return parts
    }

    private static func matches(_ pattern: String) -> [String] {
        var paths = glob_t()
        defer { globfree(&paths) }
        guard glob(pattern, 0, nil, &paths) == 0, let entries = paths.gl_pathv else { return [] }
        return (0..<Int(paths.gl_pathc)).compactMap { entries[$0].map { String(cString: $0) } }
    }
}
