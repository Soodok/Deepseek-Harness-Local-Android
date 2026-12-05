# 安卓跑安卓：商业与开源方案技术调研（2026-12-05）

> 用途：给后续 AI / 工程师作为"Android-in-Android"技术底图。**所有结论标注证据等级**：A=官方文档或源码/实测，B=公开技术文章（可信但未复核代码），C=仅厂商宣传或社区传闻，未验证。

## 0. 一句话结论

安卓里跑安卓有四条互不相同的技术路线，**只有第一条（容器共享内核）最省性能、但被原厂内核否决；第三条（用户态内核）性能接近原生、是商业产品的护城河；第二条（全机模拟）兼容性最好、但慢一个数量级；第四条（应用级虚拟化）不是"跑安卓"，是"在宿主里跑别的 App"。**

| 路线 | 代表 | 性能 | 需要 root | 能跑完整 Android | 我们的实测/证据 |
|---|---|---|---|---|---|
| ① 容器共享内核 | redroid / Waydroid / Droidspaces | 原生 | 否（但需内核特性） | 是（若内核支持） | **实测否决**：原厂 GKI 内核无 `CONFIG_PID_NS`/`USER_NS`，`unshare -p` 与 `unshare -Urp` 在真机与模拟器上都返回 `Invalid argument`（A） |
| ② 全机模拟 | QEMU TCG + LineageOS virt 镜像 | 慢 5–20× | 否 | 是 | Linux guest 已跑通（18 s 到可执行命令）；Android guest 待测（B/A） |
| ③ 用户态内核 / libos | 光速虚拟机、VMOS、Appine | 接近原生 | 否 | 是（商业成品） | 光速官方称"用户态空间无需特殊权限实现完整安卓内核与 HAL"（B）；Appine 有完整内核决策文档（A） |
| ④ 应用级虚拟化（双开） | VirtualApp、BlackBox | 原生 | 否 | 否（跑单个 App） | 开源、文档充分（B） |
| ⑤ 特权硬件虚拟化 | AVF / microdroid、Cuttlefish | 接近原生 | 是（或系统签名） | 是 | 真机 Gunyah 由厂商服务占用，第三方进程 `No such device`（A，已实测） |

## 1. 路线①：容器共享内核（redroid / Waydroid / Droidspaces）

**机制**：guest 的 Android 用户态直接跑在宿主内核上，靠 namespace 隔离，无指令翻译。redroid 用 Docker 起 Android 镜像；Waydroid 用 LXC + binder 直通。

**硬前提**（缺一不可）：
- `CONFIG_ANDROID_BINDER_IPC` / `binderfs`（原厂内核通常有）
- `CONFIG_PID_NS`、`CONFIG_USER_NS`（**原厂 GKI 默认关闭**）
- `CONFIG_OVERLAY_FS`（多数有），且 `/data` 需支持 overlay 或改用 `/dev` 的 ext4 镜像

**实测记录（2026-12-05，OnePlus PLZ110 / Android 16 / 内核 6.12-android16；Pixel 模拟器 Android 16 / 内核 6.6-android15）**：
- `unshare -p` → `Invalid argument`；`unshare -Urp` → `Invalid argument`（两台设备一致）
- `binderfs` 支持正常：`/proc/filesystems` 有 `binder`，`mount -t binder binder <dir>` 可新建实例并生成 `binder` 设备节点（A）
- overlay 挂载在 `/data`（f2fs）上失败（A）

**结论**：不改内核的情况下，这条路在所有原厂安卓上不成立。Droidspaces（GPL-3.0，3182★）走的是"给内核打 LKM 补丁补 namespace"的路线，需要 root + 机型适配，**不适合作为通用产品**（A/B）。

## 2. 路线②：全机模拟（QEMU TCG）

**机制**：QEMU 模拟整台机器。arm64 宿主跑 arm64 guest 时**仍要过 TCG 翻译**（TCG 没有直通模式），所以"同 ISA 就不慢"是误解。

**可用的 Android 镜像**：`jqssun/android-lineage-qemu`（LineageOS 24，`-machine virt` + AAVMF + virtio，2026-11-29 版本，arm64 UTM 包 1071 MB，boot 47 MB / OTA 976 MB）。官方 AOSP 模拟器镜像需要 `ranchu` 机器类型（AOSP 明确表示未合入上游 QEMU）。

