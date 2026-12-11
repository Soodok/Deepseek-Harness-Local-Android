# 我们自己的 Activity 在 Android 主线程里跑起来了

日期：2026-12-10　设备：真机 PLZ110 / arm64 / 非 root（run-as App 域）

## 为什么做这个

之前跑通的系统 Activity（CaptivePortalLogin）有个挥之不去的疑问：
**它成功，会不会只是因为那个类的 onCreate 恰好什么都不依赖？**
换句话说，这条路到底能不能承载**我们自己的代码**。

于是写了一个自己的 Activity（`harness/amshook/ProbeActivity.java`），只做纯计算：

```java
public class ProbeActivity extends android.app.Activity {
    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        System.out.println("PROBE_ACT_ON_CREATE pkg=" + getPackageName());
        System.out.println("PROBE_ACT_THREAD " + Thread.currentThread().getName());
        long sum = 0;
        for (int i = 1; i <= 1000; i++) sum += i;
        System.out.println("PROBE_ACT_SUM " + sum);
    }
}
```

## 证据（`/data/local/tmp/probeact.out`）

```
grep -c PROBE_ACT_ON_CREATE          → 2
grep -o 'mActivities size=[0-9]*'    → mActivities size=2
grep -c HLA_ERR                      → 0
```

逐条：

```
LAUNCH_NEWACT0 ok ProbeActivity@d87b657 class=ProbeActivity
PROBE_ACT_ON_CREATE pkg=com.android.egg
PROBE_ACT_THREAD main
PROBE_ACT_SUM 500500
PROBE_ACT_INTENT ComponentInfo{com.android.egg/ProbeActivity}
LAUNCH_NEWACT1 ok ProbeActivity@f29610c class=ProbeActivity
PROBE_ACT_ON_CREATE pkg=com.android.egg
PROBE_ACT_THREAD main
PROBE_ACT_SUM 500500
```

**`PROBE_ACT_SUM 500500` 是我们自己写的 `for` 循环算出来的（1+2+…+1000）**，
在线程 `main` 上执行，两次都走完，零异常。这不是模拟，是 Android 的 `ActivityThread` 真的实例化了我们的类并调了它的 `onCreate`。

## 中途踩的一个坑（值得记）

第一次跑，`HAPP_ACT_APK` 我在 `run-as` 里用 `$(pm path app.dsh.runtime)` 取，结果为空（`pm` 走系统服务，run-as 域拿不到），
包名推导回退成 `com.android.egg`，于是 `handleLaunchActivity` 内部重新 instantiate Application 时：

```
RuntimeException: Unable to instantiate application android.app.Application package com.android.egg:
  NullPointerException: Attempt to invoke virtual method
  'android.content.res.AssetManager android.content.res.Resources.getAssets()' on a null object reference
```

给正确的 APK 路径后一次通过：

```
/data/app/~~UH0gvpJhWnRBh-9z0hnwWA==/app.dsh.runtime-vHhit3miJJ0E608-76TF1A==/base.apk
```

**教训**：`pm path` 属于系统服务，不能在 run-as 域里查；APK 路径要在 shell 域取好再传进去。

## 遗留（明确标注）

`PROBE_ACT_ON_CREATE pkg=com.android.egg` —— 包名仍是推导出的默认值，不是 `app.dsh.runtime`。
原因是 AmsHook 里给 `ActivityClientRecord` 用的是内部构造的 LoadedApk（包名来自 APK 推导逻辑），
而这条路径下的 APK 名不含 `CaptivePortalLogin`/`dreams` 等关键字，落到默认值。
**这不影响「我们自己的代码真的执行了」这一结论**（SUM 500500 是铁证），但包名归因正确性待修。

## 意义

| 之前的结论 | 这次补上的 |
|---|---|
| 能跑系统 APK 里无害的 Activity | **能跑我们自己的 Activity 并执行任意纯计算代码** |
| onCreate 不再 NPE | onCreate 真的跑完，主线程，可观测输出 |

即：这条路径可以当作「在无窗口环境下执行 Activity 生命周期代码」的载体。

## 追加：包名归因已修（2026-12-11）

上文遗留的 `PROBE_ACT_ON_CREATE pkg=com.android.egg` 已修。

根因：`AmsHook` 里第二次启动的包名只有四条「APK 路径含某关键字」的硬编码分支，
别的 APK（例如我们自己的 `app.dsh.runtime`）全部落到默认值 `com.android.egg`。

