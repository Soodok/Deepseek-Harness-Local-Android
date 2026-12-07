# M2 二进制盘点（10 个候选的首失败点）

> 采集：2026-12-07 · emulator-5570（x86_64 / Android 14 / SDK 34，adb root）
> 条件：`LD_PRELOAD=libbinder_shim.so` + 我们的 broker，超时 4s

| 二进制 | rc | 存活 | 首个失败点（logcat 原文） |
|---|---|---|---|
| drmserver | 124（超时） | 是 | —（已注册 `drm.drmManager`） |
| storaged | 124 | 是 | 不注册：先要 `android.hardware.health.IHealth/default`（HIDL 走 /dev/hwbinder） |
| gpuservice | 124 | 否 | 缺 `/sys/kernel/tracing/.../gpu_work_period`；注册 `gpu` 后退出 |
| incidentd | 124 | 否 | 注册 `incident` 后退出（addService 状态修好后能短暂存活） |
| tombstoned | 1 | 是 | `failed to get socket from init` |
| traced | 124 | 否 | `Failed to create /dev/socket/traced_producer (Address already in use)` —— 真实 traced 占用了同路径 |
| netd | 1 | 否 | `Can't get fd flags for control socket dnsproxyd`（要 init 的 socket） |
| installd | 124 | 否 | 未注册（需 `--installd` 参数与 /data 布局） |
| keystore2 | 134 | 否 | panic：`Must specify a database directory` |
| idmap2 | 1 | 否 | 一次性工具，非服务（需参数） |

## 结论（对 M3 的输入）

1. **socket 类依赖是主干阻塞**：tombstoned / traced / netd 都卡在 init 的 `/dev/socket/*`。M3 的 init 必须先把
   `Socket` 段做出来（我们已经写好 `sockexec` 作为雏形）。
2. **HAL 依赖是第二类阻塞**：storaged 要 hwbinder + health HAL。要么补 hwbinder 通道，要么换不需要 HAL 的服务。
3. **一次性工具（idmap2）不适合当服务目标**，不要拿它做里程碑。
4. drmserver 仍是最干净的常驻目标（M1 的判据就靠它）。
