# R44 / R45：syscall 覆盖统计与未处理策略

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

## 现状与修法

loader 早就有 `g_nr_cnt[512]`（每个被 trap 的 syscall 计数）和 `DSH_TRAP_PROFILE=1` 开关，
但**输出挂在 fork/wait 子进程的路径上**；自我重执行（execveat）模式下永远走不到，实测静默。

这轮把输出挪到**重执行点**，并补了一个真正表示「缺口」的计数：

- `g_nr_cnt[512]` —— 被 trap 并处理的 syscall（覆盖清单）
- `g_pthru_nr[512]` —— 落到 `default` 分支、没有专门 case、直接透传的 syscall（缺口）

## 实测

```
$ DSH_TRAP_PROFILE=1 libdsh_alpine.so <rootfs> /lib/ld-musl-x86_64.so.1 /bin/sh -c 'ls /bin >/dev/null'
[TRAPCNT] total=18
2 1          ← open        ×1
4 8          ← stat        ×8
13 6         ← rt_sigaction×6
14 1         ← rt_sigprocmask
59 1         ← execve
79 1         ← getcwd
[PASSTHRU] total=0
```

格式：`<syscall 号> <次数>`。

`[PASSTHRU] total=0` 说明这次负载里**没有**任何 syscall 掉进 default ——
即覆盖是完整的（这是 R45 的「默认策略」验证：策略是**透传**，且有计数可查）。

## R45 的策略说明

`default` 分支的选择是**透明转发**（不是 -ENOSYS），原因写在源码注释里：
BPF 树按号精确匹配，理论上不该有未知号；一旦有（新 trap 或变体 syscall），
返回 -ENOSYS 会让 guest 看到 "Function not implemented"，表现为"某个功能整个不可用"
却查不到权限/路径问题（curl 曾因此完全无法联网）。所以宁可透传、把号记下来。

现在这个"记下来"是可观测的：`[PASSTHRU] total=N` + 每个号的次数。

## 回归

`m2_demo.sh` 连跑 3 次：`M2_DEMO PASS=5 FAIL=0` ×3。
