# R233 第四层：类加载链已通，但 ActivityClientRecord 仍不生成

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　非 root　域：`u:r:runas_app:s0`

## 一、这一轮排除了两个关键假设

### 1.1 之前投递的是「根本不是 Activity 的类」

读官方 APK 的 manifest（`AssetManager.openXmlResourceParser`）：

```
== /system/app/BasicDreams/BasicDreams.apk
  <manifest>
  <service name=Colors exported=true>      ← 只有 service，没有 activity
```

**`Colors` 继承 `DreamService`，不是 `Activity`。** 我前几轮一直拿它当 Activity 投递，
所以 `Instrumentation.newActivity` 报：

```
ClassCastException: com.android.dreams.basic.Colors cannot be cast to android.app.Activity
```

换成真的有 `<activity>` 的 APK 之后（`EasterEgg.apk`）：

```
<activity name=com.android.egg.landroid.MainActivity exported=true>
<activity name=com.android.egg.quares.QuaresActivity exported=true>
...
```

### 1.2 ClassLoader 里没有 APK

`Instrumentation.newActivity` 报：

```
ClassNotFoundException: Didn't find class "com.android.dreams.basic.Colors"
on path: DexPathList[[dex file ".../amshook.dex"], nativeLibraryDirectories=[...]]
```

**我们的 `AmsHook.class.getClassLoader()` 只包含 `amshook.dex`，没有 APK。**
换成 `new PathClassLoader(apkPath, systemClassLoader)` 后，且换成真 Activity 的 APK：

```
LAUNCH_NEWACT ok com.android.egg.landroid.MainActivity@a7f3db0 class=com.android.egg.landroid.MainActivity
```

**Activity 类能被加载、能被实例化。** 这是本轮最重要的正面结果。

## 二、但 Activity 仍然没有进 mActivities

```
LAUNCH item added LaunchActivityItem{activityToken=…,intent=Intent { cmp=com.android.egg/.landroid.MainActivity },info=ActivityInfo{…}}
LAUNCH delivered (no exception)
LAUNCH mActivities={}
LAUNCH mActivities size=0
```

## 三、已排除的五个假设（汇总）

| # | 假设 | 怎么排除的 |
|---|---|---|
| 1 | lifecycle state request 为空 → 不推进 | 补 `setLifecycleStateRequest(ResumeActivityItem)` 后仍 0 |
| 2 | 主线程 Looper 没跑 | `LOOPER posted=true main_ran=true`（3 秒内执行了我们的 Runnable）|
| 3 | 执行时抛异常 | 装了 `setDefaultUncaughtExceptionHandler`，**0 条** `MAIN_THREAD_UNCAUGHT`，进程未崩 |
| 4 | 类加载不到 | 换 `PathClassLoader(apk)` + 真 Activity APK 后实例化成功 |
| 5 | `ba.info` 指向框架自造的 `LoadedApk`（`includeCode=false`）| 已替换成我们的（`includeCode=true`）后仍 0 |

## 四、一次关键的方法学收获

**`Instrumentation.newActivity` 必须在主线程调用**，否则：

```
RuntimeException: Can't create handler inside thread Thread[Thread-2,5,main]
                that has not called Looper.prepare()
```

原因是 Activity 构造函数里会创建 `Handler`。这条对后续任何 Activity 相关探针都适用。

## 五、还能往哪查（第四层的下一步）

目前 `mActivities` 为空、无异常、无记录，说明 `ActivityThread.handleLaunchActivity`
要么没被调到，要么在其中某处静默 return。可行的下一步：

| 方案 | 成本 |
|---|---|
| 给 `ActivityThread` 打点（替换 `mH` 的 Handler，加日志）| 中 |
| 直接反射调 `handleLaunchActivity(ActivityClientRecord, …)` | 低，但要自己造 Record |
| hook `TransactionExecutor` 的 `execute` | 高 |

**注意**：即便 Activity 建起来，`onCreate` 里 `setContentView` 之后 addView 仍要经
`WindowManagerGlobal` → `IWindowSession` → system_server 的 WMS（见 R198/R211）。
所以这条路的终点是「Activity 对象存在但不可见」。

## 六、状态

| 项 | 状态 |
|---|---|
| token 墙 | ✅ 推翻（自造 Binder 可行）|
| 类加载 | ✅ 打通（PathClassLoader + 真 Activity APK）|
| Activity 实例化 | ✅ 成功（`MainActivity@a7f3db0`）|
| ActivityClientRecord | ❌ 仍不生成 |
| 上屏 | ❌ 需 WMS |

**R233 保持「部分」，但现在卡点从「token」推进到了「handleLaunchActivity 静默返回」。**