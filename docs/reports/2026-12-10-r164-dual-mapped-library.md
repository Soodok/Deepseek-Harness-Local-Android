# R164 根因定位：`libandroid_runtime.so` 被映射了**两份**

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 决定性证据：`/proc/PID/maps` 在 600ms 时采样

```
7564c5b5a000-7564c5c37000 /system/lib64/libandroid_runtime.so   <-- 第一份
7564c5c37000-7564c5d87000 /system/lib64/libandroid_runtime.so
7564c5d87000-7564c5da7000 /system/lib64/libandroid_runtime.so
7564c5da7000-7564c5da9000 /system/lib64/libandroid_runtime.so
7567a1008000-7567a10e5000 /system/lib64/libandroid_runtime.so   <-- 第二份（不同基址）
7567a10e5000-7567a1235000 /system/lib64/libandroid_runtime.so
7567a1235000-7567a1255000 /system/lib64/libandroid_runtime.so
7567a1255000-7567a1257000 /system/lib64/libandroid_runtime.so
```

```
不同 inode 数: 2
libandroid_runtime 映射行数: 12
```

**同一个 soname 在进程里有两个独立的基址区间（`7564c5b5a000` 与 `7567a1008000`），共 12 行映射。**
（另有一组 `libandroid_runtime_lazy.so` 4 行，那是另一个库。）

## 这解释了之前所有反常现象

| 现象 | 解释 |
|---|---|
| `getCallingUid` 等 native 方法正常 | 用的是**第一份**副本，`gBinderOffsets` 已初始化 |
| 我们的轮询线程一直 OK 到 805ms | 同样走第一份 |
| `android.display` 线程 abort `mid == null` | 走的是**第二份**副本，其 `gBinderOffsets` 从未初始化 |
| 启动早期 `ServiceManager.getService` 成功 | 那时还没触发第二份的加载 |

**这不是「app_process 缺初始化」，是「同一份库被加载了两次，第二次的静态数据是空的」。**

## 为什么会加载两份（推测，未直接验证）

`/linkerconfig/ld.config.txt` 里 `namespace.default.isolated = true`：
default 命名空间是隔离的，已加载的库**不与其它命名空间共享**。

我们为了让 `libadb_pairing_server.so` / `libstatspull.so` / `libicu.so` / `libdl_android.so` 可见，
往 `namespace.default.search.paths` 加了 apex 路径；而 `clns-1` 是 ART 运行时另外配置的命名空间。
两边都能找到 `/system/lib64/libandroid_runtime.so` → 各加载一份。

这是**基于 `isolated = true` 语义的推断**，没有直接抓 linkerns 日志验证。

## 两个可能的修法（都未验证）

**方案 A：改用 `permitted.paths` 而非 `search.paths`**
permitted 只允许访问、不加入搜索；若库由 default 已加载，clns 可能复用同一份而非再加载。
风险：`libadb_pairing_server.so` 等仍可能找不到（因为不参与搜索）。

**方案 B：只加必要的最短路径，不加 `/system/lib64` 这类公共目录**
当前我们只加了 4 条 apex 路径（不含 /system/lib64），所以第二份的来源不是我们直接加的——
更可能是 `clns-1` 自身的 search 里本来就有 `/system/lib64`。若如此，需要在 clns 配置层面处理，
而 clns 是 ART 运行时创建的，不在 ld.config 里 —— 那就回到不可改的死路。

**下一步应先验证**：把 4 条 apex 路径全去掉（恢复原始 ld.config）时，
进程里 `libandroid_runtime.so` 是不是只有 4 行（一份）。如果是，说明双份是我们加的路径引起的；
如果不是，说明双份是系统本身行为，与我们的改动无关。

这个对照实验很便宜，但必须**在 600ms 采样**——更早或更晚都拿不到（今天已踩过 3 次）。

## 方法论收获

`POLLFAIL` 一次都没出现，才是关键信号：
如果 mid 是全局 null，我们自己的轮询线程同样会 abort。
**「我的线程一直是好的，别人崩了」→ 立刻怀疑「有两份东西」**，而不是继续在全局状态上找。

