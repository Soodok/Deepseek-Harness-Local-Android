# R233 执行域判定：模拟器 Typeface 在 native 层就不可用

日期：2026-12-10　设备：emulator-5570（Android 16 / SDK 36 / dsh34 AVD）

## 探针 `harness/svcprobe/TfProbe.java`

三件事：①读 `Typeface` 五个静态字段 ②尝试 `Typeface.create("sans-serif", 0)` ③如果成功就反射写回字段

## 输出

```
BEFORE DEFAULT=null
BEFORE DEFAULT_BOLD=null
BEFORE SANS_SERIF=null
BEFORE SERIF=null
BEFORE MONOSPACE=null
CREATE ERR java.lang.reflect.InvocationTargetException
AFTER DEFAULT=null
...
Assertion failed: src == nullptr && gDefaultTypeface == nullptr
```

## 决定性的一条

```
Assertion failed: src == nullptr && gDefaultTypeface == nullptr
```

这是 **native 层的断言失败**（来自 `Typeface.cpp` 一类的 C++ 代码），不是 Java 异常。
意思是：`Typeface.create()` 走到 native 时，发现 `gDefaultTypeface` 为 null —— 
**这个模拟器镜像里字体配置根本没被加载**。

## 与「缺字体文件」的区别

之前查过：

- `/system/fonts` 有 **208 个文件**
- `/system/etc/fonts.xml` 存在

所以不是文件缺失，是 **native 层初始化路径没跑起来**。

## 0 次成功修正的尝试

三种办法都失败：

| 办法 | 结果 |
|---|---|
| 直接读字段 | 五个全 null |
| `Typeface.create("sans-serif", 0)` | 抛 `InvocationTargetException`，底层是 native 断言 |
| 反射去掉 final 写 `ENABLE_LAZY_TYPEFACE_INITIALIZATION=false` | 写入成功但 `DEFAULT` 仍 null（`<clinit>` 已执行完）|

## 结论

**R233（多 Activity 跳转）不能在模拟器上验证。**

它在模拟器上会红，但**红的原因是环境缺陷，不是实现缺陷**。
按判据纪律，这必须标**执行域**，不能当判据失败。

R233 的验证只能在真机上做（真机 PLZ110 曾跑出 `LAUNCH_NEWACT ok` + `mActivities size=1`，见提交 ff0caac8）。

## 复现

```sh
adb push harness/svcprobe/outC/classes.dex /data/local/tmp/tfprobe.dex
adb shell chmod 644 /data/local/tmp/tfprobe.dex
adb shell su 0 app_process -Djava.class.path=/data/local/tmp/tfprobe.dex /system/bin TfProbe
```
