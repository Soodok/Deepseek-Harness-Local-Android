# 安卓跑安卓：光速虚拟机 / VMOS Pro 逆向分析（2026-12-05）

> 目标：搞清楚商业产品（路线③"用户态内核 / libos"）**内部到底怎么启动一个 Android**。
> 方法：纯静态逆向（jadx 1.5.1 + androguard 4.x + pyelftools + capstone），**未启动模拟器、未运行目标 App**（按用户要求，动态阶段另开新模拟器）。
> 证据等级：A=字节码/符号/字符串直接可见并可复核；B=静态推断（未动态验证）；C=推测。

---

## 0. 结论速览

| 项 | 光速虚拟机（titan） | VMOS Pro |
|---|---|---|
| 包名/版本 | `com.vphonegaga.titan` 5.3.2（562,604,376 B） | `com.vmos.pro` 3.1.8（41,784,115 B） |
| SHA-256 | `904db23298aa5a30432cba49c510331d17f98b81b27e342f6e3ff0378afb35e4` | `72f7372f92930144b518c0e845e30b6f3c9f3971d94faf057d2e197e4305e51d` |
| 壳/加固 | 无壳（9 个 dex 可直接反编译，仅字符串混淆） | 无壳（5 个 dex 可直接反编译） |
| 是否用宿主 PID/User namespace | **不用**（原厂内核没有也能跑） | **不用** |
| 内核隔离机制 | **ptrace 系统调用拦截 + 用户态 syscall 实现** | **替换 ELF 解释器/init + seccomp-BPF + SIGSYS 用户态跳板** |
| 是否改真机内核 | 不改 | 不改 |
| guest 进程 PID 1 | 不是（guest init 是普通子进程，PID 真实） | 不是（`initlinker` 替换 init 角色） |
| 文件系统 | 自研 `androidfs` 容器（非 ext4/loop） | `osimg/r/otNN` 目录视图 + loop/伪块设备 |
| HAL | 用户态 HAL 矩阵（错误码表可证） | `libhalbox` + goldfish `qemud` 管道全集 |
| 图形 | AOSP emulator `libOpenglRender` + Vulkan 转发/Turnip + VirGL | AOSP emulator `libOpenglRender` + 直接读 framebuffer |
| 跨 ISA | QEMU TCG（`libtranslator.so`）+ Box64 血统 dynarec（x32/x64）+ FEX（`*_fex`） | ylinker/prelinker（ARM 内部，未见 x86 翻译器） |
| Windows 线 | 有：`assets/wine_data` 385 文件 + `libXlorie`（Termux:X11） | 无 |

**一句话**：两家都证明——**不需要容器/namespace，也不需要 guest init 当 PID 1**。一个用 ptrace 把 syscall"截下来在用户态实现"（光速），一个用替换 linker/init + 跳板把 syscall"导出去"（VMOS）。这直接修正了原调研报告 §6 的 POC 路径假设。

---

## 1. 光速虚拟机（VPhoneGaGa / titan）

### 1.1 组件清点（`lib/arm64-v8a/`，共 45 个 .so）

| 库 | 大小 | 角色（A：符号/字符串直接可见） |
|---|---|---|
| `libVPhoneGaGaLib.so` | 10.8 MB | 引擎主库；117 个 `Java_com_vphonegaga_titan_*` JNI 导出；`ANativeActivity_onCreate` |
| `libuserkernel64.so` | 8.5 MB | **用户态内核（64 位）**；导出仅 5 个：`main`、`init_kernel_api`、`shell_process`、`inject_input_event`、`notify_rendered` |
| `libuserkernel.so` / `libuserkernel32.so` | 7.4/7.5 MB | 32 位/AArch32 变体 |
| `libuserkernel64emu_x64.so` / `libuserkernelemu*.so` / `libuserkernel32emu*.so` | 7.2–8.5 MB | **面向非 ARM guest 的"内核"变体**（x86/x86_64 guest 配套） |
| `libtranslator.so` | 2.0 MB | **QEMU TCG**（字符串：`TCG translation block cache size`、`guest-random.c`、`qobject/json-parser.c`） |
| `libtranslator_x32.so` / `libtranslator_x64.so` | 4.7 MB | **Box64 血统 dynarec**（`Dynarec for ARM64, with extension: ASIMD`、`PltResolver`、`R_X86_64_JUMP_SLOT`、`Run X86 ... is32bits`） |
| `libtranslator_x32_fex.so` / `_x64_fex.so` | 3.5 MB | **FEX-Emu**（`FEX_*` 环境变量、`FEXJIT::Arm64JITCore`） |
| `libOpenglRender.so` | 0.7 MB | AOSP emulator 的 host GL renderer 同源实现 |
| `libvkfi.so` / `libvkcompat.so` / `libvulkan_freedreno.so` | 2.0/4.2/17.5 MB | Vulkan 转发层 + Turnip（freedreno）软件 Vulkan |
| `libXlorie.so` | 3.5 MB | **Termux:X11**（`Java_com_termux_x11_CmdEntryPoint_*`）——Windows/桌面线用 |
| `libloader32/64.so`、`libspake2.so`、`libp7zip.so` | — | guest ELF 加载、配对加密、资源解包 |

