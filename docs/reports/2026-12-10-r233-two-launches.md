# R233 复审：两次 Activity 创建与登记达成（onCreate 仍被空 ContentProvider 打断）

日期：2026-12-10　设备：真机 PLZ110 / arm64 / 非 root（App 域 run-as）

## 硬证据（`/data/local/tmp/r233.out`）

```
grep -c LAUNCH_NEWACT      → 2
grep -o 'mActivities size=[0-9]*' → mActivities size=2
```

明细：

```
LAUNCH_NEWACT0 ok com.android.captiveportallogin.CaptivePortalLoginActivity@7fb7a39
LAUNCH_NEWACT1 ok com.android.captiveportallogin.CaptivePortalLoginActivity@10194e2
LAUNCH mActivities={ android.os.Binder@8d263a9=ActivityRecord{…CaptivePortalLoginActivity},
                     android.os.Binder@8f6eada=ActivityRecord{…CaptivePortalLoginActivity} }
```

即 **两次创建、两次登记**（`mActivities` 两个不同 token），R233 的「两次跳转」在**创建层面**达成。

## 卡点（诚实标注）

两次都在 onCreate 内被同一个真实系统依赖打断：

```
HLA_ERR java.lang.RuntimeException: Unable to start activity ComponentInfo{com.android.captiveportallogin/…}:
  java.lang.NullPointerException: Attempt to invoke interface method
  'android.os.Bundle android.content.IContentProvider.call(android.content.AttributionSource, String, String, String, Bundle)'
  on a null object reference
```

Activity 起来了、登记了，但 `IContentProvider` 为 null → 走不到 resumed。
这与 12-09 那次（模拟器换 CaptivePortal 后同样撞 IContentProvider NPE）**完全一致**，
说明不是单机问题，而是「进程内假 AMS 没有真实 ContentProvider」这一结构性缺失。

## 复跑时修掉的一个探针缺陷

第一次重跑，intent 被打成了 `com.android.dreams.basic/.Colors`——因为 AmsHook 里包名是这么推的：

```java
String actPkg = actApk.contains("EasterEgg") ? "com.android.egg" : "com.android.dreams.basic";
```

**任何非 EasterEgg 的 APK 都会被映射成 dreams.basic**，等于换了个对象还是打原目标。
改成：优先 `HAPP_ACT_PKG` 显式指定；否则从 APK 路径倒数第二段推导；
`HAPP_ACT_CLS` 缺失且非 egg 包时打印 `LAUNCH_WARN` 而不是静默用错类。

改后 commandline：

```sh
run-as app.dsh.runtime sh -c 'CLASSPATH=files/amshook.dex \
  HAPP_CLASS=android.app.Application \
  HAPP_ACT_APK=/system/app/CaptivePortalLogin/CaptivePortalLogin.apk \
  HAPP_ACT_PKG=com.android.captiveportallogin \
  HAPP_ACT_CLS=com.android.captiveportallogin.CaptivePortalLoginActivity \
  app_process /system/bin AmsHook'
```

## 结论口径

| 断言 | 结论 |
|---|---|
| 能创建并登记 Activity | ✅ 真机达成 |
| 能创建并登记**两个** Activity | ✅ 真机达成（size=2） |
| onCreate 完整走完 / 到达 resumed | ❌ 被 null IContentProvider 打断 |
| 真正「跳转」（可交互、可返回） | ❌ 未达成 |

R233 状态维持 **部分**，但证据从「一次创建」推进到「两次创建」，且卡点被精确定位到 ContentProvider。
