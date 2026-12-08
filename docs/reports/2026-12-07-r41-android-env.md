# R41：ANDROID_ROOT / ANDROID_DATA 环境变量（已达成）

日期：2026-12-07　设备：emulator-5570　改动：`dsh-linux-runtime/src/dsh_alpine.c`

## 根因

`env_drop_host()` 的 bad 名单按**变量名一律丢弃**，里面有 8 个 ANDROID_*（含 `ANDROID_ROOT`、`ANDROID_DATA`），
所以无论外面怎么传，guest 里都是空。

为什么当初这么写：宿主传进来的 `/system`、`/data` 在容器里本来不存在，留着会误导 bionic。
但现在我们已经把 `/system`、`/data` 挂进容器了，一刀切反而是错的。

## 改法

1. 把 8 个 ANDROID_* 从「按名字丢」挪进「按值判断」组（与 `LD_LIBRARY_PATH` 同一套语义）：
   只有值看起来像宿主路径（`/data/`、`/system/`、`/apex/`…）时才丢；
2. `env_fill_defaults()` 兜底补：`ANDROID_ROOT=/system`、`ANDROID_DATA=/data`（仅当 guest 没给）。

重建：

```bash
./build/build.sh /e/Android/Sdk/ndk/26.1.10909125 build/libdsh_alpine-x86_64.so x86_64
# 产物 66712 字节，Type: EXEC，Entry 0x2000029F20
adb push build/libdsh_alpine-x86_64.so /data/local/tmp/libdsh_alpine.so
```

## 实测

```
==ENV
ROOT=/system DATA=/data
==OVERRIDE
ROOT=/custom            # ANDROID_ROOT=/custom 启动时原样传下去
```

## 回归

```
M2_DEMO PASS=5 FAIL=0
MATRIX PASS=43 FAIL=0 TOTAL=43
```

即：新 loader 没有破坏既有能力（容器 5 项 + 43 项矩阵全绿）。

## 说明

- `ANDROID_DATA=/data` 只有在挂了 `-m /data:/data` 时才有实际内容，变量本身不检查挂载；
- 值判断用的是 `looks_like_host_path()`，宿主传 `/system` 会被当作宿主路径丢弃 —— 但随后由默认值补回 `/system`，结果一致。