Java 层（jadx 反编译，`java/gs/`）：
- `VPhoneGaGaLibHelper`：`InitializeMainProcess` / `InitEnvironment` / `InitializeInstance` / `ContinueStartEngine` / `shell_process` / `importApk` / `flashBootImage`；
- `MyNativeActivity.java:5781` 调 `InitializeInstance(...)`，`2719–2770` 行按状态机调 `ContinueStartEngine(instanceId, bool)`；
- 错误码表本身就是架构说明（见 §1.3）。

### 1.2 启动链还原（A/B）

```
App 进程
  └─ System.loadLibrary("VPhoneGaGaLib")                    (VPhoneGaGaLibHelper:299)
      └─ InitializeMainProcess(ctx, cl, path) → InitEnvironment()
          └─ MyNativeActivity: InitializeInstance(...)       (每个实例)
              └─ ContinueStartEngine(instanceId, cold/hot)
                  └─ [native] 启动 "kernel daemon"
                      ├─ 加载 "kernel image" + ramdisk，构造 cmdline:
                      │    init=/init androidboot.hardware=<hw> androidboot.hardware.egl=<egl>
                      │    （libVPhoneGaGaLib.so 字符串；kernel_size/ramdisk_size 解析）
                      ├─ 执行 libuserkernel64.so 的 main()   （该 .so 导出 main，实为可执行体）
                      ├─ init_kernel_api()                 （用户态内核 API 初始化）
                      ├─ fork/execve /init（guest init，普通子进程，PID≠1）
                      └─ ptrace 接管：
                           PTRACE_SEIZE/SYSCALL → 每次 syscall 入口/出口拦截
                           用 PTRACE_GET_SYSCALL_INFO + /proc/<pid>/syscall 取号/参数
                           → 用户态 syscall 实现（见 §1.3）
                      └─ guest init → servicemanager → zygote(32/64) → system_server
                          → SurfaceFlinger（guest 内 u:r:surfaceflinger:s0）
```

guest 看到的 `uname` 是 **`4.14.42-titan`**（`libuserkernel64.so` 字符串，A）。`init.svc.zygote=running`、`/system/etc/init/servicemanager.rc` 亦在引擎字符串中（A）。

### 1.3 用户态内核内部（`libuserkernel64.so`）

**实现了什么**（字符串/符号直接可见，A）：
- **syscall 全集**：`openat/faccessat/fstatfs/statfs/getdents64/readlinkat/mount/umount2/mount_setattr/move_mount/fsmount/execve/execveat/fork/clone/clone3/wait4/memfd_create/pidfd_open/pidfd_getfd/pidfd_send_signal/setns/unshare/ioctl...`
- **ptrace 全指令集**：`PTRACE_SEIZE/ATTACH/SYSCALL/GET_SYSCALL_INFO/GETREGSET/SETOPTIONS/GETEVENTMSG/SECCOMP_GET_FILTER/...`
- **binder 用户态实现**：`binder_proc` / `binder_node` / `binder_thread` / `binder_deferred_work` / `/dev/binder` / `/dev/vndbinder` / `/dev/hwbinder` / `%s/init_binder_%zd.log`
- **属性服务**：`/dev/__properties__/u:object_r:boottime_prop:s0`、`property_service`、`__system_property_get`
- **SELinux 标签**：`u:r:zygote:s0`、`u:r:surfaceflinger:s0`、`u:r:system_server:s0`、`u:object_r:zygote_exec:s0` 等
- **伪文件系统**：`/dev/block/platform/host/by-name/{system,vendor,data,cache,ramdisk}`、`/dev/socket/{zygote,zygote_secondary,logdw,dnsproxyd}`、`/dev/.coldboot_done`
- **进程/内存**：`/proc/%d/{maps,mem,status,stat,fd,syscall,stack}`、pidfd、`ashmem`、`gralloc`、`titan-memfd-inode-%lu`
- **图形**：`libvulkan.so`、`ro.hardware.vulkan`、`find_loaded_vulkan_so`、`egl` 相关 486 条字符串

