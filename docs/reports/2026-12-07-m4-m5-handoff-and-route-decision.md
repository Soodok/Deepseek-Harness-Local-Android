# M4 复盘、M5 路线决策与接口清单（R132 / R144）

日期：2026-12-07　　状态：M4 完成（含 1 项未达成，见下）

## 一、M4 达成了什么（全部有设备实测证据）

| 能力 | 证据 |
|---|---|
| zygote 起得来 | `ZygoteInit took 603ms` → `Accepting command socket connections` |
| 预加载 17308 个类 | `...preloaded 17308 classes in 1739ms.` |
| fork 请求协议 | 换行分帧；`REPLY pid=6905 usingWrapper=0`，连续 6 次 0 abort |
| 演示/回归脚本 | `m4_demo.sh` 8 断言，连续 5 次 `PASS=8 FAIL=0` |
| fork 延迟 | 34–289ms（冷启异常值 1218ms）|
| 子进程跑 framework | 544 条 SystemServerTiming，到 StartPackageManagerService |
| 子进程 binder 走我们 broker | broker 日志 `addService system_server_dumper -> handle 9`，system_server 118 条 timing |

### 未达成

- **10 分钟稳定性**：带 `--start-system-server` 时 zygote 每 4 秒重启一次（system_server 死则 zygote 退出）。不带该参数时 5 分钟 `starts=1 exits=0`。
- **自研 dex 进 boot classpath**：`NoClassDefFoundError: Class not found using the boot class loader`。

## 二、关键发现：两条路线的前提条件完全不同

### 路线 A：zygote + 自建 system_server（本阶段所做）

| 前提 | 现状 |
|---|---|
| root | 必需（建 /dev/socket 下的 socket、setuid 1000、fork zygote）|
| SELinux permissive 或自定义 sepolicy | **必需**。enforcing 下 system_server 域不许写 shell_data_file，也不许写通用 socket_device |
| 与宿主系统隔离 | 目前没有，实验会干扰真实系统（曾 SIGKILL apexd、GMS 反复 FATAL）|

### 路线 B：无 root 的单应用虚拟化（光速 / VMOS 那条）

| 前提 | 说明 |
|---|---|
| ptrace 或 linker 替换 | 用户态自己实现 syscall 语义 |
| 自己的 binder + 属性 | 必须自己实现 servicemanager 与 /dev/__properties__ |
| 不需要 SELinux 改动 | 全部在应用自己的域内，没有跨域访问 |
| 不需要 PID namespace | init 不是 PID 1 也能跑（逆向报告结论）|

## 三、对 DSH 的选择

DSH 是装在用户手机上的普通 App（无 root）。所以：

- **路线 A 不能作为产品路线**：它依赖 root + sepolicy，与普通 App 矛盾；
- **路线 A 仍是实验台**：在没有 root 的前提下，它验证了 C++/ART 层是否够用（结论：够用）；
- **产品走路线 B**：usbinder broker + shim 已在无 root 环境跑通 binder 事务、服务注册、AIDL 闭环（M1/M2 成果）。

**决策**：M5 的 system_server 只作为可行性上限探索，不作为交付目标；交付目标改为路线 B —— 让 DSH 容器里能跑起单个 Android 应用（M7）。

## 四、M5 的接口清单

| 接口 | 现状 | 谁用 |
|---|---|---|
| `/dev/socket/zygote_secondary` + 换行分帧协议 | 已实现（m4-zygote-protocol.md）| 后续 fork 实验 |
| `zfork` 客户端 | 已实现（大端 pid 回复）| 同上 |
| broker + shim（无 root）| 已实现，M1/M2 验证 | 路线 B 地基 |
| 属性文件 + prop_shim | 已实现 | 路线 B 属性层 |
| `m4_demo.sh` | 已实现，8 断言 | 回归门禁 |

## 五、下一步

1. 不再推进「第二个 system_server」的产品化（已被 sepolicy 卡死）。
2. M5 只保留「system_server 跑到 PackageManagerService」作为上限记录，定期复验。
3. 主线转 M7：让容器里能装起并运行一个真实 APK（art + classloader + 自建 servicemanager，全在应用域内）。
