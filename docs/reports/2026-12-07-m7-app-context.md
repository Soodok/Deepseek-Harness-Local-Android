# M7 第十三步：Application Context 可用（能读 APK 资源）；自定义 Application 受阻

日期：2026-12-07　身份：shell(uid 2000)，无 root

## 拿到的

```
BIND returned OK
APP_STATE initialApplication=android.app.Application@659f09b class=android.app.Application
APP_CTX pkg=com.android.dreams.basic res=android.content.res.Resources@7d4dcaa
APP_CTX app_name id=0x7f050000 value=Basic Daydreams
```

`mInitialApplication` 是真实的 Application 实例，它的 Context 能解析出 BasicDreams 应用名。

## 受阻的：自定义 Application 类加载不到

把 `appInfo.className` 改成我们 dex 里的 `MyApp` 后：

```
Unable to instantiate application MyApp package com.android.dreams.basic:
java.lang.ClassNotFoundException: Didn't find class "MyApp" on path:
  DexPathList[[], nativeLibraryDirectories=[null, /system/lib64, /system_ext/lib64]]
```

关键实测（成功那次里把 LoadedApk 的 classloader 打出来）：

```
CL loadedApk.cl=dalvik.system.PathClassLoader[DexPathList[[], ...]] parent=java.lang.BootClassLoader
BOUND appInfo src=/system/app/BasicDreams/BasicDreams.apk ... publicSrc=/system/app/BasicDreams/BasicDreams.apk
```

`appInfo.sourceDir` 是对的，但 LoadedApk 造出来的 classloader **dex 路径为空**，
而且 parent 是 `BootClassLoader`（不是 app_process 启动时那个含我们 dex 的 PathClassLoader）。
把 sourceDir 直接指向我们的 dex 文件，结果同样为空。

## 推测（未验证）

- LoadedApk 建 classloader 时用的是 `ClassLoader.getSystemClassLoader()`（app_process 下是 Boot），
  而 dex 路径没被加进去，可能和「非 zygote fork 出来的进程 / 没有 ActivityManager 分配的 bind 数据」有关；
- 也可能是 `mIncludeCode` 为 false（ApplicationInfo 缺某些标志位，如 FLAG_HAS_CODE / isSystemApp）。

## 已排除

- 不是包名问题（用已安装包名才走通前面所有步骤）；
- 不是 sourceDir 没设（BOUND 打印确认了）；
- 不是 dex 文件不可读（同路径下 AmsHook 自己就跑在它上面）。