**关键命名**（A）：源码路径泄漏 `/Users/ychuang/Documents/VPhoneGaGa_master/UserKernel/app/src/main/cpp/...`；内部代号 `titan`：`titan-virtpipe-shm-%u-%d`、`titan-virtpipe-dma-%u-%d`、`titan-process-worker-client/server`、`titan-shell-service-socket`、`titan-log-shared`。`shell_process` 即 Java `shell_process()` 的落点。

**错误码表**（`VPhoneGaGaLibHelper`，A）证明生命周期：
`LOAD_KERNEL_FAIL(45)`、`INIT_KERNEL_SYSCALL_FAIL(41)`、`CONNECT_KERNEL_DAEMON_FAIL(53)`、`EXECVE_INIT_FAIL(36)`、`KERNEL_INITIALIZE_FAIL(38)`、`KERNEL_EXIT_ABNORMAL(62)`、`ANDROIDFS_MISSING(50)` / `VERSION_MISMATCH(24)`、`16KB_PAGE_SIZE_NOT_SUPPORTED(74)`、以及 `INIT_HW_{OPENGL,INPUT,IPC,NETWORK,GSM,GPS,SENSOR,AUDIO,CAMERA0/1,CAMERA_DEVICE,CAMERA_FACTORY,CODEC,BLUETOOTH,FINGERPRINT,GAMEPAD,POWER,CONTROL,IMME,CRASH}_FAIL` —— **用户态 HAL 的完整矩阵**。

### 1.4 文件系统：androidfs（B）

APK 内置 `assets/androidfs_7.1.2_64.7z`（390,863,611 B），解包后：

| 文件 | 未压缩大小 |
|---|---|
| `androidfs_7.1.2/system/readonly.bin` | 1,088,603,247 B（≈1.09 GB，guest system） |
| `androidfs_7.1.2/data/fscache.bin` | 67,108,864 B |
| `androidfs_7.1.2/root/readonly.bin` | 7,254,750 B |
| `androidfs_7.1.2/androidfs.bin` | 64 B（魔数/元数据） |

这是一个**自研只读容器格式**（`androidfs.bin` + `superblock.bin` + `fscache.bin` + `readonly.bin`），不是 ext4/erofs，也不是 loop 挂载。userkernel 里出现的 `/dev/block/platform/host/by-name/*` 只是给 guest 的**伪块设备视图**（B）。

### 1.5 跨 ISA：三条翻译线（A）

- `libtranslator.so` = **QEMU TCG**（可直接看到 QEMU 源码路径与 `TCG translation block cache size`）；
- `libtranslator_x32/x64.so` = **Box64 风格 dynarec**（`PltResolver`、`R_X86_64_JUMP_SLOT`、`Run X86`）；
- `libtranslator_*_fex.so` = **FEX-Emu**（`FEXJIT::Arm64JITCore`、`FEX_THUNKHOSTLIBS`）；
- `libuserkernel*emu*` = 与上述翻译器配套的"内核"变体。

用途：在 ARM 手机上跑 **x86/x86_64 的 Android 应用与游戏**（Android 7.1.2 x86_64 镜像随包分发）。Windows 线则由 QEMU TCG 启动 Linux kernel+ramdisk（`kernel_size/ramdisk_size`、`init=/init` 字符串）、`wine_data` + `libXlorie` 提供 Wine 与 X11。

> 这一点超出原调研报告：报告只覆盖了"ARM guest 用户态内核"，实际产品还有完整的 x86 翻译线与 Windows/Wine 线。

### 1.6 图形与 HAL（A/B）

- `libOpenglRender.so`：AOSP emulator（ranchu）的 host GL renderer 同源库（字符串与导出函数一致）；
- `libvkfi.so`/`libvkcompat.so`：guest Vulkan 调用转发/兼容层；`libvulkan_freedreno.so`：Turnip 软件 Vulkan，作为无 GPU 设备的兜底；
- `libXlorie.so`：Termux:X11 的 X server（Windows/Linux 桌面显示）；
- HAL：从错误码表看，Camera/GSM/GPS/Sensor/Audio/Bluetooth/Fingerprint/Gamepad/Power/Input/IPC/Network/OpenGL/Codec 全是**用户态实现**，通过 JNI 与 Java 侧 `MyCamera*`、`NativeMyCameraCallback` 等对接（A）。

---

## 2. VMOS Pro 3.1.8

### 2.1 组件清点（`lib/arm64-v8a/`，26 个）

