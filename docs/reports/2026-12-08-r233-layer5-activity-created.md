# R233 第五层：Activity **真的被创建了**（`mActivities size=1`），卡在 IWindowManager

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　非 root　域：`u:r:runas_app:s0`

## 一、这一轮的突破

```
HLA_NEWACT ok com.android.egg.landroid.MainActivity@4ca71fa
HLA rec.packageInfo SET android.app.LoadedApk@bf461df
HLA record=ActivityRecord{e59ce2c token=… {com.android.egg/com.android.egg.landroid.MainActivity}}
HLA sig n=4
HLA_ERR RuntimeException: Unable to start activity ComponentInfo{…}:
        java.lang.NullPointerException: Attempt to invoke interface method
        'boolean android.view.IWindowManager.hasNavigationBar(int)' on a null object reference
LAUNCH mActivities size=1          ← ★ 从 0 变成 1
```

**`mActivities` 从 `{}` 变成有 1 条记录。Activity 对象被创建、被登记、`onCreate` 走到了。**

## 二、五层递进（完整链条）

| 层 | 卡点 | 怎么解的 |
|---|---|---|
| 1 | 「没有 AMS 给的 token」 | 自己 `new android.os.Binder()`，24 参 `LaunchActivityItem` 接受（R233 第一轮）|
| 2 | `ClientTransaction.obtain` 不存在 / `addCallback` private | 用构造器 + `getDeclaredMethod` + `setAccessible` |
| 3 | lifecycle request 为 null / Looper 不跑 / 抛异常 | 三个假设全排除 |
| 4 | **`BasicDreams.apk` 根本没有 `<activity>`** | 读 manifest 发现只有 `<service name=Colors>`，换 `EasterEgg.apk` |
| 4b | **ClassLoader 是空 `DexPathList[[]]`** | 用 `new PathClassLoader(apkPath, system)` 替换 `baseLoader` |
| 5 | `rec.packageInfo` 为 null（`mPackages` 里没有 egg） | 反射造一个带 APK loader 的 `LoadedApk` 塞进 record |

## 三、新的卡点：`IWindowManager` 为 null

```
NullPointerException: Attempt to invoke interface method
  'boolean android.view.IWindowManager.hasNavigationBar(int)'
  on a null object reference
  at android.app.ActivityThread.performLaunchActivity(...)
  at android.app.ActivityThread.handleLaunchActivity(...)
```

**这是 `Activity.onCreate` 走到窗口系统那一步**：Activity 要拿 `IWindowManager` 判断导航栏，
而 `WindowManagerGlobal` 的 `sWindowManager` 在假 AMS 进程里从未被真正连上（我们不是 WMS 的客户）。

## 四、这意味着什么

| 项 | 状态 |
|---|---|
| Activity 类加载 | ✅ |
| Activity 实例化 | ✅ |
| `ActivityClientRecord` 生成 | ✅ **`mActivities size=1`** |
| Activity 生命周期（onCreate）| ❌ 卡在 `IWindowManager` NPE |
| 上屏 | ❌ 需 WMS |

**从「连记录都建不出来」推进到「记录建好了，生命周期卡在窗口系统」——这是本质性的推进。**
## 五、为什么这里该停

下一步要造 `IWindowManager` 的代理（和 R225 造 `IActivityManager` 代理同样的手法）。
但**即便造出来**：

```
Activity.onCreate
  → setContentView
    → WindowManagerGlobal.addView
      → IWindowSession.addToDisplay
        → system_server 的 WMS（真实进程）
          → 需要 AMS 认得的 App 进程（我们不是）
```

**终点是「Activity 对象活着，但窗口永远上不了屏」。**
这正是 R198/R199/R211 已判定不可行的那条路。

所以 R233 从这个角度**已经走到这条路能走的最远处**：
不是「做不到创建」，而是「创建了也不能显示」。

## 六、方法学收获（三条）

| # | 收获 |
|---|---|
| 1 | **`Instrumentation.newActivity` 必须在主线程调**，否则 `Can't create handler inside thread that has not called Looper.prepare()` |
| 2 | **`ActivityClientRecord.intent` 是 package-private**，`getField` 只找 public → `NoSuchFieldException`，必须 `getDeclaredField` + `setAccessible` |
| 3 | **`handleLaunchActivity` 在 SDK36 是 4 参**（`ActivityClientRecord, PendingTransactionActions, int, Intent`），不是 3 参 |

## 七、可复现

```sh
# 前置：amshook.dex chmod 444；HAPP_CLASS=android.app.Application
run-as $PKG sh -c "ANDROID_DATA=$D CLASSPATH=$D/amshook.dex timeout 30 \
  app_process /system/bin AmsHook > $D/launch3.log 2>&1"
run-as $PKG cat $D/launch3.log | grep -E 'HLA|mActivities size'
```

## 八、R233 的最终定性

| 说法 | 判定 |
|---|---|
| 「多 Activity 跳转做不成」| ❌ **错**，Activity 真的被创建了 |
| 「Activity 能显示」| ❌ **错**，卡在 IWindowManager / WMS |
| 「R233 = done」| ❌ 判据是「两次跳转」，没有完成 |
| 「R233 = 部分（卡在窗口系统）」| ✅ **准确定性** |

**这条路的边界是「能创建、不能显示」，与 R198/R199/R211 完全一致。**
## 九、回归：R233 的改动没有破坏交付面

改动后重跑三条门禁（真机 / 非 root / 真实 `app.dsh.runtime`）：

| 门禁 | 结果 |
|---|---|
| `R247`（假 AMS 13 项）| `R247 PASS=13 FAIL=0 TOTAL=13`（attach 5ms / bind 24ms / app_ready 82ms / fatal=0）|
| `deliverable_gate`（20 项）| `A=PASS B=PASS C=PASS` → `DELIVERABLE_GATE=PASS`（`max_gap_ms=1746`）|

**这很重要**：R233 往 `AmsHook` 里塞了大量探针（内部状态反射、直调 `handleLaunchActivity`、造 `LoadedApk`），
如果代码有副作用，Application 主链会先崩。实测主链完好、交付门禁三组全绿。