**已知数据**：Cuttlefish ARM64 在 TCG 下到 `boot_completed` 约 20–40 分钟（B）。
**我方实测**：同一套 dshgui + QEMU 10.0.0 在真机上跑 Alpine arm64 guest，**18 秒**到可执行命令，`vm-exec` 文本回读稳定（A）。Android guest 尚未实测。

**关键坑（真机验证）**：`-M virt` 必须显式；串口是 **ttyAMA0** 不是 ttyS0；`rootfstype=ext4` 不能省（否则掉进 initramfs 假成功）；`-vga` 仅 x86。

## 3. 路线③：用户态内核 / libos（商业护城河）

**光速虚拟机**（阿里云开发者社区文章《安卓实现安卓-光速虚拟机技术内幕》，2020-07-16）原文：
> "光速虚拟机是基于安卓系统和 ARM 处理器架构实现的一套虚拟化技术，在安卓系统的用户态空间无需特殊权限实现了一套完整的安卓内核和硬件抽象层，能够在安卓 APP 内部运行另外一个安卓系统，虚拟机内部的 APP 和游戏运行性能能够接近真机的运行性能和兼容性。光速虚拟机也可以认为是一种安卓系统上的库操作系统（libos）。"

**技术要点（据其公开描述与同类实现推断）**：
- 用户态内核：进程/线程/内存/文件/信号/syscall 语义由库实现；
- 用户态 HAL：把图形、音频、输入等硬件抽象层用软件实现（GPU 走 VirGL/软件光栅或直通式命令翻译）；
- 用户态 binder：自己实现 binder 协议与驱动语义（**Android 服务模型的核心**）；
- 改动过的 Android 系统镜像（system/vendor）随 App 分发。

**VMOS（虚拟大师）**：官方长期宣传"安卓虚拟手机"，社区资料称其使用自研虚拟化引擎（Ylinker 等说法）；**未取得可复核的官方技术文档（C）**。

**Appine**（mthli/appine，AGPL-3.0，304★，2026-12-05 仍在更新）：把"用户态内核"做成了 Linux 终端产品，仓库 `.agents/decisions/kernel/` 下有 aio/cgroup/exec/mmu/mount/fuse/ipc/loop 等完整决策文档（A）。**注意 AGPL，代码不可并入闭源产品。**

**Podroid**（ExTV/Podroid，GPL-2.0，3968★）：真 VM 路线，三后端 QEMU / AVF / **UML 实验后端**（把 Linux 内核当普通进程跑，CI 用 NDK 编 arm64 UML 内核，4K/16K 页两变体，并发布 GPL 源码 tarball）（A）。它是"Linux guest"，不是 Android guest。

## 4. 路线④：应用级虚拟化（双开沙箱，不是跑安卓）

**VirtualApp**（asLody/VirtualApp，11152★，2026-12-01 仍更新，GitHub 未识别到 SPDX 许可 → 商用需自行确认授权）：
- 把 guest APK 加载进宿主进程，伪造 `Context`、`ClassLoader`、`PackageManager` 的视图；
- hook `ActivityThread` / AMS / PMS 的调用，让 guest 的 Activity/Service 在宿主进程里"看起来正常"；
- **Binder 重定向**：拦截 `ioctl(BINDER_WRITE_READ)`，把 guest 对系统服务的调用改写成"宿主代理对象"调用，从而让 guest 拿到的是被包装过的系统服务；
- 数据目录、权限、组件声明全部重定向到沙箱内。
证据等级：B（公开技术文章与源码目录结构广泛一致；未逐行复核）。

**BlackBox**（FBlackBox/BlackBox，2642★，2024 停更，未识别许可）：同类思路的 Java hook 框架，主打免安装/多开；**比 VirtualApp 更轻，但 Android 高版本适配弱**（B）。

**对我们的意义**：这类方案证明"在同一个内核、同一个进程模型里伪造一整套 Android 视图"是可行的——**但它跑的是单个 App，不是 Android 系统**，撑不起 zygote/system_server 那一层。

## 5. 关键技术点拆解（做"翻译层"要补的东西）

同 ISA 不需要翻译指令；需要伪造/实现的是**内核服务**：