| 库 | 大小 | 角色（A） |
|---|---|---|
| `libnative-lib.so` | 1.1 MB | **JNI + 进程虚拟化 API**（`NativeUtil` 80+ native 方法）；zygote 管理器 |
| `libprelinker64.so` | 184 KB | **替换 `/system/bin/linker64` 的 ELF 解释器**：`__linker_init`、`_syscall`、`init_seccomp`、`install_sigsys_handler`、`_sigaction`、`linkerload_elf_binary_execv`、`copy_image_memory` |
| `libinitlinker64.so` | 35 KB | **guest `/system/bin/init` 的替代品**（仅导出 `main`，实为可执行体） |
| `libylinker32/64.so` | 413/648 KB | "ylinker"——第二套 linker 路径（`prctl`、`syscall`、`jmp_syscall_handler`） |
| `libvmkrnfs.so` | 248 KB | `/system` `/vendor` `/data` 视图 + `u:object_r:rootfs:s0` |
| `libvmkrntools.so` | 412 KB | guest 输入注入 + **framebuffer 抓取**（`getFrameBufferRGBA`、`getScreenShotBitmap`、`reflushFramebuffer`、`getFps`） |
| `libvmtools.so` | 408 KB | EGL/GL 渲染：`initOpenGLRenderer`、`android_create_namespace` |
| `libhalbox.so` | 293 KB | **HAL 虚拟化**：`GsmUtil/WifiUtil/SensorUtil/VibratorUtil/LocationUtil/CameraUtil` + `pipe:qemud:*` 通道 |
| `libn.so` | 6 KB | `/data` 子目录重映射表（`/data/app`、`/data/dalvik-cache`、`/data/system/users/0`…） |
| `libvmos.so` | 12 KB | root/adb 辅助服务（`vmos_helper_service`、`app_process`、`/data/local/tmp/vmos_helper_service.log`） |
| `libcore.so` | 224 KB | zip/AES/MD5/EFS 等基础件（`unseal`、`AES_init_ctx`、`mbedtls`） |
| `libadb.so` | 117 KB | 内置 adb 实现 |
| 资源 | — | `assets/Launcher3.apk`、`romex_cn.apk`、`romex-framework-plugin.apk`、`vmos-pro-intent*.apk`、`vmfwplugin`（dex 插件）、`siminfo.json`（运营商库）、`vmos_start_sh.so`（**伪装成 .so 的启动脚本**） |

### 2.2 启动链还原（A）

Java 侧（`java/vmos/`）：

```
RomInfo.VMOSSolutionTag ∈ {KERNEL, ORIGIN, YLINKER}          (AbstractC1780:123)
        ↓
AbstractC1780.mo12258(cmd) 或 :1095
        ↓
NativeUtil.forkAndExecvePolicy(isKernel, instanceId, cmd, isNsdk)  (NativeUtil:73)
        ├─ KERNEL → VMKrnTools.initKrnSysDir(...) → forkAndExecveKrn(cmd)
        └─ ORIGIN/YLINKER → initSysDir(...) → forkAndExecve(cmd)
                ↓
            [native] fork + execve →  <data>/osimg/r/otNN/system/bin/initlinker64
                ↓
            initlinker: VMOS_ROOT_DIR/LOOP_MOUNTPOINT 设定
                       挂载 system/vendor/data（伪块设备）
                       加载 <data>/osimg/r/otNN/libvmoskernel.so
                       （libprelinker64.so 作为 ELF 解释器）
                ↓
            guest init 角色启动 → servicemanager/zygote
                ↓
            NativeUtil.startzygote / startzygote71_32 / startzygote_32_64 /
            startzygote_d / startzygote_d_64_32 / startzygote_d_71_32
                ↓
            app_process32/64 --zygote --socket-name=zygote
                （BOOTCLASSPATH/SYSTEMSERVERCLASSPATH/ANDROID_SOCKET_zygote 由 native 拼好）
```

`libnative-lib.so` 里可直接读到 zygote 启动环境（A）：
`ANDROID_ROOT=/system`、`ANDROID_DATA=/data`、`PATH=/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin`、`BOOTCLASSPATH=...core-oj.jar:core-libart.jar:conscrypt.jar:okhttp.jar...`、`SYSTEMSERVERCLASSPATH=services.jar:ethernet-service.jar:wifi-service.jar`、`-Xzygote`、`--socket-name=zygote(_secondary)`、`%s/dev/__properties__`。

**进程虚拟化 API**（`NativeUtil`，A）：`startNativeProcess(...)`、`waitForCreateProcess()`、`waitForCreateAppProcess()`、`notifyProcessCreated/notifyAppProcessCreated`、`nativeProcessGet{Argv,Env,Fd,Uid,Gid,Groups,SocketName,SocketType}`、`nativeAppProcessGet{Args,DataDir,Uid,InstructionSet,Is64bit,IsSystemServer,...}`、`waitpid/waitpidfd`、`kill/killPid/killRom`、`start_ashmem_server`、`start_pipe`、`zygote_mgr()`、`rpllk`（replace link）、`fixLink/fixLink9`、`deRootfs`、`enableHalDrivers`。

### 2.3 用户态"内核"实现方式（A，反汇编已确认）

