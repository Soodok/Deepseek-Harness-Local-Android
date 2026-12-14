# 文档总装：架构 / 接口 / 失败矩阵（R252）

日期：2026-12-07　范围：M2 容器（dsh-linux-runtime）+ M7 进程内假 AMS（dsh-android）

本文是三份交付文档的**索引 + 汇总**，细节各自链接。

## 一、架构

### 1.1 容器层（dsh_alpine）

```
guest 进程（Alpine/Ubuntu 二进制）
   │ 普通 syscall
   ▼
loader（libdsh_alpine.so，静态 ET_EXEC + seccomp BPF 按 IP 白名单 trap）
   │ 路径翻译：bind 表 → 宿主透传前缀（/proc /sys /dev）→ rootfs
   │ 绝对符号链接按 guest 语义解析（R230）
   ▼
宿主内核（同一个内核，同一命名空间）
```

### 1.2 M7 层（进程内假 AMS）

```
ActivityThread.main()
   │ ActivityManager.getService()  ← 反射换成 Proxy
   ▼
我们的 IActivityManager（java.lang.reflect.Proxy）
   │ attachApplication(IApplicationThread)
   ▼
真 ActivityThread$ApplicationThread（同进程对象）
   │ 反射调用 26 参 bindApplication
   ▼
framework：LoadedApk → Instrumentation → Application → onCreate
```

### 1.3 服务注册隔离（R-D2）

```
容器内 bionic 服务 → LD_PRELOAD=libbinder_shim.so → /dev/binder ioctl 改道
   → 每实例 broker（unix socket）→ 独立服务命名空间（不污染宿主 servicemanager）
```

## 二、接口

### 2.1 loader CLI

```
libdsh_alpine.so [-m <guest>:<host>]... <rootfs> <interp> <guest> [args...]
```

| 参数 | 说明 |
|---|---|
| `-m g:h` | bind 挂载（可多次）；`/system:/system` 是跑 bionic 二进制的必备项 |
| `rootfs` | 宿主机上的 rootfs 目录 |
| `interp` | guest 的动态链接器（musl：`/lib/ld-musl-x86_64.so.1`；bionic：`/system/bin/linker64`）|
| `guest ...` | 要执行的 guest 程序与参数 |

### 2.2 环境变量

| 变量 | 作用 | 备注 |
|---|---|---|
| `DSH_ALPINE_DEBUG` | loader 阶段日志 | 子进程继承需重执行传递（见已知问题）|
| `DSH_TRAP_PROFILE=1` | 输出 `[TRAPCNT]` / `[PASSTHRU]` 统计 | R44 |
| `DSH_BINDER_SHIM` | 给 bionic guest 注入 `LD_PRELOAD` 的 shim 路径 | R-D2 |
| `USBINDER_SOCK` | broker 的 unix socket 路径 | 默认 `/data/local/tmp/usbinder.sock` |
| `HAPP_CLASS` | AmsHook 用的 Application 类名 | 框架路用 `android.app.Application` |
| `HAPP_PKG` / `HAPP_APK` | AmsHook 伪造的包名 / APK 路径 | 默认 com.android.dreams.basic |
| `ROOTFS` / `LOADER` / `DEX` | 各脚本的路径覆盖 | 脚本内均有默认值 |

### 2.3 脚本

| 脚本 | 作用 | 断言数 |
|---|---|---|
| `scripts/probes/m2_demo.sh` | 容器文件视图门禁 | 5 |
| `scripts/probes/m7_demo.sh` | M7 骨架门禁 | 4 |
| `scripts/probes/m2_matrix.sh` | 全链路回归 | **43** |
| `scripts/probes/full_chain.sh` | 一键链路（检查 + 两套门禁）| 9 |
| `scripts/probes/m7_soak30.sh` | 30 分钟压测 + RSS 采样 | — |
| `scripts/probes/m2_ns_run.sh` | 每实例 broker 包装（R-D3，部分可用）| — |

## 三、失败矩阵（汇总）

| 现象 | 根因 | 处理 | 轮次 |
|---|---|---|---|
| 一票 applet `not found` | musl 走**老式** syscall（2/4/21/89），补丁只打 `*at` | 跟随类操作先解析绝对链接 | R230 |
| `ls /system` 有内容但 bionic exec 127 | `/sys` 前缀误匹配 `/system` | 前缀要求路径边界 | R54 |
| `stat -L` 失败而 `lstat` 正常 | 同上（跟随 vs 不跟随）| R230 修复 | R230 |
| `ProviderInfoList.getList()` NPE | 参数不能 null | `fromList(new ArrayList())` | R226 |
| `CompatibilityInfo…` NPE | 同上 | `DEFAULT_COMPATIBILITY_INFO` | R226 |
| `AppCompatCallbacks` 取 null 长度 | `long[]` 的 Class 名是 `[J` | 修正分支判断 | R226 |
| `locales is empty` | `new Configuration()` 无 locale | 用系统 Configuration 拷贝 | R226 |
| 自定义 Application 类加载不到 | 框架 LoadedApk `mIncludeCode=false`、parent=Boot | 自造 LoadedApk（7 参）| R227/R228 |
| `tombstoned: failed to get socket from init` | 缺 `ANDROID_SOCKET_*` | 未做 | R56 |
| 容器服务与宿主同名冲突 | 共用宿主 binder 命名空间 | shim + 每实例 broker | R-D2 |
| 活着的 broker 时 bionic 报 shim not found | 未查清 | 记录待查 | R-D3 |
| apk 只有 14 个包 | 缺 `/etc/resolv.conf` | 写 `nameserver` | R-D1 |
| Activity 拉不起来 | 需真实 AMS token + WMS | 明确不做 | R233 |

## 四、三份主文档

| 文档 | 内容 |
|---|---|
| `docs/reports/2026-12-07-m2-handoff.md` | 容器复现步骤、路径表、能力与失败矩阵 |
| `docs/reports/2026-12-07-m7-handoff.md` | M7 架构、验证清单、跑法、失败矩阵 |
| `docs/reports/2026-12-07-boundaries-and-license.md` | 能做什么/不能做什么、环境前提、许可合规 |
