# M7 真机非 root 复测：假 AMS 走到 bindApplication，卡在厂商厂商钩子（SIGBUS）

日期：2026-12-08　设备：真机 PLZ110（OPPO / arm64 / SDK 36）　非 root　域：`u:r:runas_app:s0`

## 一、结论

```
能到：SINGLETON_FIELD → PROXY_INSTALLED → attachApplication → ATTACH impl →
      LOADEDAPK_INJECTED → BIND invoke start (29 args)
卡在：ActivityThread$ApplicationThread.bindApplication 内部的厂商钩子链
      → Fatal signal 7 (SIGBUS) in nativeGetOplusState
```

**不是我们的代码错，是 OPPO 的 framework 扩展在 bindApplication 里做了必须先有真实 zygote 进程状态才能过的读取。**

## 二、为什么这次能跑起来（前几轮不行）

两个前提必须同时满足，缺一个都会 abort：

| # | 条件 | 不满足时 |
|---|---|---|
| 1 | **dex 无任何写位**（`chmod 444`）| `SecurityException: Writable dex file … is not allowed` → Aborted |
| 2 | **`ANDROID_DATA` 指到 App 私有目录** | `Error changing dalvik-cache ownership : Permission denied` → Aborted |

第 1 条是本轮新查明的（详见 `2026-12-08-r112b-dex-loaded.md`）：ART 拒绝加载任何带写位的 dex，连 644 都不行；而 `adb push` + `run-as cat >` 产物默认是 666。

## 三、走到哪一步（逐阶段实测）

```
SINGLETON_FIELD=IActivityManagerSingleton
PROXY_INSTALLED
MAIN calling ActivityThread.main
AMS_CALL attachApplication nargs=2
PERF attach t=5ms rss=172000KB
ATTACH impl=android.app.ActivityThread$ApplicationThread
CB_METHOD bindApplication params=29 (…)
CB_DESC android.app.IApplicationThread
CB_QLI android.app.ActivityThread$ApplicationThread
AI pkg=com.android.dreams.basic cls=android.app.Application src=/system/app/BasicDreams/BasicDreams.apk
FD_PREPARED memfd=java.io.FileDescriptor@5533a52
LOADEDAPK_INJECTED pkg=com.android.dreams.basic includeCode=true baseLoader=ours
BIND invoke start (29 args)
```

**在真机非 root 下，假 AMS 的代理安装 / attach / LoadedApk 注入全部成功。**
这比之前所有 M7 验证（模拟器 root 域）更严苛的环境。

## 四、三个必须修的参数问题（逐个实测）

### 4.1 SDK 36 的 bindApplication 有 **29** 个参数

模拟器 SDK 33 时是 26 个，真机 SDK 36 多了 3 个：

```
…long[], long[], SharedMemory, FileDescriptor, long, long
                 ^^^^^^^^^^^^^^  ^^^^^^^^^^^^^^
```

### 4.2 FileDescriptor 传 null → NPE

```java
java.lang.NullPointerException: Attempt to invoke virtual method
'int java.io.FileDescriptor.getInt$()' on a null object reference
  at ApplicationSharedMemory.fromFileDescriptor(ApplicationSharedMemory.java:122)
```

### 4.3 借别人的 fd → fdsan abort

第一版我借用 `new FileInputStream("/dev/null").getFD()` 的 raw fd：

```
fdsan: attempted to close file descriptor 64, expected to be unowned,
       actually owned by FileInputStream 0xec01742
```

即使把它存进静态字段防止 GC，**框架侧关闭这个 fd 时 fdsan 依然认为不属于自己**。

### 4.4 `/dev/null` 的 fd → mmap 失败

```
RuntimeException: Failed to mmap shared memory: No such device
  at ApplicationSharedMemory.nativeMap(Native Method)
```

因为 `fromFileDescriptor` 会 **mmap** 这个 fd，普通文件不支持。

### 4.5 正解：`Os.memfd_create` + `ftruncate`

```java
fd = android.system.Os.memfd_create("dsh-asm", 0);
android.system.Os.ftruncate(fd, 4096);
```