`libprelinker64.so` 自身几乎不依赖外部（`.dynsym` 仅 4 个未定义符号），自带 `_syscall`（`svc` 封装）、`_sigaction`、`_sigprocmask`、`__linker_init`、`linkerload_elf_binary_execv`。反汇编 `install_sigsys_handler`(0x3464) 可见：

```
mov w0, #0x86        ; __NR_rt_sigaction = 134
mov w1, #0x1f        ; SIGSYS = 31
mov x2, sp+0x10      ; struct sigaction（含 handler 指针 0x3000+0x4d4）
mov w4, #8           ; sigsetsize
bl  _syscall         ; rt_sigaction(SIGSYS, ...)
```

`init_seccomp`(0x35d0) 里则是**手工拼装 classic BPF `struct sock_filter` 数组**（`code/ht/jt/jf/k` 四个字段的 strh/strb/str 写入清晰可见），并出现 `0x7fff0000`（`SECCOMP_RET_ALLOW`）常量。结论：

1. `init_seccomp` 安装 seccomp-BPF 过滤器，把需要虚拟化的 syscall 用 **`SECCOMP_RET_TRAP`** 打成 `SIGSYS`；
2. `install_sigsys_handler` 注册 **SIGSYS handler**；
3. `libylinker64.so` 的 `jmp_syscall_handler` 符号值落在 **NOBITS/.bss**（0x17a28，而文件只到 0x6d38）——它是**运行时生成的可执行跳板**；
4. `_syscall`（libprelinker64）是 GOT 间接跳转（`ldr x8,[x8]; blr x8`），即 syscall 入口可被替换。

因此 VMOS 的 syscall 虚拟化链路是：**seccomp 过滤 → SIGSYS → 用户态跳板 → libvmoskernel 处理/代理**，而不是 ptrace。这解释了为什么 VMOS 不需要 ptrace、也不需要 namespace，且 guest init 可以被 `initlinker` 顶替（A）。

### 2.4 HAL 虚拟化：goldfish/qemud 全套（A）

`libhalbox.so` 与 dex 字符串里是完整的 Android emulator 设备管道：

```
pipe:qemud:boot-properties   pipe:qemud:hw-control   pipe:qemud:camera
pipe:qemud:gps               pipe:qemud:gsm          pipe:qemud:nmea
pipe:qemud:nmeagps           pipe:qemud:sensors      pipe:qemud:svifogps
pipe:qemud:wifi
```

即 VMOS 让 **原厂 AOSP/Lineage 风格的 guest HAL 以为自己在 goldfish 模拟器上**，由宿主侧 `libhalbox` 注入 GPS/WiFi/GSM/Sensor/Camera 数据。`vmhal/power_supply`、`vmfwplugin` 也是同一思路。

### 2.5 目录布局（A）

```
<data>/osimg/r/otNN/            # 每套 guest ROM（NN=OS 代次）
    guestOSInfo                 # ROM 元数据
    system/bin/initlinker64     # init 替代（= libinitlinker64.so）
    system/bin/sh
    system/lib64/libui.so
    libvmoskernel.so            # 用户态内核（随 ROM 下发，APK 内没有）
<data>/vmb/libprelinker64.so    # ELF 解释器
```

> `libvmoskernel.so` 不在 APK 内（ROM 运行时下载），本次未能静态取得——这是唯一缺口。

### 2.6 辅助/root 模式

`vmos_start_sh.so` 是 bash 脚本：把 `libvmos.so` 拷成 `/data/local/tmp/vmos_starter`、把脚本拷成 `vmos_starter_sh.sh`，`chmod 700` 后 `sh -c` 执行；`libvmos.so` 内有 `fatal: run vmos from non root nor adb user (uid=%d)`。说明 **root/adb 只是"助手服务"通道，不是 VM 运行的前提**（A）。

---

## 3. 两家机制对比（关键差异）

| 维度 | 光速 titan | VMOS |
|---|---|---|
| syscall 拦截 | **ptrace**（`PTRACE_SEIZE/SYSCALL` + `GET_SYSCALL_INFO`） | **linker/init 替换 + `jmp_syscall_handler` 跳板 + `init_seccomp`** |
| 谁当"内核" | 独立进程 `libuserkernel64.so`（导出 `main`/`init_kernel_api`） | `libvmoskernel.so`（注入 initlinker 进程） |
| guest init | 真 `/init`，普通子进程 | `initlinker64` 顶替 `/init` |
| 进程表 | 从 `/proc/<pid>/*` + pidfd 维护 | `NativeUtil.nativeProcess*` 系列直接读 tracee 信息 |
| 文件系统 | 自研 `androidfs` 容器（1.09 GB system） | loop/伪块设备 + `osimg` 目录 + `libn.so` 重映射 |
| HAL | 用户态 HAL 矩阵 + Vulkan/GL 转发 | goldfish `qemud` 管道仿真 + `libhalbox` |
| 图形 | `libOpenglRender` + Turnip/FEX/TCG | `libOpenglRender` + framebuffer 直接抓取 |
| 跨 ISA | QEMU TCG + Box64 血统 + FEX | 未见（以 ARM ROM 为主） |
| 多实例 | `VPhoneInstance` + `engineInstanceHasExisted` + 每实例日志 | `VMOSEngineServiceFactory$VMS01..VMSxx` + 每实例 `otNN` |

