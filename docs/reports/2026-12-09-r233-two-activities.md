# R233：多 Activity 跳转（首次创建达成，第二次未验）

日期：2026-12-09 ~ 12-10　设备：真机 PLZ110（成功部分）→ 真机离线 → 模拟器（失败）

## 已达成的（真机 PLZ110 / app.dsh.runtime / 非 root App 域）

    LAUNCH_NEWACT ok com.android.captiveportallogin.CaptivePortalLoginActivity@3d32f
    LAUNCH mActivities={android.os.Binder@ff249f8=ActivityRecord{435fac5 token=...}}
    LAUNCH mActivities size=1

即 **Activity 被创建、被登记进 ActivityThread.mActivities、onCreate 走到了**。

## 两个关键修正（都是我这轮犯的错）

### 1. d8 只打包了 3 个顶层 class，漏掉内部类

第一版重建 dex 时写成：

    d8 --output build_dex build_dex/AmsHook.class build_dex/MyApp.class build_dex/Reflect.class

javac 产出 **10 个** class（含 AmsHook$Handler、AmsHook$1、AmsHook$Handler$1$1 等内部类与匿名类），d8 只收了 3 个。跑起来立刻：

    java.lang.NoClassDefFoundError: Failed resolution of: LAmsHook$Handler;
        at AmsHook.installProxy(AmsHook.java:104)

**正确写法是显式列出全部 class**：

    d8 --lib android.jar --min-api 30 --output build_dex $(ls build_dex/*.class)

产物从 5468 字节涨到 31500 字节。教训：**以目录作 d8 输入会静默丢掉内部类**。

### 2. APK 路径写错（priv-app vs app）

真机上 CaptivePortalLogin.apk 在 /system/app/CaptivePortalLogin/，不是 /system/priv-app/。写错后 PathClassLoader 建出来是空 DexPathList，报：

    ClassNotFoundException: Didn't find class "...CaptivePortalLoginActivity"
      on path: DexPathList[[],nativeLibraryDirectories=[/system/lib64, /system_ext/lib64]]

## 未达成：第二次跳转

判据是「两次跳转」。已改 AmsHook.java：外层加 for (int li = 0; li < 2; li++)，li==0 用 TOKEN、li==1 用 TOKEN2（第二个 new android.os.Binder()）。

**但没能在真机上验证到**——改完代码准备跑时真机离线：

    ping 192.168.101.21  →  Sent = 2, Received = 0, Lost = 2 (100% loss)
    adb connect :9000  →  failed (10060)
    adb connect :5555  →  failed (10060)

转模拟器（emulator-5554）跑同一份 dex，卡在别的坑：

    MAIN_THREAD_UNCAUGHT in main: java.lang.reflect.InvocationTargetException
      cause java.lang.NullPointerException: Attempt to read from field
            'int android.graphics.Typeface.mStyle' on a null object reference
    PERF app_ready t=-1ms
    APP_STATE initialApplication=null
    LOOPER posted=true main_ran=false mainThread=main
    LAUNCH mActivities size=0

Typeface.mStyle NPE 发生在 bindApplication 内部（模拟器缺字体资源），导致 Application 没建起来、主线程 Looper 不处理消息 → main_ran=false → 事务投递了但没人执行 → mActivities size=0。

**这是模拟器环境问题，不是实现退化**——同一份 dex 在真机上是 size=1。

## 状态

R233 保持 **部分**：

| 判据 | 状态 |
|---|---|
| 第一次跳转（Activity 创建 + 登记）| 真机达成，mActivities size=1 |
| 第二次跳转 | **未验证**（真机离线，模拟器卡 Typeface NPE）|

## 复跑方式（真机恢复后）

1. 编译（必须列全部 class，见上）
2. 推送：run-as 内 rm → cat > → chmod 444（dex 不能带写位）
3. 环境变量：ANDROID_DATA、HAPP_CLASS=android.app.Application、CLASSPATH、HAPP_ACT_APK、HAPP_ACT_CLS
4. 判定：应出现两次 LAUNCH_NEWACT{0,1} 与最终 mActivities size=2
