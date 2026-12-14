# M2 补测：视图对照负对照（R46）与 /proc/uid_io（R47）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）　身份：shell(root)

## R46 视图对照 —— 判据有效

同一条 `ls /`，在 guest 与宿主各跑一次：

```
GUEST_ROOT:  bin dev etc home lib media mnt opt proc root run sbin srv sys tmp usr var
HOST_ROOT :  acct adb_keys apex bin bugreports cache config d data data_mirror debug_ramdisk dev etc
             init linkerconfig lost+found metadata mnt odm oem postinstall proc product sdcard
             storage sys system system_dlkm system_ext vendor vendor_dlkm
```

再加一条内容级对照：

```
guest: $ cat /etc/alpine-release  → 3.20.3
host : $ cat /etc/alpine-release  → No such file or directory
```

结论：**同一个二进制、同一条命令，两条路径视图完全不同的**——说明路径重写确实在生效，
判据（「看到的是 rootfs 视图」）不是假绿。

## R47 /proc/uid_io —— 可读（部分达成）

```
$ ls /proc/uid_io          → stats
$ wc -l /proc/uid_io       → wc: Is a directory（说明是目录）
$ cat /proc/uid_io/1000    → No such file or directory
$ head -2 /proc/uid_io/stats
0 3301137129 151945735 609091584 152858624 0 0 0 0 653 0
10124 82 716 4096 0 110403 6938 745472 0 0 0
```

结论：该内核的 `/proc/uid_io` 只有 `stats` 一个文件（没有 per-uid 文件），
**内容可读、格式正常**（每行 uid + 若干计数）。

storaged 需要的读路径是通的；但没有真的把 storaged 跑起来验证它的完整初始化，
所以这条记为「前置条件已验，端到端未验」。