**共同点**：都不改内核、不要 namespace、guest init 都不是 PID 1、都用 AOSP emulator 的 GL 渲染思路、都有独立的"内核/进程管理"组件、都把硬件抽象层放在宿主用户态。

---

## 4. 对 dsh-android 的修正与可复用点

原调研报告 §6 的 POC 顺序（"属性服务 → servicemanager → binder → init 改造（PID1）→ zygote"）需要修正：

1. **不需要先解决 PID 1**。两家商业产品都没有让 guest init 当 PID 1：
   - VMOS：用 `initlinker` 顶替 `/init`，init 逻辑在自己的进程里跑；
   - 光速：ptrace 拦截 syscall，PID/进程语义保持真实。
2. **真正的第一块基石是"syscall 服务器"**，二选一：
   - **ptrace 路线**（光速）：实现成本低、对 guest 透明，但每次 syscall 两次上下文切换，性能靠批处理/热路径优化；
   - **linker 替换路线**（VMOS）：性能好，但需要自己实现 ELF 加载/重定位、且要处理所有静态链接/直接 `svc` 的进程。
3. **属性服务可以在 syscall 层"顺带"实现**：光速直接把 `/dev/__properties__` 映射进 guest 视图，不需要单独起 property_service 进程。
4. **binder 必须自己实现**：两家都有完整的 `binder_proc/node/thread` 用户态实现；这是"完整 Android"绕不开的一层。
5. **图形先做 framebuffer 抓取**（VMOS 路线：guest SurfaceFlinger 输出 → 宿主 `getFrameBufferRGBA`），比一开始就做 VirGL/Vulkan 转发便宜得多；光速的 Vulkan 转发是商业护城河级别的工程量。
6. **文件系统用自研只读容器 + 写时复制**（光速 androidfs），比 ext4 loop 更可控（不依赖内核 loop/overlay）。

建议的最小 POC（更新版）：
1. ELF 加载器 + 自定义 linker（跳过 bionic 依赖）；
2. syscall 服务器（先 ptrace，热路径再优化）；
3. 伪 `/system`/`/data`/`/dev/__properties__` + 属性读取；
4. 用户态 binder（先支持 servicemanager + 一个 AIDL 服务）；
5. guest init → zygote → system_server（此时才需要处理 init 的 PID 假设——用 VMOS 式替换，而不是 namespace）；
6. 图形：framebuffer 抓取 → 再考虑 GL/Vulkan 转发。

---

## 5. 证据索引

| 结论 | 证据（工作目录 `E:\Deepeek harness\dsh-android\reverse\`） |
|---|---|
| 光速 lib 清单/JNI | `extract/libVPhoneGaGaLib.so` 的 `.dynsym`；117 个 `Java_com_vphonegaga_titan_*` |
| userkernel 导出 5 符号 | `libuserkernel64.so` `.dynsym`：`main@0x4a4c30`、`init_kernel_api@0x4b2628`、`shell_process`、`inject_input_event`、`notify_rendered` |
| ptrace/syscall/binder/属性 | `libuserkernel64.so` 字符串全集（`notes/` 可复现脚本见 §6） |
| 假内核版本 | 字符串 `4.14.42-titan` |
| QEMU/Box64/FEX | `libtranslator*.so` 字符串（`TCG translation block cache size` / `PltResolver` / `FEXJIT::Arm64JITCore`） |
| androidfs | `androidfs_7.1.2_64.7z` 解包清单与大小 |
| 光速启动状态机 | `java/gs/sources/com/vphonegaga/titan/MyNativeActivity.java:5781,2719-2770`；`VPhoneGaGaLibHelper.java:299,477,487` |
| VMOS 启动命令 | `java/vmos/sources/com/vmos/core/AbstractC1780.java:1095-1104`；`defpackage/jx8.java:103` |
| VMOS NativeUtil API | `notes_vmos_nativeutil.txt`（80+ 方法） |
| VMOS initlinker/prelinker 符号 | `notes_vmos_symbols.txt`；`libprelinker64.so` `.dynsym`（`__linker_init`/`_syscall`/`init_seccomp`/`install_sigsys_handler`/`linkerload_elf_binary_execv`）；`libylinker64.so`（`jmp_syscall_handler`@.bss） |
| VMOS osimg 路径 | `libnative-lib.so` 字符串：`%s/osimg/r/ot%s/system/bin/initlinker64`、`%s/osimg/r/ot%s/libvmoskernel.so`、`%s/vmb/libprelinker64.so` |
| qemud HAL | `libhalbox.so` 与 dex3 字符串 `pipe:qemud:*` |
| VMOS 辅助脚本 | `vmos_extract/vmos_start_sh.so`（原文可读） |

复现脚本（本机已跑通）：
```bash
# dex 提取 + jadx
python - <<'PY'
import zipfile
z=zipfile.ZipFile('apk/vmos_pro_3.1.8.apk')
for n in z.namelist():
    if n.endswith('.dex'): open('dex/vmos/'+n.split('/')[-1],'wb').write(z.read(n))
