# R164：system_server 稳定性 5 分钟 —— 实测不成立（原 blocked 理由已过期）

日期：2026-12-10　设备：emulator-5554（Android 16 / SDK 36 / AVD dsh36）

## 为什么这轮必须实测

R164 原来标 `blocked（前置不具备：system_server 卡在 clns-1）`。
但 **R149–R152 已打通 clns-1**（改 `namespace.default` 加 apex 路径后 timing 到 85 条），所以这个 blocked 理由**已经过期**。按「判据原文不动、blocked 理由须复核」的原则，本轮实测。

## 实测结果：不成立

```
run=1 span=1s timing=36 abort=0 unsat=0 phase=none
run=2 span=0s timing=36 abort=0 unsat=0 phase=none
run=3 span=1s timing=36 abort=0 unsat=0 phase=none
```

三次都是 **1 秒内退出**，36 条 timing，无 abort、无 UnsatisfiedLinkError。距 5 分钟（300s）差两个数量级。

## 卡点一：`PackageWatchdog` ClassNotFoundException

```
E System: java.lang.RuntimeException: Failed to create service
          com.android.server.am.ActivityManagerService$Lifecycle:
          service constructor threw an exception
E System: Caused by: java.lang.NoClassDefFoundError: Failed resolution of:
          Lcom/android/server/PackageWatchdog;
E System: Caused by: java.lang.ClassNotFoundException: com.android.server.PackageWatchdog
E AndroidRuntime: FATAL EXCEPTION: main
```

`services.jar` 里有 **3 个 dex**（`classes.dex` / `classes2.dex` / `classes3.dex`，合计 22.8 MB）。
`app_process -Djava.class.path=` 默认只读每个 jar 的 `classes.dex`，secondary dex 不自动加载。

### 试过的两种写法（都没成）

1. `services.jar!classes2.dex` 语法 → `ClassNotFoundException: com.android.server.SystemServer`（连主类都找不到了，说明这种写法不符合 ART 的 zip 内路径解析）
2. 把 `classes2.dex` / `classes3.dex` 用 `unzip -p` 抽成独立文件 `/data/local/tmp/svc2.dex`（9.4 MB）、`svc3.dex`（2.3 MB），chmod 444 后加进 classpath → **timing 回到 36，仍报 `PackageWatchdog` 找不到**

grep 结果（能证明 PackageWatchdog 的字符串确实在 svc2 里）：

```
/system/framework/services.jar  -> 4 处
/data/local/tmp/svc2.dex       -> 2 处
/data/local/tmp/svc3.dex       -> 0 处
```

**推测（未验证）**：`PackageWatchdog` 定义在 `classes2.dex`，但加载它还需要 `services.jar` 的 ClassLoaderContext 里完整的 dex 列表（PCL 校验 `expected=7, found=3` 那类 mismatch），单纯把 dex 文件堆在 classpath 上不构成合法上下文。

## 卡点二：DisplayManagerService 的 JNI mid == null（旧账）

模拟器上 12-09 曾经到过 85 条 timing 并推进到 `OnBootPhase_100`，然后崩在：

```
JNI DETECTED ERROR IN APPLICATION: mid == null
  in call to CallStaticObjectMethodV
  from android.os.IBinder com.android.server.display.DisplayControl.nativeGetPhysicalDisplayToken(long)
```

那是 thread-attached 的 JNI 方法表没注册 native，与 linker 无关。

## 结论

R164 从 `blocked（前置不具备）` 改为 **未达成（判据成立但实测不成立）**：

| 项 | 事实 |
|---|---|
| 判据 | system_server 稳定 5 分钟无崩溃 |
| 实测 | 1 秒内退出，3/3 次 |
| 主因 | `PackageWatchdog` ClassNotFoundException（multidex classpath 未解决）|
| 次因 | DisplayManagerService 的 JNI mid==null |
| 前置 | clns-1 已解（R149–R152），不再是阻塞理由 |

**这不是环境缺陷，是真实的能力缺口**：把 system_server 的 3 个 dex 正确装进 classpath 这一步没做成。

## 设备状态

`ld.config.txt` 每次跑完都 `cp` 回备份（`/data/local/tmp/ld.config.safe.bak`，md5 `46423da788d2ba681967b3347724bdac`）。

## 文件

- `scripts/probes/r164_ss_stability.sh`（4 项门禁；本轮 PRECHECK 通过但结论 FAIL）

## 真机恢复后的复跑

真机 PLZ110 的 SDK 与模拟器不同（SDK 36 vs Android 14 的 SDK 34），`services.jar` 的 dex 数量可能不同，Multidex 问题可能存在也可能不存在。真机恢复后应先看 `unzip -l /system/framework/services.jar | grep dex` 有几个。
