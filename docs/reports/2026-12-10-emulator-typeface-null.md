# R233 追因：模拟器上 Typeface 全 null（不是缺字体）

日期：2026-12-10　设备：emulator-5554（Android 16 / SDK 36 / AVD dsh36）

## 现象

同一份 amshook dex 在真机 PLZ110 上能到 `mActivities size=1`，在模拟器上却：

    MAIN_THREAD_UNCAUGHT in main: java.lang.reflect.InvocationTargetException
      cause java.lang.NullPointerException: Attempt to read from field
            'int android.graphics.Typeface.mStyle' on a null object reference
            in method 'android.graphics.Typeface android.graphics.Typeface.create(Typeface, int)'
    PERF app_ready t=-1ms
    APP_STATE initialApplication=null
    MYAPP_ERR ... at android.app.LoadedApk.makeApplicationInner(LoadedApk.java:1483)
    LOOPER posted=true main_ran=false mainThread=main
    LAUNCH mActivities size=0

## 排除：不是缺字体

    $ ls /system/fonts | wc -l
    208
    $ ls /system/etc/fonts.xml
    /system/etc/fonts.xml

字体文件齐全，fonts.xml 也在。

## 定位：Typeface 的静态字段全是 null

独立探针 TypeProbe2（`app_process -Djava.class.path=tf.dex /system/bin TypeProbe2`）：

    TF_DEFAULT=null
    TF_SANS=null
    TF_ERR=java.lang.NullPointerException: ... Typeface.mStyle on a null object reference

再 dump `Typeface` 的全部静态字段（TypeProbe3）：

    DECL BOLD = 1
    DECL BOLD_ITALIC = 3
    DECL DEFAULT = null            <-- 应为 Typeface 实例
    DECL DEFAULT_BOLD = null
    DECL DEFAULT_FAMILY = sans-serif
    DECL MONOSPACE = null
    DECL SANS_SERIF = null
    DECL SERIF = null
    DECL ENABLE_LAZY_TYPEFACE_INITIALIZATION = true

**结论：`Typeface` 类被加载了，但它的静态字体实例没有初始化。** `Typeface.create(Typeface, int)` 内部读 `base.mStyle` 直接 NPE。

## 尝试修复（失败）：强制关闭 lazy 初始化

AOSP 里有 `ENABLE_LAZY_TYPEFACE_INITIALIZATION`，理论上置 false 会让静态实例在 clinit 里就建好。它是 `static final boolean`，试着用反射去掉 FINAL 再写（TypeProbe4）：

    LAZY_BEFORE=true
    LAZY_AFTER=false      <-- 写入成功
    DEFAULT_NOW=null      <-- 但 DEFAULT 仍是 null

写入成功了但没用——`<clinit>` 早就跑完了，改字段不影响已经执行过的初始化。

## 为什么真机没有这个问题

真机 PLZ110 上同一份 dex 跑出 `mActivities size=1`，`Typeface` 正常。差异在 `app_process` 进程的图形栈初始化路径：模拟器（SDK 36 / swiftshader）需要 `libhwui` 的字体管理器完成初始化，而 `app_process` 直启没有走 Zygote 的 preload 流程，这条路在模拟器上走不通；真机的 `app_process` 能懒加载成功。

**未验证**：具体是哪一步（GraphicsEnvironment / FontManager / Skia 的初始化）没跑。只确认了「字段为 null」这一层。

## 影响

- 模拟器**不能**用来验证 R233 的 Activity 跳转 —— 会假红（报 `mActivities size=0`，但那不是投递失败，是 bindApplication 里 NPE 导致主线程 Looper 卡住）
- 真机**可以**，且已经达成第一次跳转
- 判据必须标注执行域：真机 = 有效证据，模拟器 = 环境缺陷，不能当失败

## 文件

- `harness/svcprobe/TypeProbe2.java`（Typeface.create 复现）
- `harness/svcprobe/TypeProbe3.java`（dump 全部静态字段）
- `harness/svcprobe/TypeProbe4.java`（尝试强制 eager 初始化）
