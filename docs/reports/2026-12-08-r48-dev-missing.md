# R48：驱动类文件缺失的处理 —— 达成

日期：2026-12-08　设备：emulator-5570　判据：/dev/drm 缺失时不崩溃

## 结论

```
R48 PASS=5 FAIL=0 TOTAL=5   ×3
```

```
PASS dev/dri missing (expected)
PASS open missing dev returns 1
PASS shell survived
PASS ENOENT text
PASS dev/null still works
```

## 实测行为

```
$ ls /dev/dri
ls: /dev/dri: No such file or directory

$ cat /dev/dri/card0 > /dev/null
cat: can't open '/dev/dri/card0': No such file or directory
RC=1
```

要点：**返回 ENOENT 而不是段错误**，shell 继续存活，后续命令照常执行。

第 5 项是对照：`/dev/null` 这类真实存在的设备节点仍然正常工作（`echo hi > /dev/null` 返回 0）。
缺设备只影响该设备，不影响整个容器。

## 为什么 /dev/dri 本来就不存在

模拟器的 GPU 走的是 `ranchu` / gfxstream 路径，容器视图里没有 DRI 设备节点。
这不是缺陷——真实 Android 图形栈走的是 `hwui` + `gralloc`，不依赖 `/dev/dri`。

## 一个 shell 转义坑（第 4 次同类）

第一版判据写成：

```sh
$L ... /bin/sh -c 'cat /dev/dri/card0 > /dev/null; echo RC=\$?'
```

输出是**字面的 `RC=$?`**，不展开。

原因：外层是**单引号**，`$?` 本来就会被完整传给内层 shell；再加 `\$` 反而让内层看到 `\$?`，
于是它按字面输出。

正确写法：

```sh
-c 'cat /dev/dri/card0 > /dev/null; echo RC=$?'
```

**单引号里不需要反斜杠。** 这个坑在 R47 那轮也差点踩（当时是嵌套引号被 Git Bash 吃掉）。

## 边界

本轮只验「缺设备时的行为」，**没验**「有 DRI 设备时能不能用」——
那需要真实 GPU 节点，模拟器上没有。