→ `FD_PREPARED memfd=java.io.FileDescriptor@5533a52`，**过了 mmap 这一关。**

## 五、最后那堵墙：厂商钩子

```
F libc    : Fatal signal 7 (SIGBUS), code 2 (BUS_ADRERR),
            fault addr 0x7c3edecc78 in tid 12600 (re-initialized>)

F DEBUG   : #00 nativeGetOplusState(long, unsigned char)+24   ← /system/lib64/libandroid_runtime.so
F DEBUG   : #06 OplusFeaturesCache.<init>+70                  ← oplus-framework.jar
F DEBUG   : #08 OplusActivityThreadExtImpl.setFeaturesCache+14 ← oplus-framework.jar
F DEBUG   : #09 ActivityThread$ApplicationThread.bindApplication+500
            ← /system/framework/arm64/boot-framework.oat
```

链是：

```
bindApplication（框架）
  → OplusActivityThreadExtImpl.setFeaturesCache（OPPO 扩展）
    → new OplusFeaturesCache()
      → nativeGetOplusState()   ← SIGBUS（读一块只有真进程才有映射的内存）
```

## 六、判决

| 项 | 判决 |
|---|---|
| M7 假 AMS 在真机非 root 下能启动 | ✅ **能**（attach + 注入全部通过）|
| 能完成 bindApplication | ❌ **不能，卡在厂商钩子 SIGBUS** |
| 是我们代码的问题吗 | ❌ 不是（崩溃帧全在 `oplus-framework.jar` 与 `libandroid_runtime.so`）|
| 非 root 能绕过吗 | **未验证**（需要给 `nativeGetOplusState` 提供合法状态，机制未查明）|

## 七、与之前 M7 结论的关系

| 环境 | M7 结果 |
|---|---|
| 模拟器 / root / su 域 | ✅ 完整跑通（Application 生命周期、资源解析、10 分钟稳定）|
| **真机 / 非 root / app 域** | ⚠️ **到 bindApplication，卡厂商钩子** |

**这不算 M7 倒退，而是暴露了「模拟器没有厂商扩展」这一盲区。**

## 八、可复现

```sh
PKG=app.dsh.runtime
D=/data/user/0/$PKG/files
run-as $PKG rm -f $D/amshook.dex
run-as $PKG sh -c "cat > $D/amshook.dex" < /data/local/tmp/amshook.dex
run-as $PKG chmod 444 $D/amshook.dex          # 必须无写位
run-as $PKG rm -rf $D/dalvik-cache; run-as $PKG mkdir -p $D/dalvik-cache
logcat -c
run-as $PKG sh -c "ANDROID_DATA=$D HAPP_CLASS=android.app.Application \
  CLASSPATH=$D/amshook.dex timeout 20 app_process /system/bin AmsHook \
  > $D/m7.log 2>&1"
```

## 九、一个操作坑（本轮浪费了三轮）

`chmod 444` 之后再用 `run-as cat >` 覆盖，**静默写不进去**，文件大小不变。
我推了新 dex（17908 字节）却一直加载旧的（16760），报错也停在旧位置。

**正确顺序：`rm` → `cat >` → `chmod 444`。**
判据：每次跑之前打印 `ls -l` 与预期字节数对比。
---

## 更正（2026-12-08 16:45）

**本文件第三节以下的判断是错的，已由 R247 推翻。**

| 本文件原判断 | 实际 |
|---|---|
| 「卡在厂商钩子，需要真实 zygote 状态」| **不是**。`BUS_ADRERR` = 地址已映射但背后无页，是我给的共享内存只有 4KB |
| 「不是我们的代码错」| 错的是**我们传的参数**（memfd 大小），不是厂商代码，但也不是「无解」 |
| R247 = 部分 | **R247 = done**（改成 1MB 后 13 项三连绿）|

正确文档：`docs/reports/2026-12-08-r247-m7-real-device.md`。

保留本文件是为了记录这次误判——**崩溃栈指在系统代码里，不等于系统代码有问题**。