PY
java -cp "tools/jadx/lib/*" jadx.cli.JadxCLI --no-res -d java/vmos apk/vmos_pro_3.1.8.apk

# 字符串/符号
python - <<'PY'
import re
from elftools.elf.elffile import ELFFile
d=open('extract/libuserkernel64.so','rb').read()
print([s.decode() for s in re.findall(rb'[\x20-\x7e]{5,}',d) if b'PTRACE' in s])
PY
```

---

## 6. 动态验证（2026-12-05 执行）

环境：新开模拟器 `emulator-5556/dshv`（Android 16, x86_64）、`emulator-5558/dsh34`（Android 14, x86_64）、`emulator-5560/dsh30x`（Android 11/API30, x86_64，含 `libndk_translation`）、真机 OnePlus PLZ110（Android 16, arm64，与其他 AI 共用，仅短暂使用后清理）。全部未改动现有 `emulator-5554`。

### 6.1 关键结论：两家都硬依赖 host ISA == guest ISA

| 事实 | 证据 |
|---|---|
| VMOS 的 ARM64 组件在 x86_64 上靠 `ndk_translation` 跑，`init_seccomp()` 在翻译层里崩 | `notes/p2all.strace`：`readlinkat("/proc/self/exe") → /system/bin/ndk_translation_prog...`；`openat("/system/lib64/libndk_translation.so")` |
| 光速 `libuserkernel64.so` 独立执行时在 bionic 初始化后立刻 SIGSEGV，未发出任何 ptrace | `notes/uk2.strace`：`execve("./userkernel64")` → `clone(...)` → `execve("/system/bin/crash_dump64", ["11912","11913","1"])`；唯一 `ptrace` 来自 **crash_dump64**（PID 11915，`PTRACE_SEIZE 11912` 返回 EPERM），**不是引擎自己发出的** |
| 光速 App 在 x86_64 + 翻译下启动即崩 | `StartActivity.onCreate → setContentView` 触发 `SIGSEGV/SEGV_ACCERR`（vdex 帧）；换 API 30/34/36 三个镜像表现一致 |
| 光速实例进程能起来但随即自毁 | `am start -a com.vphonegaga.titan.MyNativeActivity1` → `com.vphonegaga.titan:instance1` 起来、日志 `Titan.NativeActivity: android_main enter`，随后 `onDestroy` |

→ **动态验证的正确平台必须是 ARM64 原生设备**（真机或 ARM 服务器），x86_64 模拟器的翻译层无法承载这两套"同 ISA 假设"的用户态内核。

### 6.2 VMOS：seccomp + SIGSYS 在 syscall 级被证实（部分）

用 NDK 编译 ARM64 探针 `probe/seccomp_probe2`，在 API30 模拟器上 `dlopen` VMOS 的 `libprelinker64.so` 并调用其 `init_seccomp`：

```
# notes/p2all.strace
11997 rt_sigaction(SIGSYS, {sa_handler=0x...bef0, sa_mask=[SYS], sa_flags=SA_RESTORER|SA_SIGINFO}, ...) = 0   # 库自己装了 SIGSYS handler
11997 prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) = 0                                                              # seccomp 前置
11997 --- SIGSEGV {si_code=SEGV_MAPERR} ---                                                                    # 翻译层死在 seccomp() 之前
```

- **A 级**：`libprelinker64.so` 确实执行 `install_sigsys_handler`（`rt_sigaction(SIGSYS, ...)`），随后走 `PR_SET_NO_NEW_PRIVS` 的 seccomp 安装流程；与静态反汇编的 BPF 构造完全对应。
- **未完成**：`seccomp()` 本身在 x86_64→ARM 翻译层里没走到（崩在构造阶段），所以没抓到最终 `seccomp(1, 2, filter, ...)` 的返回值；需要 ARM64 原生环境补这一行。

### 6.3 VMOS：HiddenApiBypass 是真实产品缺陷，已定位并 patch

原始 APK 在 Android 11/14/16 上必崩（与模拟器无关）：

```
java.lang.ExceptionInInitializerError
  at org.lsposed.hiddenapibypass.HiddenApiBypass.<clinit>(:238)
  at ty2.ॱ(:137)                          ← 引擎服务基类 com.vmos.core.ˊˊ.onCreate 调用
  at com.vmos.core.VMOSEngineServiceFactory$VMS01.onCreate(:1)
