# R230 排查续：宿主 /bin 的真相 + syscall 打点

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

## 关键背景：宿主 /bin 是软链，且自带 cat

```
$ ls -l /bin/cat /bin/busybox /bin
lrw-r--r-- 1 root root  11 /bin -> /system/bin
lrwxr-xr-x 1 root shell  6 /bin/cat -> toybox        ← 相对链接
ls: /bin/busybox: No such file or directory          ← 宿主没有 busybox
```

这解释了为什么 guest 里那些调用看起来"半对半错"，也提醒：**guest 里叫 /bin/cat 的路径，
在宿主侧同样存在**，任何"没被翻译"的调用都会静默读到宿主文件，很难一眼看出来。

## 观察（guest 内静态 C 探针）

```
stat       ENOENT
lstat      ok
open       ENOENT
access     ENOENT
faccessat  ENOENT
readlink   12 字节（"/bin/busybox"）
```

- `readlink` 返回 **12 字节的 "/bin/busybox"**（rootfs 里的链接内容），
  而宿主侧 readlink 只会给 6 字节的 "toybox" —— 证明 readlinkat 确实被翻译了；
- `stat` ENOENT 也只有在翻译后才成立（未翻译时宿主 /bin/cat -> toybox 是存在的）。

## 打点结果：只看到 21 和 269

在 `sigsys_impl` 入口按「路径参数等于 "/bin/cat"」打点（临时改动，已回退）：

```
stat       rc=-1 errno=2 …
DBG_NR nr=21
DBG_NR nr=269
lstat      rc=0 …
open       fd=-1 errno=2 …
access     rc=-1 errno=2 …
faccessat  rc=-1 errno=2 …
readlink   rc=12 …
```

即：只有 `access(21)` 与 `faccessat(269)` 命中打点，**stat/open/readlink 的号一次都没打出来**，
可是行为证据又表明它们被翻译过。两者矛盾，说明打点本身有坑（最可能是
`r[1]` 在部分 syscall 上不是路径指针，或者参数寄存器布局与我假设的不同；
第一次尝试把 `access` 的 r[1] 当指针时直接段错误，已证明这个风险是真的）。

## 下一步（明确）

1. 打点改成「**只打 syscall 号、不碰指针**」，按号去重，跑一次 statprobe，
   拿到真实经过 handler 的号集合；
2. 对照该集合与 `case` 表，确认哪个号没进翻译分支；
3. 再决定是补 case 还是修已有分支。

## 代码状态

本轮的打点改动已 `git checkout` 回退，设备上换回干净构建（66824 字节）。
未把不成熟的改动留在树里。
