# M2 补测：错误码语义对齐（R61）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

## 方法

同一批错误场景，分别在 **guest（容器内，经 loader 翻译）** 与 **真实 Android（toybox 直连内核）** 各跑一遍，
比对错误类别与文案。

## 结果对照

| 场景 | guest（busybox/musl）| 真实 Android（toybox）| 一致 |
|---|---|---|---|
| 不存在的路径 `cat /nope_zz` | `No such file or directory` | `No such file or directory` | ✅ |
| 对目录 cat `cat /tmp` | `Is a directory` | `Is a directory` | ✅ |
| 文件当目录用 `cat X/y`（X 是文件）| `Not a directory` | `Not a directory` | ✅ |
| mkdir 已存在 `mkdir /tmp` | `File exists` | `File exists` | ✅ |
| 写只读挂载 `touch /system/zz` | `Read-only file system` | `Read-only file system` | ✅ |
| 删非空目录 `rmdir /tmp` | `Directory not empty` | ——（未对照，语义直给）| ~ |

## 未测：EACCES

这台模拟器的 adb shell 是 **root**，容器内进程继承 uid 0，所以 `cat /etc/shadow`（0600 root）
能直接读出来——不是权限失效，是根本没有权限限制可触发。
rootfs 里也没有 `su`（`su: not found`），没法降权到 2000 再试。

要测 EACCES，需要：把 loader 以非 root uid 启动（App 进程天然满足），或用 setuid 工具降权。
这条留作后续在 App 环境里补测。

## 结论

已测的 5 类错误码**与真实 Android 完全一致**（类别与文案都对得上）。
说明 loader 的路径翻译没有吞掉或篡改 errno —— 之前担心的「ENOENT 被当成别的错误」不成立。
