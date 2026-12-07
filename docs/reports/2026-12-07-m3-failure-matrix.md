# M3 失败矩阵与教训（R102）

日期：2026-12-07　对象：miniinit + usbinder 在 Android 14 模拟器上的托管实验结果

## 一、成功路径

| 服务 | 类型 | 结果 |
|---|---|---|
| broker（我们的） | 常驻 | init 拉起后稳定，20 秒采样 fails=0 |
| server_aidl（我们的） | 常驻 | 由 `on property` 触发启动，注册成功 |
| drmserver（系统真实二进制） | 常驻 | 注册为 `drm.drmManager`，被 kill 后 200ms 内重拉并重新注册 |
| toybox / 一次性命令 | oneshot | `exec_start` 与 `exec` 均可，rc 正确回传 |

## 二、失败矩阵

| 服务 | 现象 | 根因（已验证/推测） | 结论 |
|---|---|---|---|
| storaged | 起来但不注册 | 依赖 `android.hardware.health.IHealth/default`，走 **/dev/hwbinder** | 需 HIDL 层，M3 不做 |
| tombstoned | 卡在取 socket | libcutils 要求 init 的 `ANDROID_SOCKET_` 语义（我们造得出 socket，但它仍判 `failed to get socket from init`） | 需复刻 init 的 socket 传递细节，或改走真实 init |
| traced | 立即退出 | 真实实例占用 `/dev/socket/traced_producer` | 环境冲突，不可并行 |
| netd | 退出 | 需要 init socket + netlink 权限 | 后续 |
| gpuservice | 注册成功后自行退出 | 缺 `/sys/kernel/tracing` 事件节点 | 可跑通注册路径，常驻需补环境 |
| incidentd | 注册后退出 | 同上（依赖 dropbox/tracing） | 同上 |
| keystore2 | panic | 需要 keymint binder 服务链 | 不单独做 |
| installd | 需参数 | 由 init 以特定参数启动 | 需读真实 rc 的 `service installd` |

## 三、五条教训（都是踩出来的）

1. **环境变量必须完整传递**。miniinit 第一版只拷贝前 8 个 env，`LD_PRELOAD`/`USBINDER_SOCK` 排在后面，被拉起的服务没加载 shim —— 表现是「服务起来了但没注册」，排查方向极易跑偏。改成全量传递（上限 250）后立刻正常。
2. **miniinit 自身也要带环境启动**。即使变量传得对，如果启动 miniinit 的那条命令没 export，子进程一样继承不到（server_aidl 连崩 7 次 rc=2 就是这个）。
3. **disabled 服务不在进程表里**。属性触发 `start` 时要给它「补记录再 spawn」，否则触发器静默空转。真实 init 的语义也是升格启动。
4. **失败判据要区分 oneshot**。短命但 rc=0 的命令（`toybox id` 114ms）不该记失败，否则统计失真。
5. **共享目录要按 rc 的 uid/gid chown**。socket 属主不对时客户端连得上但权限报错，症状和「服务没起」很像。

## 四、仍未覆盖

- `capabilities` / `ioprio` / `rlimit` / `priority` / `task_profiles`：内核接口类，合计约 104 次出现（占真实 rc 的 6%）
- `onrestart` / `shutdown` / `reboot_on_failure`：事件语义类，约 37 次
- HIDL（`/dev/hwbinder`）：storaged 这类服务的前置条件
