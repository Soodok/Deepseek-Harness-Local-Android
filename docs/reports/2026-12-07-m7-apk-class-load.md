# M7 第一步：在容器里加载真实 APK 的类（无 root）

日期：2026-12-07　设备：Android 14 x86_64 模拟器　执行身份：**shell（uid 2000，非 root）**

## 做法

一个 2 KB 的探针 dex（`LoadProbe`）+ 目标 APK 组成多入口 classpath：

```sh
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process -Djava.class.path=<harness.dex>:<target.apk> \
  /system/bin LoadProbe <类名>
```

## 结果（三条都是真实系统 APK）

```
=== BasicDreams.Colors
LOADED com.android.dreams.basic.Colors src=?
methods=9 super=android.service.dreams.DreamService
=== hello.apk -> Hello
LOADED Hello src=?
methods=1 super=java.lang.Object
=== Settings
settings_apk=/system_ext/priv-app/SettingsGoogle/SettingsGoogle.apk
LOADED com.android.settings.Settings src=?
methods=2 super=com.android.settings.SettingsActivity
```

三个类都加载成功，父类解析正确（`DreamService` / `SettingsActivity`）——说明 **APK 的 dex、资源无关的类元数据、父类链** 全部可用。

## 关键结论

1. **不需要 root**：整个流程在 uid 2000 下跑通。
2. **不需要 PMS**：`-Djava.class.path` 直接指 APK 即可加载其类。
3. `ProtectionDomain.getCodeSource()` 为 null（ART 从 dex 加载时没有 code source），所以探针里要判空——这是我自己第一版探针崩掉的原因。

## 尚未做的（M7 后续）

- 加载并**运行** Activity（需要 Context、Resources、AssetManager、WindowManager 等等）
- 资源加载（`Resources` 需要 `assets`/`res` 与 `ResourcesImpl`）
- 与我们的 binder/servicemanager 对接（Activity 启动要 AMS）
