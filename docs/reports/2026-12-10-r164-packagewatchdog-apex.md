# R164 突破：PackageWatchdog 不在 services.jar，而在 crashrecovery apex

日期：2026-12-10　设备：emulator-5554（Android 16 / SDK 36）

## ★ 推翻我自己前几轮的判断

前几轮我一直认为这是 **multidex 加载问题**（`services.jar` 有 3 个 dex，`app_process` 只读 `classes.dex`）。
这个判断是错的。

## 决定性探针：PathClassLoader 逐 dex 定位

`harness/svcprobe/DexProbe2.java` 用 `dalvik.system.PathClassLoader` 分别指向各个 jar/dex，
再用 `Class.forName(name, false, cl)` 探测类是否存在：

```
PROBE /system/framework/services.jar size=22107164
  services.jar | com.android.server.SystemServer        -> FOUND
  services.jar | com.android.server.PackageWatchdog    -> MISSING
PROBE /data/local/tmp/svc2.dex size=9413540
  svc2.dex | com.android.server.SystemServer            -> MISSING
  svc2.dex | com.android.server.PackageWatchdog         -> MISSING
PROBE /data/local/tmp/svc3.dex size=2313868
  svc3.dex | com.android.server.PackageWatchdog         -> MISSING
PROBE /system/framework/framework.jar size=46593292
  framework.jar | com.android.server.SystemServer       -> MISSING
```

**`PackageWatchdog` 不在 `services.jar` 的任何 dex 里，也不在 `framework.jar` 里。**
`services.jar` 里那 4 处 `PackageWatchdog` 是类型引用字符串，不是类定义。

## 全盘扫描：类在 crashrecovery apex

```sh
for j in /system/framework/*.jar /apex/*/javalib/*.jar ...; do
  unzip -p "$j" classes.dex | strings | grep -q 'PackageWatchdog' && echo "HIT $j"
done
```

```
HIT-dex /system/framework/services.jar
HIT-dex /apex/com.android.crashrecovery/javalib/service-crashrecovery.jar
HIT-dex /apex/com.android.crashrecovery@360527520/javalib/service-crashrecovery.jar
```

**`PackageWatchdog` 被模块化拆到了 `com.android.crashrecovery` apex**（该 jar 仅 211165 字节）。

## 补上这个 jar 后的效果

```
CP = location.provider.jar
   : services.jar
   : /apex/com.android.crashrecovery/javalib/service-crashrecovery.jar   <-- 新增
   : service-adservices.jar
   : service-sdksandbox.jar
   : service-appsearch.jar
   : service-art.jar
```

```
rc=0  span=6s
timing=36 -> 89
phase=none -> OnBootPhase_100（完整走完，75ms）
pw_err=6 -> 0
abort=0
```

时序日志尾部：

```
OnBootPhase_100_com.android.server.lights.LightsService took to complete: 1ms
OnBootPhase_100_com.android.server.display.DisplayManagerService
OnBootPhase_100 took to complete: 75ms
WaitForDisplay took to complete: 78ms
StartDomainVerificationService
```

## 新卡点

```
E AndroidRuntime: FATAL EXCEPTION: android.display
```

性质与 R149 阶段看到的 `DisplayControl.nativeGetPhysicalDisplayToken` 的
`JNI DETECTED ERROR: mid == null` 相同 —— **JNI 方法表没注册 native**。

## 为什么这个发现重要

它把「补 classpath」从**无底洞**变成**有清单的机械工作**：

- 之前以为：multidex 加载机制问题，不知道要改什么
- 实际：类被拆到独立 apex，扫一下就知道在哪个 jar，只需加一条 classpath

同时也说明这套 ROM 的 framework 服务是高度模块化的，将来还会遇到更多「类在某个 apex 里」。
扫 jar 的方法（`unzip -p | strings | grep`）可复用。

## 方法论教训

`ClassLoaderContext classpath size mismatch. expected=5, found=2` 这条警告我前几轮当成噪声跳过了，
它其实在告诉我期望的 jar 列表。但补齐到 `mismatch=0` 后问题仍在 ——
说明 **mismatch 只证明「jar 数量对上」，不证明「类能加载」**。

判定类是否可加载，唯一可靠的办法是 `PathClassLoader` + `Class.forName` 直接问。

## 文件

- `harness/svcprobe/DexProbe.java`（单 jar 探针）
- `harness/svcprobe/DexProbe2.java`（逐 jar 扫描探针）

## 追加：新卡点的真实归因（不是 JNI，我上一句猜错了）

抓到 `android.display` 线程的完整栈：

```
FATAL EXCEPTION: android.display
java.lang.SecurityException: Unable to find app for caller
    android.app.IApplicationThread$Stub$Proxy@df47ff4 (pid=8068)
  at android.os.Parcel.readException
  at android.app.IActivityManager$Stub$Proxy.getContentProvider(IActivityManager.java:6397)
  at android.app.ActivityThread.acquireProvider(ActivityThread.java:8191)
  at android.app.ContextImpl$ApplicationContentResolver.acquireProvider(ContextImpl.java:3847)
  at android.content.ContentResolver.acquireProvider(ContentResolver.java:2528)
  at android.provider.Settings$ContentProviderHolder.getProvider(Settings.java:3449)
  at android.provider.Settings$NameValueCache.getStringsForPrefixStripPrefix(Settings.java:3889)
  at android.provider.Settings$Config.getStrings(Settings.java:21102)
  at android.provider.DeviceConfig.getPropertiesWithoutOverrides(DeviceConfig.java:1178)
  at android.provider.DeviceConfig.getInt(DeviceConfig.java:1280)
  at com.android.server.display.feature.DeviceConfigParameterProvider.getRefreshRateInHbmHdr(...)
  at com.android.server.display.mode.DisplayModeDirector$DeviceConfigDisplaySettings...
```

**它不是 JNI `mid == null`**（我在上一节写「性质相同」是错的）。真实原因：

1. `SystemServer.systemMain()` 内部创建一个 `ActivityThread`（系统进程也走 ActivityThread 机制）
2. `DisplayManagerService` 初始化时读 `DeviceConfig`
3. `DeviceConfig` → `Settings$NameValueCache` → `ContentResolver.acquireProvider`
4. `ActivityThread.acquireProvider` 调 `IActivityManager.getContentProvider`
5. **这个 `IActivityManager` 是宿主真实 AMS 的 binder 代理**——宿主 AMS 的进程表里没有 pid 8068
6. → `SecurityException: Unable to find app for caller`

**与 R233 是同一堵墙**：我们的进程不在真实 AMS 的进程表里。

## 这条归因给出的下一条路（未验证）

M7 已有成熟解法：反射改 `ActivityManager.IActivityManagerSingleton` 的 `mInstance`，
用 `java.lang.reflect.Proxy` 动态实现 `IActivityManager`。

如果把这一步**装进 SystemServer 进程**（在调 `SystemServer.main()` 之前装），
`getContentProvider` 就会落到我们的代理上，不再打真实 AMS。

这是下一步实验的方向，本轮未做。
