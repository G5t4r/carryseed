# iDroidMac：在 Apple Silicon macOS 上运行 iDroid（ikernel）落地方案

本文所有路径均相对本仓库根目录。本仓库当前没有 `build/` 和 `work/`：构建产物和固件都需要在本方案内生成或下载。

## 1. 架构选型

### 1.1 为什么不把 `ikernel` 移植成原生 macOS 进程

`ikernel` 是静态 arm64 Linux 二进制。移植为 macOS 用户态进程有三个硬阻塞：

1. **虚拟地址空间冲突**：guest 需要的地址区间和 commpage 地址，在 macOS 进程里已被宿主自己的 shared cache、主程序和真 commpage 占用。
2. **代码签名与 W^X**：不关 SIP/AMFI 时，`fwprep` 改写过的 shared cache 不能以可执行方式文件映射；改用匿名 JIT 内存则各 daemon 无法共享物理页。
3. **`svc #0x80` 同号**：macOS 没有 `seccomp`，这条指令本身就是宿主的系统调用，漏拦一条就直接穿透到宿主 XNU。

### 1.2 选定方案：arm64 Linux VM + 仓库现有 Docker 路线

仓库已官方支持在 Apple Silicon Mac 的 Docker VM 里运行（[Dockerfile](Dockerfile)、[docker-compose.yml](docker-compose.yml)、[docker/entrypoint.sh](docker/entrypoint.sh)，README "Running in Docker"）。本方案直接以它为底座：

- **构建**：镜像内用 gcc 原生编 `ikernel`、用 Go 编 `fwprep`，不需要 NDK。
- **固件**：入口脚本自动下载所需 IPSW 成员，或使用放进数据卷的本地 IPSW，然后跑 `fwprep install`。
- **存储**：rootfs 位于 named volume（VM 内 ext4），不经过 virtiofs，大小写、链接和 socket 语义都正确。
- **前后端解耦**：面板链路 `27042`、音频链路 `27043` 是 TCP，compose 已映射到宿主 `127.0.0.1`；另有 `8080` 网页交互面板。

本方案真正的新增工作只有两项：macOS 原生客户端 `mac-panel`（Phase 1），以及 GPU 加速的可行性调研（Phase 2）。

```text
┌──────────────────────────────────────────────────────────────────────┐
│ macOS 宿主 (Apple Silicon)                                            │
│   浏览器  http://127.0.0.1:8080      网页面板（已有）                   │
│   tools/panel.py                     截屏/触控/按键冒烟（已有）          │
│   tools/mac-panel（新增）             AppKit 窗口 + 音频播放             │
│        ├── 127.0.0.1:27042  面板链路（kernel/hostlink.h）              │
│        └── 127.0.0.1:27043  音频链路                                   │
├──────────────────────────────────────────────────────────────────────┤
│ Docker VM (arm64 Linux, Virtualization.framework)                     │
│   容器 idroid：entrypoint.sh → fwprep install → ikernel /sbin/launchd  │
│   卷 idroid-data:/data   firmware/ 与 root/（VM 内 ext4）              │
└──────────────────────────────────────────────────────────────────────┘
```

---

## 2. 前置条件

| 项 | 现状 | 动作 |
| --- | --- | --- |
| 容器运行时 | 本机未安装 `docker` | 安装 OrbStack、Colima 或 Docker Desktop 之一；给 VM 至少 8 GB 内存（建议 12 GB）、6 核、约 40 GB 磁盘（保留固件时更多） |
| 固件 | 本仓库无 `work/fw` | `iPhone14,7` 与 `Watch7,1` 首次启动自动下载（约 11 GB，可续传）；也可把 `*.ipsw` 放进数据卷的 `firmware/` |
| Guest 组件 | 本仓库无 `build/guest-*` | 需要 Xcode 与 iOS SDK，在 macOS 上构建（见 Step 3） |
| 内核能力 | 未实测 | Docker VM 内核需 5.13+；PAuth 是否暴露由 `fwprep` 读 `AT_HWCAP` 自动适配，无需手动加 `-nopauth` |

设备选择：先用默认的 `iPhone14,7` 打通，它是仓库的主要目标且固件可自动下载。`iPad14,1` 属实验性，`docker/fetch-firmware.py` 不带它的下载条目，需要自备 IPSW，放到打通之后再试。

