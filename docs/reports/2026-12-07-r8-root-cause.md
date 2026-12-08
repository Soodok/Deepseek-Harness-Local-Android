# R8 定案：bionic 程序跑在 cleaner 子进程里，调用方 fd 到不了

日期：2026-12-07　设备：emulator-5570

## 结论

**不是 loader 关 fd，而是 bionic 程序根本不在调用方进程里跑。**

## 证据链

1. 桩建 socket fd=9 → `setenv ANDROID_SOCKET_tombstoned=9` → `execv /system/bin/toybox ls -l /proc/self/fd`；
2. 输出里没有 9（只有 0/1/2/12 等）；
3. 读 `src/dsh_alpine.c`：bionic 目标走 `cleaner_exec()`，
   而 cleaner 是在 **loader 启动时** `clone(SIGCHLD)` 出来的一个独立进程（约 660 行），
   它由 socket 收「路径 + argv + env」后自己 execve。

也就是说：tombstoned 跑在 cleaner 那个进程里，
而 fd 9 是**调用方进程**（桩所在进程）的 —— 两个进程之间从来没有传递过它。

## 为什么不能简单「改成在调用方 exec」

loader 的注释写得很清楚：调用方进程装了 seccomp filter，
bionic 的 linker64 不会重装 SIGSYS handler，第一个被 trap 的 syscall 就会杀掉它。
所以 bionic 必须交给 filter-free 的 cleaner 代跑。

## 要修得怎么做（未实现）

让 `cleaner_exec` 在发请求时用 **SCM_RIGHTS** 把指定 fd 传给 cleaner，
cleaner 收到后 `dup2` 到约定编号再 exec。
涉及：

- freestanding 环境里手写 `sendmsg/recvmsg` 与 cmsg 布局（loader 不用 libc）；
- 少量协议扩展（现在协议是 `path\0argv…\0\0ENV…\0\0`，要塞 fd 得加 tag 或约定固定 number）；
- 两端都要处理失败路径（fd 不存在、权限不符）。

工作量中等，属 loader 的协议级改动，本轮不做。

## 状态

R8 保持 blocked，但**根因已定案**，不再是「原因未明」。