| 缺失项 | Android 依赖它的地方 | 用户态怎么补 | 难度 |
|---|---|---|---|
| **属性服务**（`/dev/__properties__`） | ART 读 `ro.product.cpu.abilist64` 就崩（实测原文：`Unable to determine ABI list from property ro.product.cpu.abilist64`） | 自建 property_service：共享内存区 + socket，按 AOSP init 的 property 逻辑抽出来 | 中（1–2 天 POC） |
| **PID 1** | `init` 必须 getpid()==1，否则 abort（实测 rc=6） | ptrace 只拦截被跟踪进程的 pid 类 syscall；或改 AOSP init 去掉 PID1 假设 | 中高（1–2 周） |
| **binder** | 所有系统服务 | 容器内 `binderfs` 可新建实例（**已实测成功**），再自起 servicemanager | 中 |
| **cgroup / uevent** | init 服务树、热插拔 | cgroup2 可用；uevent 需假实现 | 中 |
| **SELinux** | 标签/策略 | 测试期 `setenforce 0`；产品化需自建策略集 | 高 |
| **图形 / HAL** | SurfaceFlinger、GPU | 软件渲染 or 虚拟 GPU（VirGL 类） | 高（商业护城河） |

**我方在模拟器上的实测链路（2026-12-05）**：
1. `mount --rbind /system`、`/apex` → chroot 里 `/system/bin/sh` 与 `toybox` 可执行（**普通 bind 不够，子挂载会漏**）；
2. 容器内 `mount -t binder binder ...` 成功，生成 `crw------- binder` 设备节点；
3. 起 `servicemanager` → **SIGABRT**（缺属性区）；
4. `app_process` → 崩在属性读取；
5. `init` → abort（PID 1）；
6. `unshare -p` → `Invalid argument`（内核无 PID_NS）。

## 6. 若要做，最小可行路径（POC 步骤）

1. **属性服务 POC**（1–2 天）：抽出 AOSP init 的 property 初始化，做成独立进程 + 共享内存文件，让 `app_process` 能读到 ABI 属性不崩。
2. **servicemanager POC**（1 天）：容器内 binderfs + 自起 servicemanager，`service list` 能看到 `manager`。
3. **一个真实 binder service**（2–3 天）：写一个最小 AIDL 服务并注册，完成一次跨进程调用。
4. **init 改造**（1–2 周）：去掉 PID1 假设，或 ptrace 假 PID。
5. **zygote/system_server**（数月）：到这一步才是"完整 Android"，兼容性风险最高。

## 7. 许可与法律边界

- **VirtualApp / BlackBox**：GitHub 未识别 SPDX 许可，商用必须自行取得授权（VirtualApp 官方有商业版）——**不要直接抄代码**。
- **Podroid**：GPL-2.0，可参考其 UML 构建方式；作为独立进程分发并随包提供源码是通用合规做法。
- **Appine**：AGPL-3.0，**不可并入闭源产品**（网络服务条款也会传染）。
- **Droidspaces**：GPL-3.0，LKM 补丁方式，需 root。
- **光速 / VMOS / X8**：闭源商业产品，**只能作为可行性与体验参照**，不要逆向其二进制分发。

## 8. 参考来源

- 光速虚拟机技术内幕（阿里云开发者社区，2020-07-16）：https://developer.aliyun.com/article/767940
- VirtualApp：https://github.com/asLody/VirtualApp
- BlackBox：https://github.com/FBlackBox/BlackBox
- Podroid：https://github.com/ExTV/Podroid
- Appine：https://github.com/mthli/appine
- Droidspaces：https://github.com/ravindu644/droidspaces-oss
- LineageOS QEMU 镜像：https://github.com/jqssun/android-lineage-qemu
- 本项目实测记录：dsh-android/AI_CONTEXT.md（2026-12-05 事故与实验段）、dsh-linux-runtime/docs/benchmark.md §19

## 9. POC 进展（2026-12-05，模拟器 emulator-5554 / Android 16 x86_64）

目标：验证「共享内核容器里能不能跑起 Android 用户态」，并且**最终要在无 root 条件下走我们自己的 loader**。

### 9.1 已达成

| 步骤 | 结果 | 关键动作 |
|---|---|---|
| chroot 里执行 Android 二进制 | ✅ | `mount --rbind /system`、`/apex`（**普通 bind 会漏子挂载**，`/system/bin/bootstrap` 与 `/apex/*` 都是独立挂载） |
| 读到系统属性 | ✅ `getprop ro.product.cpu.abilist64` → `x86_64,arm64-v8a` | 把宿主 `/dev/__properties__` **rbind** 进容器的私有 /dev |
| **ART 启动** | ✅ `app_process --help` 正常打印 usage（不再因属性缺失崩溃） | 同上去属性区 + 绑定 `/data`（dalvik-cache 目录要存在） |
| 容器内自建 binder 设备 | ✅ `mount -t binder binder <dir>` 生成 `crw------- 508,N binder` | binderfs 可用 |

