# 服务注册隔离：容器内的服务进我们自己的 broker，不再污染宿主 servicemanager

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）　身份：shell(root)

## 背景

R55/R56 发现一个架构级问题：容器里启动的 `storaged` / `gpuservice` 会注册到**宿主**的
servicemanager，日志是：

```
Service 'storaged' originally registered from PID 14503 but ... again from PID 14567
Service 'gpu' originally registered from SID u:r:gpuservice:s0 but ... from u:r:su:s0
```

后果：容器跑两遍同一服务会互相打架，还可能顶掉宿主服务，可重复验收无从谈起。

## 这轮的做法

loader 本来就有 `envp_with_binder_shim()`：只要环境里给了 `DSH_BINDER_SHIM`，
bionic guest 就会带上 `LD_PRELOAD=<shim>`，把 `/dev/binder` 的 open/ioctl/mmap 接到
**用户态 broker**（`USBINDER_SOCK` 指定 socket）。这条通道早就在 M4 里验证过，
只是从来没在容器服务上用过。

## 实测

1. 起 broker：

```
UB_TRACE_B=1 /data/local/tmp/usbinder/broker &
broker ready at /data/local/tmp/usbinder.sock
```

2. 带 shim 启动容器里的 gpuservice：

```bash
DSH_BINDER_SHIM=/data/local/tmp/libbinder_shim.so \
USBINDER_SOCK=/data/local/tmp/usbinder.sock \
libdsh_alpine.so -m /system:/system <rootfs> /lib/ld-musl-x86_64.so.1 \
  /bin/sh -c '/system/bin/toybox setsid /system/bin/gpuservice …'
```

3. broker 日志：

```
txn target=0 code=3 size=120 osz=8 flags=0x10
addService: fallback last-string16 -> gpu
addService gpu -> handle 1
```

**gpu 注册进了我们的 broker（handle 1）。**

4. 宿主侧对照：

```
$ logcat -d | grep -ci 'registered again'
0
```

—— 宿主 servicemanager **完全没有**出现重复注册的告警（对比 R55/R56 的 2 条）。

## 结论

`DSH_BINDER_SHIM` + 自建 broker 能让容器里的 bionic 服务使用**独立的 binder 命名空间**，
与宿主互不干扰。这就是「可重复验收」的前提条件。

## 清理

测完已 kill 容器内 gpuservice（15517）与 broker，删除 `/data/local/tmp/usbinder.sock`；
宿主自己的 `gpuservice(421)`、`storaged(14503)` 均正常。

## 下一步

1. 把「自动拉起 broker + 注入 shim」做成容器启动的一部分（现在是手工两步）；
2. 再验证两个容器实例**同时**跑同一服务不冲突（本轮只验了单实例不污染宿主）。
