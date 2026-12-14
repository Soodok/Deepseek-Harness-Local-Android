# Typeface 全 null 是**所有**模拟器镜像共性，与本机基线两处事实修正

日期：2026-12-10　设备：emulator-5570（android-34）、emulator-5580（android-36）

## 一、先纠正我自己的两处错记

| 之前写的 | 实测 |
|---|---|
| `emulator-5570` 是 dsh34 / Android 16 / SDK 36 | **Android 14 / SDK 34**（`getprop ro.build.version.sdk` = `34`，`ro.build.version.release` = `14`） |
| Typeface null 是「这个模拟器镜像」的缺陷 | **android-34 与 android-36 两个镜像都同样 null**，见下 |

ABI 两者都是 `x86_64`，镜像都是 `google_apis`。

## 二、两个镜像的对比实验

同一个 `TfProbe` dex，分别在两台上跑：

```
emulator-5570  (android-34 / SDK 34)
  BEFORE DEFAULT=null / DEFAULT_BOLD=null / SANS_SERIF=null / SERIF=null / MONOSPACE=null
  CREATE ERR java.lang.reflect.InvocationTargetException
  Assertion failed: src == nullptr && gDefaultTypeface == nullptr   -> Aborted

emulator-5580  (android-36 / SDK 36)
  BEFORE DEFAULT=null / DEFAULT_BOLD=null / SANS_SERIF=null / SERIF=null / MONOSPACE=null
  CREATE ERR java.lang.reflect.InvocationTargetException
  Assertion failed: src == nullptr && gDefaultTypeface == nullptr   -> Aborted
```

**两台的输出逐字相同。**

## 三、这意味着什么（改判）

原来我把 Typeface null 归为「模拟器镜像的环境缺陷」。两镜像同现说明它不是某台机器的问题，
更可能是 **`app_process` 直启路径本身缺一段 native 初始化** —— 与 R164 撞到的
`gBinderOffsets mid == null` 属于同一类：**绕过 zygote 就少了进程级 native 状态**。

（此为**推测，未验证**。要证实需要对比 zygote fork 出来的进程里 Typeface 是否非 null —— 
R122/R142 的 zygote 通道可以试，但那需要 root。）

## 四、对 R233 的影响

R233 的判据「多 Activity 跳转」需要 Activity 真正创建，创建过程会碰 Typeface。
所以：

- **真机 PLZ110 上已达成**（`LAUNCH_NEWACT ok` + `mActivities size=1`，提交 ff0caac8）
- **所有已测模拟器都不可验证**（android-34 与 android-36 都 null）

结论不变（部分，真机达成），但执行域的表述要改：
不是「某台模拟器坏了」，而是「**这套 app_process 直启方案在模拟器上缺少 Typeface 所需的 native 状态**」。

## 五、环境清理

- 实验结束后 `emulator-5580` 已 `adb emu kill`
- `emulator-5570` 保留（持有 `/data/local/tmp/ld.config.safe.bak` 等基线文件）

## 文件

- `harness/svcprobe/TfProbe.java`（探针源码）
- `harness/svcprobe/outC/classes.dex`（3596 字节）
