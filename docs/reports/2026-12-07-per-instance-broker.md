# 每实例 broker 包装脚本（R-D3，未完全验成）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）

## 交付物

`scripts/probes/m2_ns_run.sh`：给一个容器实例起**它自己的** broker 并注入 shim。

```sh
sh m2_ns_run.sh <实例名> <rootfs> <loader> <guest...>
```

行为：
1. 若 `/data/local/tmp/usb-broker-<名>.sock` 不存在，就起一个 broker（日志同名 .log）；
2. 用 `DSH_BINDER_SHIM=libbinder_shim.so` + `USBINDER_SOCK=<该实例 socket>` 启动 loader；
3. loader 会把 `LD_PRELOAD` 注入给 bionic guest，服务注册落到**本实例的 broker**。

## 验成了一半

- **单实例（手工命令）已验成**：见 `2026-12-07-service-namespace-isolation.md`，
  容器内 gpuservice 注册到 broker（`addService gpu -> handle 1`），宿主 `logcat | grep -ci 'registered again'` = 0。
- **两实例并发没验成**：多次尝试出现两类问题，且不稳定：
  1. `CANNOT LINK EXECUTABLE "/system/bin/toybox": library "data/local/tmp/libbinder_shim.so" not found`
     —— 出现在 broker socket **已存在**时；socket 不存在时同样的命令反而正常（两条对照命令都能打印）。
     机制未查清（怀疑与 shim 构造期连接 broker 后的状态有关）。
  2. adb shell 里的后台 broker/守护进程经常把 shell 挂住或吞掉输出，导致拿不到日志。
- 另一条确定的事实：guest 里用 `setsid <daemon> &` 作为**最后一条命令**时，容器退出会带走子进程；
  要让实例存活，guest 侧必须再保留一个前台进程（例如 `toybox sleep 3`）。

## 下一步

1. 先把「socket 存在时 linker 报 shim not found」查清（对照：socket 不存在时正常）——
   这条不解决，实例化 broker 自动化就不可靠；
2. 再用两个独立 socket 并发跑 gpuservice，验证互不干扰；
3. adb 侧改为把 broker/容器都写成脚本由 init 拉，避免 shell 挂住与输出丢失。

## 现场清理

已 kill 全部 broker、删除 `*.sock` 与日志；宿主 `gpuservice(421)`、`storaged`（`init.svc.storaged=running`）正常。
