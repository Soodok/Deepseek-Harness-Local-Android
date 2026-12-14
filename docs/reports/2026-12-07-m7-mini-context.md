# M7 第五步：最小 Context 桩 + APK 的 PathClassLoader（无 root）

日期：2026-12-07　身份：shell（uid 2000）

## 做了什么

`MiniContext extends ContextWrapper`（base 传 null，按需 override），提供：

| 能力 | 实现 |
|---|---|
| `getAssets()` | 自己 new 的 AssetManager（已 addAssetPath 目标 APK）|
| `getResources()` | 独立 Resources（AssetManager + DisplayMetrics + Configuration）|
| `getPackageName()` | 从 AndroidManifest 解析出的包名 |
| `getClassLoader()` | **`new PathClassLoader(apk, 宿主 loader)`** |
| `getApplicationContext()` | 返回自身 |
| `getSystemService(name)` | 返回 null 并打印（后续接我们自己的实现）|

## 实测输出

```
packageName=com.android.dreams.basic
density=440
app_name -> Basic Daydreams
classloader=PathClassLoader[DexPathList[[zip file "/system/app/BasicDreams/BasicDreams.apk"],
                           nativeLibraryDirectories=[/system/lib64, /system_ext/lib64]]]
LOADED via apk loader: com.android.dreams.basic.Colors super=android.service.dreams.DreamService
```

四条同时成立：包名、资源、density、**通过 APK 的 PathClassLoader 加载出目标类的父类链**。

## 为什么这一步关键

之前加载类是「多入口 classpath 」——能用，但 Activity 需要的是**APK 自己的 ClassLoader**，
因为：

1. 系统会通过 `ClassLoader` 判断类归属（`getClassLoader()` 不等会抛 `ClassNotFoundException` 或类型不匹配）；
2. `PathClassLoader(apk)` 同时提供 `nativeLibraryDirectories`，JNI 库才能被找到。

## 仍然缺的

- `ContextImpl` 里那一大堆真实实现（`getPackageManager()`、`getSharedPreferences()`、`getFilesDir()` 等）；
- AMS / PMS / WMS 的 binder 端；
- Activity 生命周期需要的 `ActivityThread`。
