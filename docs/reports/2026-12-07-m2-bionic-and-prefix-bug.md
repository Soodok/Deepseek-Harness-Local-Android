# M2 补齐：bionic 二进制在容器内跑起来 + 修掉 /sys 前缀误匹配（R54）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

## 起因

上一轮跑 drmserver 失败，定位到两条：
1. `--guest /system/bin/drmserver` → `preload FAIL`（preload 只在 rootfs 解析，/system 在宿主）；
2. bionic 显式 linker64 直调 → Segfault。

这一轮先查「`/system` 为什么在 guest 里可见」，挖出一个**真 bug**。

## 真 bug：/sys 前缀把 /system 也匹配了

`is_host_passthrough()` 只做裸前缀比较：

```c
while (*a && *a == *b) { a++; b++; }
if (*a == 0) return 1;      // ← "/sys" 匹配到 "/system" 也返回 1
```

后果：guest 的 `/system` 被**静默当成宿主 /system 透传**。看起来「很对」——
`ls /system` 能看到 15 项宿主目录、`touch /system/x` 返回 EROFS（R38 的判据就是这么过的），
但 bionic 的 `guest_is_bionic()` 走 rootfs 解析根本找不到 `/system/bin/*`，exec 一律 127。

**这个假象骗过一次判据**——R38 当时记的 EROFS 证据来自误匹配，不是真有 /system 视图。

修法：要求前缀后面是 `/` 或结尾：

```c
if (*a == 0 && (*b == 0 || *b == (char)47)) return 1;
```

## 修完的行为

```
# 不 bind
$ ls /system      → No such file or directory
$ ls /sys/class   → android_usb arvo ...（正常，真 /sys）

# -m /system:/system 显式挂宿主视图
$ ls /system      → apex app bin ...
```

## bionic 二进制跑起来了（用 -m 显式挂载）

```
$ /system/bin/toybox echo BIONIC_OK
BIONIC_OK
$ /system/bin/toybox id
uid=0(root) gid=0(root) ... context=u:r:su:s0

$ nohup /system/bin/drmserver >/dev/null 2>&1 &
$ /system/bin/toybox pidof drmserver
14311          ← 启动后存活
```

结论：**bionic 二进制（toybox / drmserver）在容器内可执行、可常驻**，前提是
`-m /system:/system` 显式挂载（设计上合理：宿主系统库本来就要显式给）。

## 回归

`m2_demo.sh` 改为带 `-m /system:/system` 后连跑 3 次：

```
M2_DEMO PASS=4 FAIL=0   ×3
```

（`/system` 的 EROFS 断言在新挂载下依然成立——这次是真的宿主只读挂载。）