### 9.2 未通

- `servicemanager` 起不来：能打开 `/dev/binder`（之前报 `Error: 2` 可用符号链接修掉），但随后 **SIGABRT**；
- `init` 仍 abort：必须是 PID 1，内核无 `CONFIG_PID_NS`；
- 需要确认 binderfs 新建设备的 context-manager 语义（是否要求特定 SELinux 标签 / 是否被 GKI 限制）。

### 9.3 无 root 路线（对产品更关键）

- 自有 loader（`dsh_alpine`，见 `dsh-linux-runtime/src/dsh_alpine.c`）支持 `-m guest:host` 路径映射 + `<rootfs> <interp> <guest>`，本质是**无 root 的 chroot 语义**（syscall 虚拟化）。
- 已从 APK `lib/x86_64/libdsh_alpine.so`（65,464 B）取出 x86_64 loader，准备以 uid 2000（shell）跑：
  ```
  ./loader -m /system:/system -m /apex:/apex -m /dev:/dev <rootfs> /system/bin/bootstrap/linker64 /system/bin/toybox uname -a
  ```
- 判据：能跑通则证明「Android 用户态可跑在自有容器里、不需要 root」；随后再补 `/dev/__properties__` 的文件化实现与 binder 方案。

### 9.4 无 root 下的 binder 是唯一硬点

- root：binderfs 已验证可建；
- 无 root：打不开宿主 /dev/binder（权限 + SELinux），只能
  （a）userspace binder 代理（Unix socket 转发，工作量最大但最通用），或
  （b）借道一个已有 binder 访问权的宿主服务（需要额外进程与权限模型）。
  这是后面最需要设计取舍的一处。

## 10. 用户态 binder 代理（自写，2026-12-05）

背景：路线①（容器共享内核）在原厂内核上被否决，但「Android 服务模型」的核心是 binder；
把它搬到用户态后，**不需要内核 binder 权限、也不需要 root**。本仓库 `dsh-linux-runtime/src/usbinder/`
是这条路的第一个可用原型。

### 10.1 已验证（真机 PLZ110 / Android 16 / arm64 / uid 2000 非 root）

| 里程碑 | 证据 |
|---|---|
| 单次事务闭环 | `client hello-usbinder` → `pong:hello-usbinder`（`BC_TRANSACTION`→`BR_REPLY`） |
| 透明拦截 | `LD_PRELOAD=libbinder_shim.so ./client_ioctl` → `binder protocol version = 8`、`cmd=0x80407203`（`BR_REPLY`） |
| 服务注册表 + 双进程 | server 注册 `demo.echo` 得 handle 1；client `GET_SERVICE`→事务→`reply=echo:hello-service` |

### 10.2 与内核 binder 的语义差异（必须改的地方）

- `binder_transaction_data.data.ptr.buffer` 是**裸指针**，跨进程无意义 → 本实现改成「相对本帧的偏移」；
- `write_size` 必须包含 parcel（否则对端收不到数据）；
- `mmap(binder fd)` 由代理返回匿名映射。

### 10.3 已知坑

- shim 里不能用 `dlsym(RTLD_NEXT)`：dlsym 自身会触发 ioctl/mmap，preload 递归会死锁（表现为静默无输出）→ 全部走 `syscall()`；
- `pkill -f <关键字>` 会匹配到自己所在的 shell 命令行而自杀（本项目已两次踩到）→ 用 `pkill -x <名>`。

### 10.4 未完成

- loader 侧自动注入（`DSH_BINDER_SHIM` → bionic 直通时自动加 `LD_PRELOAD`）源码已加，**未端到端验证**：需要完整的容器 rootfs，临时拼的 rootfs 下 loader 直接 SIGSEGV（无 shim 时同样崩，故与注入无关）；
- servicemanager 兼容（`LIST_SERVICES` 等命令与 parcel 布局）尚未实现。

---

**给接手的 AI 的话**：路线①在原厂内核上已被实测否决，不要再花时间试 redroid/Waydroid；路线③是唯一能"原生速度跑完整 Android"的非特权路径，但它是产品级工程量；如果目标只是"AI 能调试 Android 应用"，路线②（TCG）现在就能给，慢但真实。**不要在没有 PID namespace 的内核上假设容器能起 Android。**
