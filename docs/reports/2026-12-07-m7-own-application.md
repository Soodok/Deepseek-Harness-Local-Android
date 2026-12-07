# M7 第十四步：用自己的类造出 Application 实例（无 root）

日期：2026-12-07　身份：shell(uid 2000)，无 root

## 结果

```
MYAPP_CTOR
MYAPP_INSTANCE MyApp@66fb8f1 class=MyApp pkg=com.android.dreams.basic
```

`MyApp`（我们 dex 里的类）被 framework 的 `LoadedApk.makeApplication()` 实例化出来，
Context 的包名解析为 com.android.dreams.basic。

## 两个关键参数（少一个都不行）

### 1. `mIncludeCode` 必须是 true

上一轮实测：ActivityThread 自己造的 LoadedApk 里 `mIncludeCode=false`，
所以 APK 根本没被加进 classloader：

```
CL loadedApk.cl=PathClassLoader[DexPathList[[]]] parent=BootClassLoader
   | mAppDir=/system/app/BasicDreams/BasicDreams.apk
   | mIncludeCode=false
```

自己造 LoadedApk 时用 7 参构造器显式传 `includeCode=true`。

### 2. `nativeLibraryDir` 不能是 null

第一次自己造时崩在：

```
java.lang.NullPointerException
  at java.io.File.<init>
  at dalvik.system.DexPathList.addNativePath
  at android.app.ApplicationLoaders.addNative
  at android.app.LoadedApk.createOrUpdateClassLoaderLocked
```

补 `ai.nativeLibraryDir = "/system/lib64"` + `ai.dataDir` + `flags |= 0x4 (FLAG_HAS_CODE)` 后通过。

### 3. baseLoader 传我们自己的 classloader

`LoadedApk(ActivityThread, ApplicationInfo, CompatibilityInfo, ClassLoader, boolean, boolean, boolean)`
第 4 参传 `AmsHook.class.getClassLoader()`，这样我们的 dex 才在父子链上，`MyApp` 才找得到。

## 还没做的

`MYAPP_ON_CREATE` 没有打印——`makeApplication(forceDefault, instrumentation=null)` 时
framework 不会自动调 `onCreate()`（只有传了 Instrumentation 才走 callApplicationOnCreate）。
下一轮可以直接手动调 `app.onCreate()`，或者造一个 Instrumentation 传进去。

## 更新（同日补测）

已补测（2026-12-07 14:14，同机同命令）：

```
MYAPP_CTOR
MYAPP_ON_CREATE pkg=com.android.dreams.basic
MYAPP_ONCREATE_CALLED
MYAPP_INSTANCE MyApp@de9a4e8 class=MyApp pkg=com.android.dreams.basic
APP_CTX pkg=com.android.dreams.basic res=android.content.res.Resources@8dbe1ef
APP_CTX app_name id=0x7f050000 value=Basic Daydreams
```

构造器 → onCreate（包名正确）→ 实例可用，Application 生命周期入口完整走通。