## 对照实验：双份是 SystemServer 引起的，不是我们改 ld.config 引起的

同一台机、同一个 600~1000ms 采样窗口，跑三种组合：

| 场景 | `libandroid_runtime.so` 映射行数 | 副本 |
|---|---|---|
| `Sleeper`（只 sleep，不启 SystemServer）+ 补丁 ld.config | 4 行，一块连续区间 | **1** |
| `Sleeper` + 原始 ld.config | 4 行，一块连续区间 | **1** |
| `SsHook5`（启 SystemServer）+ 补丁 ld.config | 8 行，两块区间 | **2** |

（另有 `libandroid_runtime_lazy.so` 4 行，是另一个库，不计入。）

**结论：普通 `app_process` 程序只有一份；启 SystemServer 才变两份。**
所以不是我们往 `namespace.default.search.paths` 加 apex 路径导致的。

## 尝试修法一：`namespace.default.isolated = false` —— 无效

假设：default 命名空间是 `isolated = true`，所以它加载的库不与 `clns-1` 共享，导致第二份。

做法：把 ld.config 里全部 `namespace.default.isolated = true` 改成 `false`（共 6 处，行 28/776/1313/1730/2317/2335），
保留四条 apex search 路径。改完先验 `toybox echo LINKER_OK` → **通过**。

结果：

```
copies=?    （见下方口径说明）
lines=8     -> libandroid_runtime.so 仍是 8 行，仍是两份
timing=85   -> 与未改时完全相同
deepest=OnBootPhase_100
midnull=3   -> mid == null 仍然出现 3 次
```

**没有任何变化。修法一失败。**

## 本轮第三个测量错误（记下来）

上面我算 `copies=8`，那个数是**错的**：

```sh
cat /proc/$P/maps | grep libandroid_runtime.so | awk '{print $1}' \
  | cut -d- -f1 | sed 's/...$//' | sort -u | wc -l
```

一段副本有 4 个连续映射段，它们的起始地址各不相同；`sed 's/...$//'` 只抹掉 3 个十六进制位（4KB 页），
**同一份的 4 段仍然互不相同** → 计数得到 8 而不是 2。

正确判法是数「连续块」：把每段的起始与上一段的结束比较，或者干脆看 `.so` 的首段（`r--p` 权限为 0 的那个偏移）有几行。

之前那次得到「两份」是因为我另外查了 inode 字段（`$5`），得到 2 个不同值——那个结论是同一份数据的另一种口径，
而它恰好是对的。**同一件事用两种口径算，一种对一种错，说明口径本身没想清楚。**

## 目前的位置（诚实版）

| 已确定 | 依据 |
|---|---|
| SystemServer 进程里 `libandroid_runtime.so` 有两处基址 | maps 输出两段不相邻区间 |
| 普通 app_process 程序只有一处 | Sleeper 对照，带/不带补丁都一样 |
| 两个副本的 inode 不同 | `awk '{print $5}' | sort -u` 得 2 |
| `isolated = false` 改不动它 | 改完 8 行、timing 85、midnull 3，与改前一致 |

| 未确定 | 说明 |
|---|---|
| 两份是否就是 mid==null 的原因 | 只有相关性（Sleeper 一份且不崩 / SystemServer 两份且崩），没有因果实验 |
| 第二份从哪个命名空间加载 | 未抓 linkerns 日志 |
| 为何 inode 不同 | 可能是不同挂载层的同名路径，未验证 |

## 下一步（若继续）

1. `LD_DEBUG=libs` 或 `linker --list` 抓第二份的加载时机与调用者（要看 linker 是否支持该环境变量）
2. 直接在 abort 点抓 `gBinderOffsets` 的地址，与两份 `.so` 的静态数据段基址比对——能一锤定音
3. 若确认是双份，且 `isolated` 改不动，则需从「不让 SystemServer 在 clns 里加载 libandroid_runtime」入手，
   这属于 ART nativeloader 行为，非 root 层不易干预
