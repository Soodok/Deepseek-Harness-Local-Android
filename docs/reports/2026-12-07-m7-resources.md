# M7 第二步：加载真实 APK 的资源（无 root）

日期：2026-12-07　设备：Android 14 x86_64 模拟器　身份：shell（uid 2000）

## 做法（关键在「往系统 Resources 的 AssetManager 里加路径」）

```java
AssetManager am = Resources.getSystem().getAssets();
Method m = AssetManager.class.getMethod("addAssetPath", String.class);
int cookie = (Integer) m.invoke(am, apkPath);
int id = Resources.getSystem().getIdentifier("app_name", "string", pkg);
String label = Resources.getSystem().getString(id);
```

`addAssetPath` 是 @hide，必须反射调用（android.jar 里没有它）。

## 结果

```
=== BasicDreams
A: addAssetPath=2
A: id=0x7f050000
A: app_name=Basic Daydreams
```

**拿到了 APK 里真实的字符串资源** `Basic Daydreams`，说明：

- AssetManager 能打开并挂载真实 APK 的资源表；
- `getIdentifier` + `getString` 的解析链路完整（表头、string pool、资源映射都正确）。

## 边界（实测）

| APK | 资源查询结果 |
|---|---|
| BasicDreams | ✅ `app_name` → `Basic Daydreams` |
| Settings（SettingsGoogle.apk）| `app_name` → id=0（该包没有同名资源或资源名不同，属正常）|

结论：机制可用，具体资源名要按包查；不是所有包都有 `app_name`。

## 为什么这个结果重要

Activity 起来之前需要三件东西：类（已通）、资源（本轮通）、Context/AMS（未通）。
资源和类都可以在**普通 shell 身份**下拿到，说明 M7 的前半段完全不需要 root。

## 下一步

1. 构造 `Resources` 实例（而不是复用系统 Resources），这样才能拿到目标 APK 自己的配置（dpi/语言）；
2. `Context` 的最小实现（`ContextImpl` 或自建 `ContextWrapper`）；
3. 与自建 servicemanager 对接，让 Activity 的 AMS 调用落到我们自己的实现。
