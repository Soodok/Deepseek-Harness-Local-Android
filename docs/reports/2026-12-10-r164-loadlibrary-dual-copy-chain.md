# R164 因果链闭合：`System.loadLibrary("android_servers")` 在 clns-1 里又加载了一份库

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 一句话结论

`System.loadLibrary("android_servers")` 会在 **clns-1 命名空间**里再加载一份
`libandroid_runtime.so` + `libbinder.so`；这份副本的 `gBinderOffsets` 从未被初始化，
`libandroid_servers.so` 的 `nativeGetPhysicalDisplayToken` 用的正是它 → `mid == null` → abort。

## 证据一：加载那一刻，映射数 4 → 8

`harness/svcprobe/LibProbe.java` 在加载前后各数一次 `libandroid_runtime.so` 的映射行数：

```
LP start maps=4
BEFORE getService=BinderProxy
LOADED android_servers maps=8      <-- 加载后立刻变两份
LOADED android_runtime  maps=8
AFTER_LOAD getService=BinderProxy  <-- Java 侧仍然正常（走第一份）
LP_DONE maps=8
```

**触发点确定：就是 `android_servers` 的加载。**

## 证据二：两份库分属两个地址区，第二份与 android_servers 同区

`harness/svcprobe/LibProbe2.java` 加载前后 dump 相关映射：

```
--- BEFORE ---
756a5c010000 /system/lib64/libandroid_runtime.so     <-- 第一份（与 libart 同区）
756a61444000 /system/lib64/libbinder.so              <-- 第一份 binder

--- AFTER ---
75676157a000 /system/lib64/libandroid_runtime.so     <-- 第二份（新地址区）
756781a40000 /system/lib64/libandroid_servers.so     <-- 同区
756782524000 /system/lib64/libbinder.so              <-- 第二份 binder，也同区
756a5c010000 /system/lib64/libandroid_runtime.so     <-- 第一份仍在
```

**第二份 `libandroid_runtime.so` 与 `libandroid_servers.so`、第二份 `libbinder.so` 挤在 `7567…` 同一段**，
而第一份在 `756a…` 与 `libart.so` 同段。两个命名空间，各自一套。

## 为什么 Java 侧一直正常、只有 display 线程崩

| 调用者 | 用的哪份 | 结果 |
|---|---|---|
| Java 的 `ServiceManager.getService` | 第一份（ART 注册过 JNI） | 正常 |
| `libandroid_servers.so` 里的 `nativeGetPhysicalDisplayToken` | 第二份（clns-1 自己的副本） | `gBinderOffsets` 为空 → `mid == null` |

这解释了为什么我们的轮询线程一次 `POLLFAIL` 都没有——它根本没用那份坏副本。

## 证据三：强行在 boot 命名空间加载会撞另一种墙

`harness/svcprobe/LibProbe3.java` 反射调 `Runtime.loadLibrary0(null, "android_servers")`，
试图让它在 boot 命名空间加载（复用第一份库）：

```
LP3 start copies=4
MY_CL=dalvik.system.PathClassLoader[... dex file /data/local/tmp/libprobe3.dex ...]
PARENT_CL=java.lang.BootClassLoader@834087e
Unable to find class com/android/server/broadcastradio/hal1/Convert   <-- 崩在这
```

**boot 类加载器看不到 services.jar 里的类**，`libandroid_servers.so` 的 `JNI_OnLoad` 一注册就失败。

## 于是形成一个两难

| 加载到哪个命名空间 | 库副本 | 类可见性 |
|---|---|---|
| clns-1（默认行为） | **两份** ❌ | 能见 services.jar ✅ |
| boot | 一份 ✅ | **看不到 services.jar** ❌ |

两边各缺一样，这就是 `app_process` 直启 system_server 的真实边界。

## 下一步候选（未验证）

**候选 A：让 boot 类加载器也能看到 services.jar**
在启动参数里加 `--runtime-args -Xbootclasspath:...`（ART 的 append 形式），
使 `JNI_OnLoad` 的 `FindClass` 能找到 `com.android.server.*`。
若成功，android_servers 在 boot 命名空间加载 → 只有一份库 → `gBinderOffsets` 是初始化过的 → 不再 abort。

风险：services.jar 进 boot classpath 可能与 framework.jar 里的类冲突（重复定义）。
R136 曾测过「ART 不读追加的 BOOTCLASSPATH 环境变量」，但那是**环境变量**，不是 `-Xbootclasspath` 参数，两者不同。

**候选 B：让 clns-1 共享 default 的库**
`isolated = false` 已验证无效。可能还需 `additional.namespaces` 里的 `visible` 关系，未查清 clns 的创建参数。

## 方法论

定位这份拷贝只靠三件事，都不需要 root 之外的特殊工具：

1. **在进程里读 `/proc/self/maps`**（比外部采样稳，不存在采样时点问题——这是今天六次测量事故换来的教训）
2. **单变量**：只调一次 `System.loadLibrary`，前后各数一次
3. **看地址邻接**：同区的库属于同一命名空间，比猜快得多

第 1 条尤其值得记：之前我从外部 `sleep 0.6` 采样，失败三次；改成程序内部自己读 maps，一次就成。
**能自测就不要外部采样。**

## 候选 A 的一次尝试（未得出结论）

```sh
app_process --runtime-args -Xbootclasspath:/system/framework/services.jar \
  -Djava.class.path="$CP" /system/bin LibProbe3
```

输出：**空**，`RC=0`。

说明 `--runtime-args` 把后面的类名也当成 VM 参数吞了，程序根本没跑起来。
这不是「方案失败」，是**参数用法没搞对**——`app_process` 的 `--runtime-args` 语义需要先查清（类名与 VM 参数的顺序）。
记在这里，避免下次再当成结论。

对照组（不加该参数）仍是 `Unable to find class com/android/server/broadcastradio/hal1/Convert`，与之前一致。

## 候选 A 的三种参数写法全部行不通（负结果）

`app_process` 的用法是 `app_process [java-options] cmd-dir start-class-name [options]`，
但 `-Xbootclasspath:` 不属于它认的 `java-options`。三种写法实测：

| 写法 | 输出 |
|---|---|
| `app_process -Xbootclasspath:… -Djava.class.path=… /system/bin LibProbe3` | **空**，什么都不打印 |
| `app_process … /system/bin LibProbe3 --runtime-args -Xbootclasspath:…` | 正常跑，但仍是 `Unable to find class …Convert`（参数没生效） |
| `app_process --runtime-args -Xbootclasspath:… -- /system/bin LibProbe3` | **空** |

结论：**通过 `app_process` 命令行无法把 `-Xbootclasspath` 交给 VM**。
要改 boot classpath，只能从 zygote 的 `--runtime-flags` 或 `BOOTCLASSPATH` 走，而那两条都需要 root（R136 已测过环境变量无效）。

## 到此为止的判断

`app_process` 直启 system_server 卡在两难上：

- clns-1：类可见 ✅ / 库两份 ❌ → `gBinderOffsets` 空 → abort
- boot：库一份 ✅ / 类不可见 ❌ → `JNI_OnLoad` 失败

**两条路的缺项互补，命令行层面无法调和。**
这与 R186 定的路线 B（无 root 单应用虚拟化）一致：M7 的 M7 走 APK 路径（有 PackageManager 提供的真实类可见性），
根本不碰 `android_servers`，所以不受这个两难影响。

**R164 的结论应从「未达成」稳定为「部分：链路推进到 android_servers 加载，卡在命名空间双份库，命令行无解」。**
