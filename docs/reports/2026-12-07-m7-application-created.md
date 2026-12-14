# M7 第十二步：Application 真的被创建了（无 root）

日期：2026-12-07　身份：shell(uid 2000)，无 root

## 结果（一次跑满）

```
PROXY_INSTALLED
MAIN calling ActivityThread.main
AMS_CALL attachApplication nargs=2
ATTACH impl=android.app.ActivityThread$ApplicationThread
CB_METHOD bindApplication params=26 (...)
BIND invoke start (26 args)
BIND returned OK
AMS_CALL checkPermission nargs=3
AMS_CALL checkPermission nargs=3
AMS_CALL finishAttachApplication nargs=1
APP_STATE initialApplication=android.app.Application@2b8ed4c class=android.app.Application
```

**`mInitialApplication` 是个真正的 `android.app.Application` 实例**，没有崩溃、没有 root。

## 排除的六个坑（按出现顺序）

| # | 报错 | 原因 | 修法 |
|---|---|---|---|
| 1 | `ProviderInfoList.getList()` on null | 该参数不能传 null | `ProviderInfoList.fromList(new ArrayList())` |
| 2 | `ProviderInfoList.of` NoSuchMethod | 方法名不是 of | 反射 dump 后确认是 `fromList(List)` |
| 3 | `CompatibilityInfo.hasOverrideScaling()` on null | 不能传 null | `CompatibilityInfo.DEFAULT_COMPATIBILITY_INFO` |
| 4 | `AppCompatCallbacks.<init>` 取 null 数组长度 | `long[]` 参数一直是 null | **`long[].class.getName()` 是 `[J` 不是 `long[]`**，分支判断写错 |
| 5 | `IllegalArgumentException: locales is empty` | `new Configuration()` 没有 locale | `new Configuration(Resources.getSystem().getConfiguration())` |
| 6 | `Unable to get package info for X` | 包里没有这个包名 | 用**已安装**包名（com.android.dreams.basic）+ 它的 APK 路径 |

第 4 条最隐蔽：参数表里看着是 `long[]`，`Class.getName()` 返回的是 `[J`，
所以我的 `n.equals("long[]")` 分支永远不命中，参数一直是 null，而报错却发生在三层调用之后。

## 现在能做什么

- 进程内有 `ActivityThread` 完整跑起来（Looper 已就绪）；
- `Application` 实例已创建；
- `finishAttachApplication` 已回调；
- 全程 uid 2000、无 root、Enforcing。

## 下一步

1. 让 Application 换成**我们自己的类**（`ai.className` 指向自研 dex 里的类），验证「加载自己的代码」；
2. 之后走 `scheduleTransaction` 拉起 Activity（ClientTransaction 构造）。
