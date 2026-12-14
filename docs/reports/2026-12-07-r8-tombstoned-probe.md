# R8：tombstoned 注册（仍未达成，但排查推进了一大步）

日期：2026-12-07　设备：emulator-5570

## 判据

`service check tombstoned` → found。当前结果：`Service tombstoned: not found`。

## 做了什么

按 init 的做法写了桩 `t_initsock.c`（18920 字节，容器内 gcc 编译）：

1. 建一个 `AF_UNIX` 监听 socket；
2. `setenv("ANDROID_SOCKET_tombstoned", "<fd>")`；
3. `execv("/system/bin/tombstoned", argv)`。

第一次 bind 到 `/dev/socket/tombstoned` 报 `No such file or directory`——
guest 的 `/dev/socket` 虽能看到宿主内容，但 bind 走的路径没落在宿主视图里。
改 bind 到 `/tmp/tombstoned.sock` 后桩正常：`STUB ready fd=9 path=/tmp/tombstoned.sock`。

## 关键观察

1. **环境变量确实传到了**：桩 exec `/system/bin/toybox env` 的输出里有
   `ANDROID_SOCKET_tombstoned=9`；
2. **tombstoned 仍然报同样的错**：

```
12-07 19:45:42.294 20219 F tombstoned: failed to get socket from init: Success
12-07 19:45:42.295 20219 E tombstoned: received fatal signal 6
```

`Success` 说明 errno=0 而返回 -1 —— 典型「getenv 拿到 NULL」的形态，
但同一环境下 toybox 能读到这个变量。

3. 另有一条线索：容器内起 bionic 程序时 loader 会检查
   `argv<=63 / env<=255`（实测打印过 `bionic exec refused: argv or env count exceeds limit`），
   说明 bionic exec 有一条**会重建 envp** 的路径。

## 结论

**未达成**。原因收窄到「tombstoned 走的 exec/env 路径与 toybox 不同」，
两个候选（都未验证）：

- bionic exec 重建 envp 时用的是 loader 启动时捕获的 `g_env_store`，桩后加的那条被丢；
- tombstoned 读取 socket 的方式不是简单 getenv（例如还校验 fd 类型/对端）。

继续排这个需要打桩 bionic 的 `android_get_control_socket` 或加 loader 的 env 日志，
本轮不做，如实记为 blocked。
