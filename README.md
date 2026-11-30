# 栖窗 · PaneTerm

一个轻量的原生 macOS 分屏终端。在左边用 SSH 工作，在右边用 `nvitop` 看同一台服务器的显卡，也可以把监控面板移到另一块屏幕。每个面板都有自己的终端、主机选择和会话菜单。

![Cursor Dark 下的三个独立终端，左边展示模拟 GPU 负载，右侧展示示例任务与日志](docs/preview-dark.png)

深色三分屏示例。图中 GPU 读数、主机别名和任务均为虚构的演示数据。

## 安装

发布版适用于 **macOS 13 或更新版本的 Apple 芯片 Mac（arm64）**。[下载 DMG 安装包](https://github.com/2391134843/PaneTerm/releases/download/v1.3.0/PaneTerm-1.3-macOS-arm64.dmg) · [版本记录和 SHA-256 校验](https://github.com/2391134843/PaneTerm/releases)

1. 下载并打开 Release 中的 `.dmg` 文件。
2. 将窗口中的 `PaneTerm.app` 拖入 `Applications`，然后推出磁盘映像。
3. 在“应用程序”中双击打开栖窗。

发布包使用本地 ad-hoc 签名，尚未经过 Apple 公证。如果 macOS 提示无法验证开发者，先关闭提示。确认下载来自本项目的 Release 后，在“系统设置 → 隐私与安全性”中为栖窗选择“仍要打开”，按系统提示确认。[Apple 关于首次打开应用的说明](https://support.apple.com/zh-cn/102445)

## 在同一窗口工作和监控 GPU

1. 打开栖窗，在面板 `#1` 点击 **连接**。从“免密直连”列表选择自己的 SSH 别名，例如 `gpu-lab`。首次连接需要核对主机指纹，或需要输入密码时，在上方输入主机并选择 **SSH**。
2. 按 **⌘D** 新建右侧面板。在新面板点 **GPU** 并选择同一主机，左侧的交互式 SSH 可以继续使用。也可以在“连接”列表中按住 **⌥ Option** 点选别名，直接打开该机的 GPU 监控。
3. 拖动分隔线调整大小。在面板的 **⋯** 菜单中选择“拆出为独立窗口”，该面板的编号、会话及现有输出会跟随它移动。

栖窗调用系统 OpenSSH，沿用 `~/.ssh/config`、密钥、ssh-agent 和跳板机配置。主机列表读取配置中明确声明的 `Host` 别名及 `Include` 文件。端口和用户名可写在对应的主机配置里，也可以直接输入 `user@host`。

GPU 面板在远端登录 shell 里运行 `nvitop -m`。服务器需要有可用的 NVIDIA 驱动，且该 shell 能找到 `nvitop`。监控随连接持续刷新，按 `q` 退出。同一面板中已有的 SSH 和监控会话可从 **⋯** 菜单切换。[nvitop 安装与使用说明](https://github.com/XuehaiPan/nvitop#installation)

## 给面板发指令

按 **⌘K** 打开窗口底部的指令栏，每次输入一条。编号在本次运行的所有窗口中唯一，省略编号时使用当前选中的面板。`gpu-lab` 和 `node-02` 是示例别名。

| 想做的事 | 指令示例 |
| --- | --- |
| 查看窗口、面板编号和会话 | `列出面板` |
| 在当前面板右侧或上方分屏 | `向右分屏`、`向上分屏` |
| 在指定面板免密连接主机 | `在 1 号面板直连 gpu-lab` |
| 打开另一台主机的 GPU 监控 | `在 2 号面板免密监控 node-02` |
| 监控面板通过栖窗连接的当前主机 | `在 1 号面板持续监控当前服务器的显卡使用情况` |
| 拆出面板 | `把 2 号面板移到独立窗口` |

如果在本地 shell 里手动执行了 `ssh`，可以直接在远端提示符输入 `nvitop -m`，也可以在栖窗的指令中写出目标主机。

应用运行时，本机脚本和能调用本地命令的工具也可以选中指定面板。以下示例假定栖窗安装在“应用程序”文件夹中。先查看 `list` 的实际编号，再执行后续指令。

```sh
ctl="/Applications/PaneTerm.app/Contents/MacOS/PaneTerm"
"$ctl" --ctl list
"$ctl" --ctl split right 1
"$ctl" --ctl direct-gpu node-02 2
"$ctl" --ctl focus 1
```

`--ctl help` 显示支持的命令。控制端通过当前用户的本机 Unix socket 与应用通信。

## 常用快捷键

| 操作 | 快捷键 |
| --- | --- |
| 新建窗口 | ⌘N |
| 向右 / 向下分屏 | ⌘D / ⇧⌘D |
| 上一个 / 下一个面板 | ⌘[ / ⌘] |
| 输入指令 / 选择主机 | ⌘K / ⌘L |
| 关闭面板 / 关闭窗口 | ⌘W / ⇧⌘W |

在“外观”菜单中可切换 Better Selenized Light 和 Cursor Dark，也可以开关普通日志中警告、错误级别词及面板非零退出码的高亮。

![浅色双分屏，左侧的示例日志中仅警告和错误级别词着色，右侧显示修复结果](docs/preview-light.png)

浅色双分屏示例。左侧查看校验日志，右侧核对修复结果。

## 从源码构建和测试

在安装了 Xcode Command Line Tools 的 Mac 上，从仓库根目录运行以下命令。项目使用 AppKit，仓库内含固定版本的 SwiftTerm，构建可离线完成。已用 Swift 6.1 工具链构建。

```sh
./build.sh
open build/PaneTerm.app
```

下面的本地测试覆盖指令解析，包括中文指令、面板编号和无效输入。

```sh
mkdir -p build/checks
xcrun swiftc -swift-version 5 Control/*.swift Control/Checks/ControlCheck.swift -o build/checks/control-check
./build/checks/control-check
```

要生成同样的拖拽安装包，在构建完成后运行以下命令。脚本会只读挂载验证，并检查拖拷后应用的代码签名。

```sh
./scripts/package-dmg.sh build/PaneTerm.app build/PaneTerm.dmg
```

## 许可

栖窗原创代码采用 MIT 许可证。SwiftTerm 及其内含数据的版权和许可另见第三方声明。[MIT 许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
