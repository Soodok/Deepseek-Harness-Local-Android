# M7 第十一步：Java 进程内假 AMS（attach 直接拿到 IApplicationThread 对象）

日期：2026-12-07　身份：shell(uid 2000)，无 root

## 换了一条更省事的路

前面在 C broker 里手拼 binder 线格式（handle 900、attach code=25、回调 PING）。
这轮改成**进程内 Java 方案**：把 `ActivityManager` 里的 `IActivityManager` 单例换成动态 `Proxy`，
`ActivityThread` 调用 `attachApplication` 时就直接进我们的 Java 代码，拿到的是**真正的 Java 对象**，不用解析线格式。

## 实现（harness/amshook/AmsHook.java）

```java
// 1. 找 ActivityManager 里类型为 android.util.Singleton 的静态字段
SINGLETON_FIELD=IActivityManagerSingleton
// 2. 用 Proxy 实现 android.app.IActivityManager（运行时反射加载，编译期不需要隐藏类）
// 3. 反射把 Singleton.mInstance 换成 Proxy
PROXY_INSTALLED
// 4. 调 ActivityThread.main()
```

## 实测输出

```
SINGLETON_FIELD=IActivityManagerSingleton
PROXY_INSTALLED
MAIN calling ActivityThread.main
AMS_CALL attachApplication nargs=2
ATTACH impl=android.app.ActivityThread$ApplicationThread
CB_METHOD scheduleTransaction params=1 (ClientTransaction,)
CB_ASBINDER android.app.ActivityThread$ApplicationThread@ba76c5e
```

**ActivityThread 真的把 `ApplicationThread` 交给了我们**（不是 BinderProxy，是同进程的真对象）。

## 抓到的 bindApplication 完整签名（26 参）

```
bindApplication(
  String, ApplicationInfo, String, String, ProviderInfoList, ComponentName,
  ProfilerInfo, Bundle, IInstrumentationWatcher, IUiAutomationConnection,
  int, boolean, boolean, boolean, boolean, Configuration, CompatibilityInfo,
  Map, Bundle, String, AutofillOptions, ContentCaptureOptions, long[],
  SharedMemory, long, long)
```

`scheduleTransaction(ClientTransaction)` 只有 1 个参数。

## 为什么这条路更好

| | C broker 路线 | 进程内 Java 路线 |
|---|---|---|
| 需要解析 binder 线格式 | 是（已踩很多坑）| **否** |
| 需要 root / permissive | 是（当前实验）| **否**（uid 2000 就跑通了）|
| 调用 bindApplication | 要手拼 26 个参数的 parcel | 反射直接调 |

## 下一步

1. 构造 26 个参数（ApplicationInfo 用 `new ApplicationInfo()` 填字段，ProviderInfoList 可先 null），
2. 反射调用 `bindApplication`，看 `Instrumentation` 是否初始化、Application 是否被创建；
3. 这一步通了，M7 的「Application 启动」就算真正落地。
