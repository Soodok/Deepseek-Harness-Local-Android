# M2 补测：/dev/dri 缺失时的行为（R48）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

## 实测

```
$ ls /dev/dri
ls: /dev/dri: No such file or directory        (宿主也是同样的 ENOENT)

$ dd if=/dev/dri/card0 bs=4 count=1
dd: can't open '/dev/dri/card0': No such file or directory   rc=1

$ ls /dev/dri
ls: /dev/dri: No such file or directory        rc=1

STILL_ALIVE
```

结论：**缺节点时是普通 ENOENT，调用方正常报错退出，shell 继续跑**，没有崩溃、没有卡死。

## 顺带发现（新，影响 R54 补齐）

想用真实消费者 `drmserver` 做端到端验证，两次都失败，原因不同：

1. `--guest /system/bin/drmserver` → `LOADER: preload FAIL`
   —— 因为 `preload` 走 `resolve_in_rootfs`（只在 rootfs 里找），而 guest 的 `/system`
   实际映射的是**宿主 /system**（实测 `ls /system` 有 15 项：apex/app/bin/build.prop/etc），
   两边路径体系不一致，preload 必然找不到。
2. 改用 bionic 解释器 `/system/bin/linker64` 直接跑 → **Segmentation fault**。
   —— bionic 二进制本该走 exec handler 里的 `cleaner_exec` 通道（filter-free 子进程），
   `--guest` 直调没走那条路，于是被当 musl ELF 装载，段错误。

## 结论

- R48 判据（缺 /dev/drm 时不崩溃）在**应用层成立**；
- 但「真实 DRM 消费者 → 容器」这条端到端路径**还没打通**，卡点已定位到
  「bionic 二进制只能从 exec handler 进入，不能从 --guest 直调」以及
  「/system 的 guest 视图与 preload 的 rootfs 解析不一致」。