改法：包名优先取 `HAPP_ACT_PKG`，未设置时才走原分支链，并打印推导结果：

```java
String fpkgTmp = System.getenv("HAPP_ACT_PKG");
if (fpkgTmp == null || fpkgTmp.length() == 0) { /* 原四条分支 */ }
System.out.println("LAUNCH_PKG resolved=" + fpkg + " from apk=" + apkPath);
```

复跑（真机 arm64 / 非 root）：

```
LAUNCH_PKG resolved=app.dsh.runtime from apk=/data/app/~~UH0gvpJhWnRBh-9z0hnwWA==/app.dsh.runtime-vHhit3miJJ0E608-76TF1A==/base.apk
PROBE_ACT_ON_CREATE pkg=app.dsh.runtime
PROBE_ACT_SUM 500500
PROBE_ACT_ON_CREATE pkg=app.dsh.runtime
PROBE_ACT_SUM 500500
mActivities size=2
```

**证据现在可归因**：不是「某个叫 egg 的包里跑了点什么」，而是「`app.dsh.runtime` 的两份 Activity 实例在跑我们的代码」。

## 追加：推导未命中现在会明确报警（2026-12-11）

包名优先取 `HAPP_ACT_PKG` 之后还剩一个隐患：**不设它时静默落到默认 `com.android.egg`**，
日志里的 `pkg` 看起来正常，其实不可信。

现在未命中会打：

```
LAUNCH_PKG_WARN unresolved apk=/data/app/…/base.apk defaulting to com.android.egg (set HAPP_ACT_PKG)
LAUNCH_PKG resolved=com.android.egg from apk=/data/app/…/base.apk
```

对照：

| 状态 | 命令 | 输出 |
|---|---|---|
| 负对照（不设 PKG） | 只给 `HAPP_ACT_APK` | `LAUNCH_PKG_WARN … defaulting to com.android.egg` |
| 正例 | 同时给 `HAPP_ACT_PKG=app.dsh.runtime` | `LAUNCH_PKG resolved=app.dsh.runtime`、`PROBE_ACT_ON_CREATE pkg=app.dsh.runtime` ×2 |

即：**看到 WARN 就知道这一轮的 pkg 断言不能用**，不用再去猜。

## 追加：包名三级推导（2026-12-11）

现在不需要每次都传 `HAPP_ACT_PKG` 了，推导顺序：

| 级 | 依据 | 例 |
|---|---|---|
| 1 | `HAPP_ACT_PKG` 显式参数 | `app.dsh.runtime` |
| 2 | APK 路径含系统组件关键字（原四条分支） | `CapturePortalLogin`→`com.android.captiveportallogin` |
| 3 | `/data/app/…/<pkg>-<hash>/base.apk` 取目录名首个含 `.` 的段 | `app.dsh.runtime-vHhit3mi…-76TF1A==` → `app.dsh.runtime` |
| 兜底 | 全部不中 → `com.android.egg` 并打 `LAUNCH_PKG_WARN` | — |

实测（**不设** `HAPP_ACT_PKG`）：

```
LAUNCH_PKG resolved=app.dsh.runtime from apk=/data/app/~~UH0gvpJhWnRBh-9z0hnwWA==/app.dsh.runtime-vHhit3miJJ0E608-76TF1A==/base.apk
PROBE_ACT_ON_CREATE pkg=app.dsh.runtime
PROBE_ACT_ON_CREATE pkg=app.dsh.runtime
```

即第三级生效、无 WARN。上一次同样的命令还落到 `com.android.egg` 并打 WARN（那时第三级还没加）。

### 中途一次编译失败（记下来）

第一版第三级用了 `String q` / `dir` / `slash` 这类短名，与同一方法里已有的局部变量重名：

```
AmsHook.java:619: error: variable q is already defined in method run()
BOOTSTRAP_FAIL: javac failed
```

改名（`qq/s1/d1/s2/lf/dsh/hd`）后通过。
**并且这次 `BOOTSTRAP_FAIL` 是 `BOOT_RC=1` 抓到的**——如果只看「跑出来的日志里有没有 PROBE_ACT」，
会看到旧 dex 的输出（那次的 pkg 还是 egg）而误判成新逻辑没生效。

### 改动后的回归（真机 arm64，rc 取被测进程）

```
M7_MATRIX  PASS=10 FAIL=0 TOTAL=10   RC=0
R233_GATE  PASS=4  FAIL=0 TOTAL=4    RC=0
```

包名推导改动落在共享代码里，两条 M7/R233 链路都必须复跑——都绿。
