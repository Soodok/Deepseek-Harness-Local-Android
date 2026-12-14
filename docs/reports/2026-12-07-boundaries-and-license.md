# 边界声明与许可合规检查（R253 / R254）

日期：2026-12-07　范围：dsh-linux-runtime + dsh-android 在本轮验证过的能力与前提

> 本文是工程口径，不是法律意见。

## 一、能做到什么（均有实测证据）

| 能力 | 证据位置 |
|---|---|
| 无 root 跑 Alpine/Ubuntu userspace | M2 系列文档；m2_demo PASS=5 ×3 |
| 文件视图隔离（guest 看 rootfs，宿主看 Android）| R46 视图对照 |
| /proc /sys /dev 宿主透传（含 /dev/socket 可写）| R34/R35/R37 |
| 绝对符号链接跟随（Alpine applet 全可用）| R230 修复 + C 探针 |
| 错误码与真实 Android 一致（5 类）| R61 |
| 并发安全 / 单次拦截 ≈3.3µs | R51 / R50 |
| apk 包管理 + gcc 编译链 | R-D1 |
| SQLite 建表/插入/查询 | R231 |
| AF_UNIX 与 TCP 回环 | R232 |
| bionic 二进制执行（需 `-m /system:/system`）| R54 |
| 启动系统服务（storaged / gpuservice）| R55 / R56 |
| 容器服务注册到自己的 broker（不污染宿主）| R-D2 |
| 进程内假 AMS → Application 就绪（145–203ms、+40MB、10 分钟稳定）| R238/R239/R240 |

## 二、做不到什么（明确边界）

| 做不了 | 原因 |
|---|---|
| Activity/UI 上屏 | 需要真实 AMS 的 token 与 WMS 的 IWindowSession；本进程不是 AMS 认得的 App 进程（R233）|
| zygote + 自建 system_server 的 enforcing 落地 | 需自定义 sepolicy，与「普通 App 免 root」矛盾（M4/M5 路线决策）|
| 多实例各带独立 broker 并发 | 每个实例起活着的 broker 时，容器内 bionic 报 `libbinder_shim.so not found`（R-D3 未查清）|
| 依赖 init socket 注入的服务（如 tombstoned）| 缺 `ANDROID_SOCKET_*`，服务在 main 里 abort（R56）|
| EACCES 语义验证 | 模拟器 adb 为 root、容器内 uid=0，无法触发（R61）|
| /apex、/data 视图 | 未实现，等真实消费者（R39/R40）|

## 三、环境前提

- 设备：x86_64 模拟器（Android 14）为主，arm64 真机只验过 loader 与 M1/M2 部分；
- SELinux：服务在宿主 sepolicy 下运行（多数验证是在 `u:r:su:s0`、部分 permissive），**不构成安全边界**；
- 共享内核：/proc、/sys、/dev 是宿主透传，容器**不是安全沙箱**，不能用于运行不受信任代码；
- root：M1–M4 的部分实验需要 root；M7 与容器（dsh_alpine）本身不需要 root。

## 四、许可证与合规

| 组件 | 许可 | 说明 |
|---|---|---|
| dsh-linux-runtime | **AGPL-3.0**（LICENSE / LICENSE.zh-CN.md / LICENSE-NOTICE.txt）| 修改后分发需提供对应源代码 |
| dsh-android | **MIT** | |
| Alpine rootfs（运行时获取）| 混合（含 GPL 的 busybox、musl MIT 等）| **不随仓库分发**：测试脚本只提供官方下载地址，用户在本机下载 |
| 测试用第三方二进制（toybox 等）| Apache-2.0 等 | 仅用于测试，不入仓库 |

检查结论：
1. 仓库内**没有**第三方 GPL 源码（runtime 自身即 AGPL，android 为 MIT）；
2. 若将来把 rootfs 打进 APK 分发，需同时履行 busybox 等 GPL 组件的义务（提供源码/许可声明）——当前**没有**这么做；
3. 本文不构成法律意见，正式发布前建议做一次法务确认。
