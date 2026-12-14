# 排障记录：guest 里「跟随绝对符号链接」的 stat 失败（未修好，证据留档）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）　身份：shell(uid 2000)

## 现象（可复现）

rootfs 是 alpine-minirootfs-3.20.3-x86_64，里面的 applet 全是绝对链接：
`/bin/cat -> /bin/busybox`。在 guest 里：

| 命令 | 结果 |
|---|---|
| `readlink /bin/cat` | ✅ `/bin/busybox` |
| `stat /bin/busybox` | ✅ 正常（Size 808712）|
| `/bin/cat /proc/version`（直接 exec 绝对路径）| ✅ 打到内核版本 |
| `stat -L /bin/cat`（跟随链接）| ❌ `can't stat: No such file or directory` |
| `test -x /bin/cat` | ❌ rc=1 |
| `cat`（走 PATH 查找）| ❌ `/bin/sh: cat: not found` |

结论：**凡是「跟随符号链接」的路径解析都失败**；直接 exec 绝对路径反而正常
（exec 走 `resolve_guest_path` → `resolve_in_rootfs`，那条路本来就会解析链接链）。

## 本轮尝试（三处，全部无效，已回退）

1. `guest_open()` 里加 ENOENT 重试 + 自写 `resolve_guest_links()`（readlinkat 逐跳解析）；
2. handler 的 `SYS_openat / newfstatat / faccessat / statx` 分支加 ENOENT 兜底，
   复用已有的 `resolve_in_rootfs()`；
3. `SYS_faccessat2` 分支加同样的兜底。

三处都编译通过、都推到设备跑过 —— **行为完全没变**。

## 决定性证据：兜底根本没被执行

在第 2 处插了调试输出（只对 path == "/bin/cat" 打印分支命中），重新编译运行：

```
$ /data/local/tmp/libdsh_alpine.so <rootfs> /lib/ld-musl-x86_64.so.1 /bin/sh -c 'stat -L /bin/cat'
stat: can't stat '/bin/cat': No such file or directory
# 没有 DBG_BRANCH 输出
```

即：`stat -L /bin/cat` 这次调用**从未到达** `case SYS_openat ... SYS_statx` 那条
绝对路径翻译分支。所以问题不是「解析错了」，而是「这个 syscall 走了别的路」。

## 推测（未验证）

1. busybox 的 `stat` 用的不是 newfstatat/faccessat/statx 这几个号（可能是别的变体）；
2. 或者存在一条更早的快速路径，在到达该 switch 之前就返回了；
3. 也可能这条 syscall 根本没被 seccomp 过滤器 trap —— 但普通文件 `stat /bin/busybox`
   能成功，说明同名 syscall 至少有一次被 trap 并翻译过，所以第 3 条可能性最低。

## 下一步（按顺序试）

1. 在 handler **入口**按 syscall 号打点（只看 `/bin/cat` 相关调用），拿到真实的号；
2. 若是未覆盖的号，就在对应位置加翻译 + 兜底；
3. 若是更早的快速路径，检查那条路径为什么跳过链接解析。

## 代码状态

`dsh-linux-runtime/src/dsh_alpine.c` 已 `git checkout` 回退到本轮之前，
设备上的 loader 也已换回干净构建（`build/libdsh_alpine-x86_64.so`）。
这轮**没有**把未验证的改动留在树里。