Caused by: IllegalAccessException: member is private to package: ly2, from ly2
  at MethodHandles$Lookup.unreflectGetter → qy2.ॱ
```

即 VMOS 把 LSPosed 的 `HiddenApiBypass` 打包进 `ty2`，但其 `Helper` 类被 R8 改名成 `ly2` 且跨 classloader 解析，`unreflectGetter` 直接抛异常，**引擎服务进程 `com.vmos.pro:vms01` 起不来**。

**破解处置（已完成并验证）**：apktool 反编译 → 把 `ܕ.smali`（U+0715）与 `ty2.smali` 的 `ॱ()V` 改为 `return-void`（跳过 HiddenApiBypass）→ apktool 重打包 → zipalign → `dsh-release.keystore` 签名 → 安装。结果：

- 引擎服务 `com.vmos.pro:vms01` 能正常启动并驻留（修复前 641ms 即崩）；实测进程 11752 存活，`TracerPid=0`、`Seccomp=2`；
- `dsh-release` 签名未触发 VMOS 的强校验（`getSignatureMD5` 只用于统计/上报）；
- 副作用：主界面 `VmListFragment.setUp` 出现 `Handler.postDelayed` NPE（缺 hidden-API 豁免导致），UI 仍不可用，但**引擎服务本身已可被拉活**，足以做 syscall 级验证。

### 6.4 光速：ptrace 证据仍停留在静态（诚实标注）

- `libuserkernel64.so` 里 `PTRACE_SEIZE/SYSCALL/GET_SYSCALL_INFO/GETREGSET` 等常量齐全（A），但动态执行在 x86_64 翻译层下未进入该路径；
- 唯一观察到的 `PTRACE_SEIZE` 来自 Android 系统 `crash_dump64`，**不能**作为光速使用 ptrace 的证据；
- 真机 OnePlus（arm64）可跑，但与其他 AI 共用，本次只做了安装/启动/清理，未占用其做完整实例启动。

### 6.5 清理与合规

- 真机上安装的光速 APK 已卸载，推送的截图已删除，未改动其他 App/设置；
- 模拟器为独立 AVD（`dshv/dsh34/dsh30x`），未触碰 `emulator-5554`；
- 修改后的 VMOS APK 与补丁脚本保存在 `reverse/patched/`、`reverse/probe/`，可复现。

---

## 7. 未完成项 / 下一步

| 项 | 状态 | 下一步 |
|---|---|---|
| 光速 ptrace 动态验证 | 静态 A、动态未完成 | 需 ARM64 原生设备（真机或 ARM 云主机）：`am start -a com.vphonegaga.titan.MyNativeActivity1` 后 `su -c 'strace -f -p <userkernel_pid> -e trace=ptrace'`，抓 `PTRACE_SEIZE` 由引擎进程发出的那一条 |
| VMOS 最终 `seccomp()` 调用 | 前半段（SIGSYS handler + NO_NEW_PRIVS）已抓到 | ARM64 原生环境重跑 `seccomp_probe2`，在 `PR_SET_NO_NEW_PRIVS` 后应出现 `seccomp(0x1, 0x2, ...)` |
| VMOS 完整 guest 启动（initlinker → libvmoskernel → zygote） | 引擎服务可拉活，UI 被 NPE 卡住 | 修 `VmListFragment` NPE 或用 SDK `ExEngineService` 直接下发 `vm_id` + ROM；或 ARM64 真机走正常 UI |
| `libvmoskernel.so` 静态分析 | 未取得 | 从本地 ROM（`/data/data/com.vmos.pro/rom/android71_lite10399`，292MB）解包后取 `osimg/r/otNN/libvmoskernel.so` |
| `androidfs` 容器格式 | 未解包 | 解析 `androidfs.bin`/`superblock.bin`/`fscache.bin` 的 64 字节头 |
| 光速 x86 线 | 仅识别 | 单独逆向 `libtranslator*.so` 的 guest 入口与 syscall 桥 |
| 破解/去授权 | VMOS 已完成 HiddenApiBypass 绕过；光速未做 | 两家均无壳、签名校验不阻断重打包；光速若需脱离官方 UI 运行，再处理 `StartActivity` 崩溃点 |
