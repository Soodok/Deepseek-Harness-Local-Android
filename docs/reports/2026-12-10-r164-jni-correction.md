# R164 归因更正：JNI 注册**是**完成的，缺的是 `javaObjectForIBinder` 缓存的那一个 method ID

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## ★ 推翻我上一轮的结论

上一轮我写：

> `gBinderOffsets` 由 `AndroidRuntime::startReg` 在 zygote 路径填充，`app_process` 直启不经过 → Java 层无解

**这个推断是错的。** JNI 注册其实发生了。

## 探针 `harness/svcprobe/BinderProbe.java`

```java
android.os.Binder.getCallingUid();
android.os.Binder.getCallingPid();
android.os.Binder.clearCallingIdentity();
```

输出：

```
BINDER_CLASS=class android.os.Binder
getCallingUid OK
getCallingPid OK
clearCallingIdentity OK
BINDERPROBE_DONE
```

**这三个全是 native 方法**，由 `register_android_os_Binder` 注册。能调通就说明注册表跑过了、
`AndroidRuntime::startReg` 执行了。所以「绕过 zygote 导致 JNI 没注册」这条不成立。

## 另一条实测：`android.os.Binder` 没有 `getOrCreate`

把 `Binder` 的全部 static 方法（不分可见性）打出来：

```
allowBlocking allowBlockingForCurrentThread blockUntilThreadAvailable checkParcel
clearCallingIdentity clearCallingWorkSource copyAllowBlocking defaultBlocking
defaultBlockingForCurrentThread disableStackTracking enableStackTracking flushPendingCommands
getCallingPid getCallingUid getCallingUidOrThrow getCallingUidOrWtf getCallingUserHandle
getCallingWorkSourceUid getNativeBBinderHolder getNativeFinalizer getThreadStrictModePolicy
getTransactionTracker hasExplicitIdentity isDirectlyHandlingTransaction isProxy
joinThreadPool restoreCallingIdentity restoreCallingWorkSource setCallingWorkSourceUid
setDumpDisabled setHeavyHitterWatcherConfig setObserver setProxyTransactListener
setThreadStrictModePolicy setWarnOnBlocking setWorkSourceProvider withCleanCallingIdentity
```

**没有 `getOrCreate`。**

## 顺带排除一个误读

`strings /system/lib64/libandroid_runtime.so | grep -i getOrCreate` 有 2 条命中，看起来像是「库里有这个方法名」，
但那两条其实是：

```
_ZN7android8hardware23getOrCreateCachedBinderEPNS_4hidl4base4V1_05IBaseE   <-- HIDL，无关
getOrCreateSystemServerClassLoader                                       <-- ClassLoader，无关
```

**是子串命中，不是 Binder 的方法名。** grep -c 得到的 2 不能当证据——这是同一天里第三次在「计数」上翻车。

## 现在能确定的和不能确定的

| 已确定 | 依据 |
|---|---|
| JNI 原生方法注册完成 | `getCallingUid/Pid/clearCallingIdentity` 三个 native 方法全部返回 OK |
| `javaObjectForIBinder` 里 `mid == null` | abort message 原文 + 完整调用栈 |
| `android.os.Binder` 无 `getOrCreate` 静态方法 | 全量 static 方法枚举 |
| 库里那两条 `getOrCreate` 是无关符号 | 完整符号名 |

| 仍未确定 | 说明 |
|---|---|
| `javaObjectForIBinder` 具体要的是哪个方法名 | 未从二进制/符号里定位到 |
| 为什么这个 mid 是 null | 是查找失败、还是注册时用了非致命查找，未查明 |

## 为什么这条更正重要

按旧结论，下一步是「必须走 zygote fork」；
按新证据，**JNI 层是通的**，问题收窄到 `javaObjectForIBinder` 的一个 method ID。
这是两个不同量级的任务——前者要 root + 改 sepolicy，后者只是一个符号查找。

后续可做（本轮未做）：

1. 反汇编 `javaObjectForIBinder`，看它 `CallStaticObjectMethodV` 之前从哪个偏移取 mid
2. 在 `int_register_android_os_Binder` 里对照同一偏移的赋值语句
3. 用 `gdb`/`lldb` 在 abort 点看 `gBinderOffsets` 各字段的实际值

## 附带：第 4 次踩同一个 d8 坑

第一版探针只编译了 `BinderProbe.class` 进 dex，漏了 `BinderProbe$1/$2/$3`（匿名内部类），
运行时 `NoClassDefFoundError: LBinderProbe$1;`。
正确写法：`d8 --output out $(ls out/*.class)`，必须列出**全部** class。

（R233 那次是不列内部类，这次又是不列内部类。这条应写进门禁 checklist。）
