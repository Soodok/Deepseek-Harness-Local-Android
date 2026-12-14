# R164 二次推进：AMS 代理生效，卡点降到 JNI 注册层

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34 / dsh34 AVD）

## 实验：把 M7 的 AMS 代理装进 SystemServer 进程

`harness/svcprobe/SsHook2.java`：在调 `SystemServer.main()` **之前**，
反射改 `android.app.ActivityManager` 的 `IActivityManagerSingleton.mInstance`，
换成动态 `Proxy`（M7 已有成熟实现，直接复用思路）。

```
SSHOOK start
SSHOOK_SINGLETON=IActivityManagerSingleton
SSHOOK_PROXY_INSTALLED
SSHOOK calling SystemServer.main
SSHOOK_AMS_CALL handleApplicationWtf nargs=5
SSHOOK_AMS_CALL handleApplicationWtf nargs=5
```

**代理确实拦到了调用**（`ams_calls=2`），说明注入路径有效。

## 效果

| 指标 | 装代理前 | 装代理后 |
|---|---|---|
| `getContentProvider` SecurityException | 崩在这 | **不再出现** |
| timing | 89 | 85 |
| 最深阶段 | OnBootPhase_100 | OnBootPhase_100 |

timing 从 89 降到 85 不是退步——是因为 `handleApplicationWtf` 被我们的代理接住了，
WTF 不再上报给宿主，原本那几条 timing 日志随之消失。

## 新卡点：JNI 注册层

```
F DEBUG: Abort message: 'JNI DETECTED ERROR IN APPLICATION: mid == null
  in call to CallStaticObjectMethodV
  from android.os.IBinder com.android.server.display.DisplayControl.nativeGetPhysicalDisplayToken(long)'
```

调用栈（自下往上）：

```
#11 /system/framework/services.jar (DisplayControl.getPhysicalDisplayToken)
#08 /system/lib64/libandroid_servers.so (nativeGetPhysicalDisplayToken)
#07 /system/lib64/libandroid_runtime.so  (javaObjectForIBinder)
#06 /system/lib64/libandroid_runtime.so  (_JNIEnv::CallStaticObjectMethod)
#05 libart.so (art::JNI<false>::CallStaticObjectMethodV)
#04 libart.so (art::JavaVMExt::JniAbort)
```

**`javaObjectForIBinder(env, sp<IBinder>)` 找不到 `android.os.Binder` 的静态方法 ID。**
那个 `mid` 缓存在 `libandroid_runtime.so` 的 `gBinderOffsets` 里，
由 **`AndroidRuntime::startReg`** 在 JNI 注册阶段填充 ——
而 `startReg` 是 **zygote 在 `ZygoteInit.nativeZygoteInit` 里调用**的。
`app_process` 直启不经过 zygote，这条注册链就是缺的。

## 为什么这层不好绕

前两层都能用 Java 层反射解决：

- clns-1 命名空间 → 改 `/linkerconfig/ld.config.txt`
- `PackageWatchdog` 缺失 → 加 classpath
- `getContentProvider` → 换 `IActivityManager` 代理

但 `gBinderOffsets` 是 **C++ 里的静态结构体**，Java 层碰不到。
要补它只能：

1. 调用 `AndroidRuntime::startReg`（需要能 dlopen libandroid_runtime 的私有符号并构造 JNIEnv）
2. 或者走真正的 zygote fork（R122/R142 已证明可行，但需要 root + permissive/sepolicy）

## 结论

这轮把 R164 的失败链从 **3 段推进到 4 段**，每段都有决定性证据：

```
clns-1 命名空间        ✅ 已解（改 ld.config）
PackageWatchdog 缺失   ✅ 已解（加 crashrecovery jar）
getContentProvider     ✅ 已解（装 IActivityManager 代理）
gBinderOffsets mid     ❌ 卡在 C++ 静态结构，Java 层无解
```

**`app_process` 直启 system_server 的上限就在这里。**
R186 已定的路线 B（无 root 单应用虚拟化）不受影响 —— 这条线本来只是上限探索。

## 文件

- `harness/svcprobe/SsHook2.java`（AMS 代理注入 + SystemServer 启动）
