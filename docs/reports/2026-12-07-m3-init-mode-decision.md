# M3 决策：init 与 syscall_server 的协作模式

> 2026-12-07 · 状态：已决策（R96）

## 问题

我们有两条把 binder 调用接到用户态 broker 的路径：

1. **shim（LD_PRELOAD）**：进程内拦截 open/ioctl/mmap；
2. **syscall_server（ptrace）**：进程外拦截 syscall，目标二进制不设任何 preload。

init 拉起服务时用哪条？

## 决策

**M3 用 shim 作为 init 拉起服务的默认路径；syscall_server 保留为验证/调试路径。**

理由（都有实测依据）：

- ptrace 路径要求**每个**被拉起进程都处于 tracer 的控制下。init 本身要 fork/exec 多个服务，
  彼此还会再 fork（zygote 之后尤其如此），一个 tracer 要同时管住整棵树，复杂度和开销都远高于 shim；
- shim 已验证可支撑真实服务（drmserver / gpuservice / incidentd 都注册成功），且能随 exec 继承；
- syscall_server 的价值在于**证明"不改二进制也能跑"**（现有证据：未设 preload 的
  `service list` / `dumpsys` / `cmd` 都能过我们的 broker），所以它继续作为独立验收项保留。

## 前提与已知限制

- 被拉起的服务必须拿到 `LD_PRELOAD` 与 `USBINDER_SOCK`（miniinit 已改为传全部环境变量）；
- shim 只对 bionic 进程有效；静态链接或非 bionic 的进程需要 tracing 路径；
- 服务并行启动时 broker 可能晚于客户端就绪 → shim 里加了 connect 重试（最多约 2s）。

## 后续（M4 之前要回答的）

- zygote fork 出来的子进程如何继承 shim：`LD_PRELOAD` 在 exec 时保留，fork 继承内存映射，
  理论上可行，需要实测（M4 的 child 进程会验证）。
