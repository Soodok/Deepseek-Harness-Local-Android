# M7 第三步：拿到「独立」的 Resources 实例（无 root）

日期：2026-12-07　设备：Android 14 x86_64　身份：shell（uid 2000）

## 为什么要独立实例

复用 `Resources.getSystem()` 只能验证「资源表读得出来」，
但 Activity 需要的是**绑定到目标 APK 的、带自己 DisplayMetrics/Configuration 的** Resources。

## 关键发现：真实的构造器签名（设备实测打印）

```
-- Resources ctor:
   []
   [AssetManager, DisplayMetrics, Configuration]      ← 就是它
   [ClassLoader]
-- ResourcesImpl ctor:
   [AssetManager, DisplayMetrics, Configuration, DisplayAdjustments]
```

网上老代码用的 `Resources(AssetManager, String[], String[], ClassLoader, ResourcesImpl)` 在 Android 14 上**已不存在**；
`ResourcesImpl` 四参构造要求 `DisplayAdjustments` 非空（传 null 会 NPE）。

## 可用的写法

```java
AssetManager am = AssetManager.class.getDeclaredConstructor().newInstance();
AssetManager.class.getMethod("addAssetPath", String.class).invoke(am, apkPath);
DisplayMetrics dm = new DisplayMetrics();
dm.setTo(Resources.getSystem().getDisplayMetrics());
Configuration cfg = new Configuration(Resources.getSystem().getConfiguration());
Constructor<Resources> c = Resources.class.getDeclaredConstructor(
        AssetManager.class, DisplayMetrics.class, Configuration.class);
c.setAccessible(true);
Resources res = c.newInstance(am, dm, cfg);
```

## 实测结果

```
addAssetPath=2
env: density=440 locale=en_US
id=0x7f050000
app_name=Basic Daydreams
```

三件事同时成立：

1. AssetManager 绑定的是**目标 APK**（不是系统）；
2. 实例带有自己的 `DisplayMetrics`（density=440）与 `Configuration`（en_US）；
3. 资源解析正确（真实字符串 `Basic Daydreams`）。

## 至此 M7 的地基

| 能力 | 状态 |
|---|---|
| 加载 APK 的类 | ✅ 无 root |
| 加载 APK 的资源（系统 Resources）| ✅ 无 root |
| 加载 APK 的资源（独立实例）| ✅ 无 root（本轮）|
| Context / AMS | ❌ 未做 |
