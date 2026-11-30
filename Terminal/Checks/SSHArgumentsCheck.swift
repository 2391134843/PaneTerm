import Foundation

@main
struct SSHArgumentsCheck {
    @MainActor static func main() throws {
        let host = "researcher@[fe80::1%en0]"
        let remoteMonitor = #"exec "$SHELL" -lic 'exec nvitop -m'"#
        for batchMode in [false, true] {
            for monitor in [false, true] {
                var expected = ["-t"]
                if batchMode {
                    expected += ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ConnectionAttempts=1"]
                }
                expected += ["--", host]
                if monitor { expected.append(remoteMonitor) }
                let actual = try PaneTerminal.sshArguments(destination: host, monitor: monitor, batchMode: batchMode)
                precondition(actual == expected)
            }
        }
        let longAlias = String(repeating: "a", count: 255)
        let longDestination = "user@" + longAlias
        let allowed = try PaneTerminal.sshArguments(destination: longDestination, monitor: false, batchMode: true)
        precondition(allowed.last == longDestination)
        for invalid in [longAlias + "a", "-F", "bad host", "name;whoami", "u@@host", "host\n"] {
            precondition((try? PaneTerminal.sshArguments(destination: invalid, monitor: true, batchMode: true)) == nil)
        }
        print("SSH argument checks passed")
    }
}
