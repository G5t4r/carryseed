<h1 align="center">Carryseed</h1>

<p align="center">
  在 Apple Silicon Mac 上运行未经修改的 iOS 用户态。<br>
  不做 CPU 模拟。基于 <a href="https://github.com/tiann/iDroid">iDroid</a>。
</p>

<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b>
</p>

<p align="center">
  <a href="https://carryseed.com/">网站</a> ·
  <a href="https://carryseed.com/docs/">文档</a> ·
  <a href="https://carryseed.com/blog/">博客</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="PLAN.md">方案与路线图</a> ·
  <a href="KNOWN-ISSUES.md">已知问题（英文）</a> ·
  <a href="https://t.me/carryseed">Telegram</a> ·
  <a href="https://discord.gg/qBrwsf8aF3">Discord</a>
</p>

---

Carryseed（carry + seed）是一颗随身带着的种子：同一个 iOS，带到哪台电脑就种在哪台电脑上。
0.1.0 发布之前它叫 Pipsill。

> 本文是 [README.md](README.md) 的中文版；两者不一致时以英文版为准。文档和网站以英文为主。

## 感谢 iDroid

Carryseed 来自 [tiann](https://github.com/tiann) 和贡献者们的 [iDroid](https://github.com/tiann/iDroid)。
让 iOS 在这里跑起来的一切都源于它：代替苹果 XNU 内核、回答 iOS 每一个系统调用的 `ikernel`，
准备固件的 `fwprep`，以及 Carryseed 所依赖的 Linux 服务。感谢他们的工作，并以 GPL 公开。
他们的完整历史保留在本仓库中，每个提交都保留原作者。

## 独立的分支

Carryseed 把 iDroid 的成果从 Android 手机带到了 Mac。它改动了内核、固件工具和 Linux 服务，
还加入了 Mac 应用和 Mac 的 GPU，这些改动太大、也太专门，没法回到上游。所以 Carryseed 作为
独立分支自行开发，在有必要时吸收上游的修复。它不是 iDroid：Carryseed 的问题请报到这里，
不要报给 iDroid。

> **仍在开发中。** Carryseed 不包含任何苹果软件：首次启动时直接从苹果服务器下载固件。

## 平台

Carryseed 只在 Apple Silicon 的 macOS 上运行。应用会启动自带的小型 arm64 Linux 虚拟机
（libkrun，基于苹果的 Hypervisor 框架，里面是 Debian），iOS 就在里面运行；不需要另外安装
任何东西。iOS 用 Mac GPU 上的 Metal 绘制，画面直接进入应用窗口。

## 能做什么

- 首次设置之后，iOS 27.2.1（iPhone 14）10 秒内启动到主屏幕。
- 原生 Mac 窗口（`mac-panel`）：用鼠标触摸，用妙控鼠标或触控板拖动和捏合（或按住 Option 拖动），
  Mac 键盘作为硬件键盘，Home / 电源 / 音量按键，声音从 Mac 扬声器输出，设置窗口里可以调电量和充电状态。
- 把未加密的 `.ipa` 拖到窗口上即可安装自己的应用。
- 49 个系统自带应用都能打开，主屏幕有壁纸。
- 软件包和插件（0.4）：[Sileo](https://getsileo.app/) 包管理器和 rootless 的 Procursus 软件包，
  以及用 ElleKit 注入 SpringBoard 和应用的插件（tweak）。两者默认关闭，在“设置 > Packages”里打开
  （[说明](docs/packages.md)）。

图形直接走 Mac 自己的 Metal，视频播放和录制走 Mac 的媒体引擎。还不能用的功能见
[KNOWN-ISSUES.md](KNOWN-ISSUES.md)。

## 和 Xcode 模拟器的区别

模拟器运行的是为 macOS 编译的 iOS，用来跑你在 Xcode 里构建的应用。Carryseed 运行的是苹果
未经修改的 iPhone 固件二进制：真正的 SpringBoard、系统守护进程、锁屏和自带应用。它们在
Apple Silicon 上原生运行，由一个净室实现的内核层代替 XNU。因此：

- 它能安装为 iPhone 构建的 `.ipa`，不限于模拟器构建。
- 它的行为像一部手机，而不是开发沙盒。
- 不需要 Xcode，也不需要改 SIP。

代价是：App Store 应用是加密的，不能运行。日常开发应用，模拟器仍是更好的工具。

## 和 vphone-cli 的区别

[vphone-cli](https://github.com/Lakr233/vphone-cli) 虚拟化整部 iPhone：它通过
Virtualization.framework 私有的研究用虚拟机支持启动苹果自己的 iOS 内核，所以需要放宽 SIP 和
AMFI。Carryseed 不运行 iOS 内核，而是用净室内核层运行 iOS 的用户态，放在通过公开的
Hypervisor 框架 API 启动的 Linux 虚拟机里。所以它是签名、公证过的普通应用，Mac 的保护机制都保持开启。

代价是：vphone-cli 有苹果真正的内核，而 Carryseed 重新实现了这一层，还没覆盖到的部分就缺失。

## 快速开始

需要一台 macOS 27 或更高版本的 Apple Silicon Mac（建议 16 GB 内存）和约 40 GB 可用磁盘空间。
**不需要关闭 SIP**（系统完整性保护），不需要内核扩展，也不需要管理员密码：Carryseed 是普通应用，
通过苹果自己的 Hypervisor 框架在虚拟机里运行 iOS。

**1. 安装 Carryseed**：用 [Homebrew](https://brew.sh/) 安装，或从
[最新版本](https://github.com/everettjf/carryseed/releases/latest) 下载后拖进“应用程序”。
应用已签名并经过公证，有新版本时会提示你。

```sh
brew install --cask everettjf/tap/carryseed
```

**2. 打开 Carryseed。** 首次启动会从苹果服务器下载固件（约 11 GB）并设置 iOS，需要几分钟；
之后启动只要几秒。

![首次运行：从苹果下载固件，用 fwprep 准备，启动到主屏幕](site/static/diagrams/first-run.svg)

[使用指南](docs/user-guide.md)（英文）讲解了每一步、操作方式、安装应用以及出问题时怎么办。
想自己构建应用（只有构建时需要 Docker），见 [docs/vm.md](docs/vm.md)。

如果 Carryseed 对你有用，请在 GitHub 上 ⭐ [点个 Star](https://github.com/everettjf/carryseed)：
这能帮助更多人发现这个项目。

## 路线图

| 版本 | 目标 |
| --- | --- |
| 0.1.x | 首个公开版本：iOS 在 Mac 上启动，自带应用可用，能安装自己的 `.ipa`，带壁纸和完整外观 |
| 0.2.x | Mac 的 GPU：iOS 用 Mac GPU 上的 Metal 和 OpenGL ES 绘制，视频走 Mac 的 VideoToolbox，macOS 27 上一个 libkrun 虚拟机；更好的应用安装（带进度的队列、已安装应用列表，可卸载和更新），以及正常的 iOS 关机 |
| 0.3.x | Metal 直通 Metal：iOS 的 Metal 直接跑在 Mac 的 Metal 上，中间不再经过 Vulkan，应用打开快约四分之一、CPU 占用更低；Safari 视频能播放，相机录像能保存 |
| **0.4** | **软件包和插件**（当前），rootless 方式，默认关闭：Sileo 包管理器和 Procursus 软件包（打开时从各自项目下载），插件注入 SpringBoard 和应用，并有安全模式指出导致崩溃的插件 |
| 以后 | roothide 方式的插件（每个应用自行选择加载，未加载的应用看到的是原版 iOS）；ARM Linux 和 Windows |

详情见 [PLAN.md](PLAN.md) 第 8 节。

## 工作原理

iPhone 和 Apple Silicon Mac 都是 arm64 架构，所以只需要替换内核：

![Carryseed 的工作原理](site/static/diagrams/architecture.svg)

- **`ikernel` 扮演 XNU。** iOS 的每个系统调用都通过 Linux `seccomp` 拦截，由 `ikernel` 回答
  （BSD 调用、Mach IPC、IOKit 等）。
- **真实的进程。** 每个 iOS 进程都是虚拟机里的一个 Linux 进程，通过共享内存共享内核状态。
- **Mac GPU 上的 Metal。** iOS 的 Metal 驱动把工作交给 `ikernel`，再经 vsock 传给 Mac 上的
  `gpu-host`。`gpu-host` 在 Mac 自己的 Metal 上执行这些调用，中间不做翻译，并把画面直接画进
  应用窗口。OpenGL ES 跑在 Metal 之上，视频走 Mac 的 VideoToolbox。
- **描述硬件，而不是模拟硬件。** 显示、触摸、按键、扬声器和电池都以 iOS 自己的设备形式呈现，
  通过本地链路连接到 Mac。
- **rootless 的软件包和插件（0.4）。** 打开后，Carryseed 从各自项目下载 Procursus bootstrap 和
  Sileo，解压到数据盘的 `/var/jb`；Sileo 用 apt 安装软件包，ElleKit 把插件加载进 SpringBoard
  和应用。`ikernel` 提供 dpkg 需要的支持（`#!` 脚本、软件包路径）；整个过程不涉及越狱。
- **一个小虚拟机。** 应用的 `krun-vm` 用 libkrun 在苹果的 Hypervisor 框架上启动 Linux 虚拟机；
  它的内存是 `gpu-host` 也能映射的共享内存，网络经过 gvproxy。

![一次系统调用：svc #0x80 被 seccomp 拦截，由 ikernel 回答，结果写回寄存器](site/static/diagrams/system-call.svg)

细节见 [docs/architecture.md](docs/architecture.md)（iDroid 的文档，Carryseed 共用）和
[docs/mac-gpu.md](docs/mac-gpu.md)（Mac 上的虚拟机和 GPU 路径）。

## 文档

文档以英文编写，也发布在网站 [carryseed.com/docs](https://carryseed.com/docs/) 上。

| 文档 | 内容 |
| --- | --- |
| [docs/user-guide.md](docs/user-guide.md) | 安装和使用 Carryseed |
| [docs/packages.md](docs/packages.md) | 软件包和插件：Sileo、Procursus 和 ElleKit（0.4） |
| [docs/how-it-works.md](docs/how-it-works.md) | Carryseed 运行 iOS 的原理 |
| [docs/mac-architecture.md](docs/mac-architecture.md) | Mac 上和虚拟机里的各个部件及其连接 |
| [docs/vm.md](docs/vm.md) | 自己构建 Carryseed.app |
| [docs/mac-gpu.md](docs/mac-gpu.md) | Mac 上的虚拟机和 GPU 路径 |
| [PLAN.md](PLAN.md) | Carryseed 在 Mac 上的设计、测量、里程碑和路线图（中文） |
| [tools/mac-panel/README.md](tools/mac-panel/README.md) | Mac 应用：构建、操作、电池设置 |
| [docs/building.md](docs/building.md) | 从源码构建和主机端固件准备 |
| [docs/development.md](docs/development.md) | 测试、`ikernel` 选项、面板和音频工具、调试 |
| [docs/architecture.md](docs/architecture.md) | 系统内部和主机链路 |
| [KNOWN-ISSUES.md](KNOWN-ISSUES.md) | 已知问题 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 许可规则、DCO 签署和净室政策 |

## 法律声明

Carryseed 是独立项目，与苹果、谷歌或 iDroid 项目没有关联，也未获其认可。iOS、iPhone 和 Mac
是 Apple Inc. 的商标。

本仓库不包含任何固件，也不包含苹果的代码。详细说明见英文版 [README.md](README.md#legal)。

## 许可证

Copyright (C) 2026 the iDroid authors and the Carryseed contributors.

Carryseed 是自由软件，你可以按照自由软件基金会发布的 GNU 通用公共许可证第 3 版或（由你选择）
任何更高版本的条款再分发和/或修改它（[LICENSE](LICENSE)）。它不提供任何担保。各源文件第一行
注明了自己的许可证（`SPDX-License-Identifier`）。仓库中他人的作品保留各自的许可证，详见英文版
[README.md](README.md#license)。

按照 iDroid 许可证依 GPL 第 7(e) 条提出的要求，Carryseed 不把 "iDroid" 名称或其图标用作自己的
名称或图标（[TRADEMARKS.md](TRADEMARKS.md)）；这里出现这个名字只为说明 Carryseed 的来源。
