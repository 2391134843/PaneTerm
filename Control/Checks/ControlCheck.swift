import Foundation
import Darwin

@main
enum ControlCheck {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--ctl" { exit(PaneControlCLI.run(Array(args.dropFirst()))) }
        if args == ["serve"] {
            let server = PaneControlServer()
            try server.start { command in
                guard Thread.isMainThread else { throw PaneControlError("handler is off main") }
                if command == .focus(999) { throw PaneControlError("missing pane") }
                return String(describing: command)
            }
            // Test process with a finite lifetime; a crash also exercises stale-socket recovery.
            let timer = Timer(timeInterval: 20, repeats: false) { _ in server.stop(); exit(0) }
            RunLoop.main.add(timer, forMode: .default)
            RunLoop.main.run()
            return
        }
        let known: [(String, PaneCommand)] = [
            ("focus #2", .focus(2)), ("detach #2", .detach(2)), ("split left #2", .split(.left,2)),
            ("监控 gpu-02", .gpu(destination: "gpu-02", pane: nil)),
            ("监控 gpu03", .gpu(destination: "gpu03", pane: nil)),
            ("监控 GPU", .gpu(destination: nil, pane: nil)),
            ("ssh gpu-lab #2", .ssh(destination:"gpu-lab",pane:2)),
            ("direct gpu-lab #2", .direct(destination:"gpu-lab", monitor:false, pane:2)),
            ("direct-gpu gpu-lab #2", .direct(destination:"gpu-lab", monitor:true, pane:2)),
            ("gpu #2", .gpu(destination:nil,pane:2)), ("nvitop #2", .gpu(destination:nil,pane:2)),
            ("gpu gpu-lab --pane #2", .gpu(destination:"gpu-lab",pane:2)),
            ("detach", .detach(nil)), ("detach 3", .detach(3)), ("detach --pane 12", .detach(12)),
            ("移到独立窗口", .detach(nil)), ("在 2 号面板移到独立窗口", .detach(2)),
            ("把 2 号面板移到独立窗口", .detach(2)), ("窗口", .newWindow),
            ("list", .list), ("列出所有窗口", .list), ("创建一个新窗口", .newWindow), ("new", .newWindow),
            ("向右分屏", .split(.right,nil)), ("在 2 号面板向左分屏", .split(.left,2)),
            ("在面板 #12 向上分屏", .split(.up,12)), ("上下分屏", .split(.down,nil)),
            ("split right 29", .split(.right,29)), ("split down --pane 99", .split(.down,99)),
            ("focus 12", .focus(12)), ("选中面板 12", .focus(12)), ("选择 12 号面板", .focus(12)),
            ("ssh u@gpu-lab 2", .ssh(destination:"u@gpu-lab",pane:2)),
            ("ssh u@[fe80::1%en0] --pane 12", .ssh(destination:"u@[fe80::1%en0]",pane:12)),
            ("连接到 node-02", .ssh(destination:"node-02",pane:nil)),
            ("在2号面板监控 gpu-lab", .gpu(destination:"gpu-lab",pane:2)),
            ("在面板 #3 持续监控 gpu-lab 的 GPU 使用率。", .gpu(destination:"gpu-lab",pane:3)),
            ("给 3 号面板连接 gpu-lab 并运行 nvitop", .gpu(destination:"gpu-lab",pane:3)),
            ("在 3 号面板监控显卡", .gpu(destination:nil,pane:3)),
            ("持续监控当前服务器的显卡使用情况", .gpu(destination:nil,pane:nil)),
            ("在 2 号面板持续监控当前服务器的显卡使用情况", .gpu(destination:nil,pane:2)),
            ("监控 gpu-lab", .gpu(destination:"gpu-lab",pane:nil)),
            ("gpu", .gpu(destination:nil,pane:nil)), ("gpu gpu-lab", .gpu(destination:"gpu-lab",pane:nil)),
            ("gpu 4", .gpu(destination:nil,pane:4)), ("nvitop gpu-lab 3", .gpu(destination:"gpu-lab",pane:3)),
            ("gpu --pane 4", .gpu(destination:nil,pane:4)),
            ("在 2 号面板直连 gpu-lab", .direct(destination: "gpu-lab", monitor: false, pane: 2)),
            ("免密直连到 user@gpu-lab", .direct(destination: "user@gpu-lab", monitor: false, pane: nil)),
            ("在 2 号面板免密监控 gpu-lab", .direct(destination: "gpu-lab", monitor: true, pane: 2)),
            ("免密连接 gpu-lab", .direct(destination: "gpu-lab", monitor: false, pane: nil)),
            ("direct gpu-lab 3", .direct(destination: "gpu-lab", monitor: false, pane: 3)),
            ("direct-gpu gpu-lab --pane 2", .direct(destination: "gpu-lab", monitor: true, pane: 2)),
            ("direct-gpu gpu-lab", .direct(destination: "gpu-lab", monitor: true, pane: nil)),
            ("ssh 2001:db8::1", .ssh(destination:"2001:db8::1",pane:nil))
        ]
        for (input, expected) in known {
            let parsed: PaneCommand
            do { parsed = try PaneCommand.parse(input) }
            catch { fatalError("Failed to parse \(input): \(error)") }
            guard parsed == expected else { fatalError("Unexpected parse for \(input): \(parsed)") }
        }
        let invalid = ["focus -1","focus 0","ssh -V","ssh u@-V","ssh h;say","gpu host/o","ssh [x]",
                       "ssh ::oops","ssh user@@host","ssh gpu-lab;uname","gpu good\nbad","在0号面板监控 u",
                       "split diagonal","在 2 号面板 ssh foo 3","gpu --pane 2 --pane 4","other stuff",
                       "direct","direct-gpu","direct -oProxyCommand=bad",
                       "direct-gpu gpu-lab --pane -1", "在 2 号面板直连 -V",
                       "detach -1", "detach 1 2", "在 2 号面板 detach 3", "detach --pane 0",
                       "focus ##2", "detach #0", "gpu ##2", "nvitop #0", "split down --pane #",
                       "ssh #2", "direct #2", "direct-gpu #2", "gpu #2 #3"]
        for input in invalid {
            do {
                _ = try PaneCommand.parse(input)
                fatalError("Accepted invalid command: " + input)
            } catch is PaneControlError {}
        }
        print("Passed \(known.count) recognized and \(invalid.count) invalid commands.")
    }
}