---

## 3. Phase 1：CPU 渲染闭环

### Step 1：构建镜像并首启

```sh
docker compose up --build
```

- compose 已设置 `seccomp=unconfined`、`IDROID_PANEL_BIND=0.0.0.0`（否则面板只绑容器内回环，端口映射不通）和三个端口映射。
- 首次启动依次是：下载固件、`fwprep install`、首启迁移 49 个系统 App（数分钟）。之后的启动不到一分钟。
- 额外的 `ikernel` 参数经 `IDROID_ARGS` 传入，例如排障时用 `--log trap,missing --only SpringBoard`。

**PAuth 分支**：若 VM 不暴露 PAuth，`fwprep` 自动走 `-nopauth` 重写，功能不变、启动略慢。只有启动失败时才需要跑 `spikes/p0probe.c` 排查。

### Step 2：冒烟验证

```sh
tools/panel.py shot boot.png
```

```sh
tools/panel.py swipe 0.5 0.98 0.5 0.3 shot home.png
```

再用浏览器打开 `http://127.0.0.1:8080`，确认网页面板能看到画面并响应点击。

### Step 3：Guest 组件（联网、声音、IPA 安装）

在 macOS 上构建：

```sh
scripts/build-dns.sh
```

```sh
scripts/build-audio.sh
```

```sh
scripts/build-installer.sh
```

然后取消 [docker-compose.yml](docker-compose.yml) 里三行可选挂载的注释并重启容器。入口脚本会把它们拷进 root 并执行 `fwprep job -root` 刷新 launchd 的 job 缓存（本固件的 `launchd` 只读该缓存）。

- **DNS**：Network.framework 的解析桥。网卡与默认路由由 `kernel/bsd_if.cpp` 从 Linux 的 `getifaddrs()` 取得。
- **Audio**：系统混音经 `/dev/idroid-audio` 输出到 `27043`。
- **Installer**：安装未加密的 `.ipa`，可选。

验收：Safari 能打开网页；`tools/panel.py listen` 能收到 PCM。

### Step 4：macOS 原生客户端 `tools/mac-panel`

网页面板走 MJPEG 且没有声音，适合验证；`mac-panel` 提供低延迟画面、正确的滑动惯性和音频。先完成 Step 1–3，再评估网页面板的差距后动手。

实现形式：单文件 Swift（AppKit + AVAudioEngine），零第三方依赖，`swiftc` 直接编译；文件首行加 `SPDX-License-Identifier: GPL-3.0-or-later`。

**协议**（以 [kernel/hostlink.h](kernel/hostlink.h) 为准，全部小端）：

服务端到客户端，16 字节头：

| Magic | 头部字段 | 后续 | 处理 |
| --- | --- | --- | --- |
| `IDFB` | `u32 w, u32 h, u32 seq` | `w*h*4` 字节 RGBA | 更新图层 |
| `IDPW` | `u32 on, u32 refresh_hz, u32 0` | 无 | `on=0` 黑屏；刷新率用于驱动窗口刷新 |
| `IDSR` | `u32 sensor, u32 us, u32 0` | 无 | 桌面端忽略 |

客户端到服务端，每条 20 字节：

| Magic | 字段 | 用途 |
| --- | --- | --- |
| `IDTM` | `u64 monotonic_ns, u64 0` | 紧接在触控前发送；必须用单调时钟，否则滑动速度和惯性不对 |
| `IDTC` | `u32 finger, u32 phase(0/1/2/3), f32 x, f32 y` | 归一化 0..1 触控，原点左上 |
| `IDKY` | `u32 page, u32 usage, u32 down, u32 0` | Home / 电源 / 音量键 |
| `IDPT` | `u32 buttons, u32 flags, f32 x, f32 y` | 指针事件，iPad 上可用 |
| `IDCR` | `f32 dy, f32 dx, u32 0, u32 0` | 滚轮 / 表冠 |
| `IDNP` | `u32 1`，其余为 0 | 不接收 GPU 宿主自己显示的帧（仅 Phase 2 用） |

音频（`27043`）：16 字节头 `IDAU, u32 rate, u32 channels, u32 bits`，随后是交错 PCM。服务端对跟不上的客户端丢整个 IO 周期，所以客户端要有小的抖动缓冲。

**设计要点**：

- CPU 路径上限 30 FPS（`kMaxFps`）。iPhone 帧约 4.5 MB，iPad 帧约 13.5 MB；先实测端口转发的吞吐，窗口不可见或最小化时断开面板连接。
- 首启迁移期间不要连接面板，进度条每帧都会走链路并拖慢迁移。
- 快捷键：`Cmd+H` Home、`Cmd+L` 电源、`Cmd+↑/↓` 音量；左键拖动为单指触控；滚轮发 `IDCR`。
- 两个端口都以 1 秒间隔自动重连，等待期间窗口显示状态。

---

## 4. Phase 2：GPU 加速（待调研，未立项）

现有 GPU 链路（[gpu/README.md](gpu/README.md)）假设 `ikernel` 与 `gpu-host` 在同一台机器的同一个内核下：

- 两者经 Unix socket 通信，`gpu-host` 用 `SCM_RIGHTS` 传文件描述符；
- `ikernel` 把宿主授予的 region 以 `MAP_SHARED` 映射进 guest 进程（`kernel/gpu.cpp`）。

vsock 和 TCP 既传不了文件描述符，也共享不了页，所以把 `--gpu` 扩展成网络地址并不能跨 VM 边界工作。立项前先用一个 spike 回答三个问题：

1. **上游宿主端**：`reims-vgpu` 是"为 macOS guest 做的半虚拟 Metal 设备"。它的宿主端是否有可在 macOS 上直接使用的 Metal 后端，需要拉取源码（`scripts/gpu-sources.sh`）确认。
2. **内存共享怎么过 VM 边界**，候选：
   - region 改为跨 VM 拷贝：实现简单，失去零拷贝，性能待测；
   - 在 VM 内沿用现有 Vulkan 路线：需要 VM 提供 Vulkan（virtio-gpu Venus），Virtualization.framework 不提供，要换 hypervisor；
   - 宿主与 VM 之间的共享内存设备：依赖 hypervisor 能力，待查。
3. **是否值得去掉 Linux**：用 Hypervisor.framework 让 `ikernel` 成为 macOS 进程，guest 代码跑在不带操作系统的裸 VM 里，`svc` 陷入后由 `ikernel` 应答。这样 1.1 的三个阻塞都不存在，GPU 内存可以直接映射给 guest；代价是重写 `ikernel` 的宿主层（陷入、进程与线程、内存管理、文件系统语义），工作量远大于以上各项，只评估不承诺。

在此之前，`Watch7,1` 的表盘（依赖 Metal）和重度 3D 应用不在范围内。

---

## 5. 排障速查

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 首启很慢 | 新 Data 卷迁移 49 个系统 App | 正常；期间不要连接面板客户端 |
| 启动慢或某进程无响应 | daemon 死锁或反复崩溃 | 查日志里的 watchdog（10/60/240/300 秒）；对卡住的宿主 PID 发 `kill -30` 导出 guest 线程栈 |
| 看不到 guest 日志 | 默认不转发 guest `stderr` 与 `os_log` | `IDROID_ARGS="--log trap --only 进程名 --guest-env OS_ACTIVITY_DT_MODE=1"` |
| 宿主连不上 `27042` | 面板只绑了容器内回环 | 确认 `IDROID_PANEL_BIND=0.0.0.0`（compose 已设） |
| SpringBoard 偶发重启（CPU 渲染） | Core Animation 异步图层路径的时序问题 | `IDROID_ARGS="--guest-env CA_DISABLE_ASYNCHRONOUS=1"`，Android App 同样这么做 |
| iPad 每 100 秒重启 SpringBoard | 缺背光驱动 | 用 `IDROID_DEVICE=iPad14,1` 让 `fwprep install` 生成 iPad 自己的 registry，不要套用手机设备树 |

---

## 6. 里程碑

- [ ] **M1 首启**：装好容器运行时，`docker compose up --build` 完成固件准备并启动到主屏幕；`tools/panel.py shot` 拿到截图，网页面板可交互。
- [ ] **M2 组件**：三个 guest 组件构建并挂载；Safari 可联网，`27043` 有音频流。
- [ ] **M3 原生客户端**：`tools/mac-panel` 实现实时画面、触控、快捷键和音频播放。
- [ ] **M4 GPU 调研**：完成第 4 节的 spike，给出可行路线或明确结论为不可行。
