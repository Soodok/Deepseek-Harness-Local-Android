# R112：判据「fork 出进程能执行 Java」—— 在真机 App 域复测，结论相反

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　非 root　域：`u:r:runas_app:s0`

## 一、原记录与复测的差异

R112 当时（**模拟器 + root + su 域**）记的是「部分达成」：

> fork 出的子进程确实运行 Java（ART 初始化、构造出 `IApplicationThread$Stub$Proxy`），
> 但自研 dex 加载不进去（`ClassNotFoundException: AmsHook`）。

本轮在**真机 + 非 root + app 域**复测，结果是**连 ART 都起不来**。

## 二、先确认前置资源都在

`harness/swrender/jprobe.c` 在 App 域 stat/open：

```
stat /system/bin/app_process     -> rc=0 size=23200 mode=100755   open -> fd=3 ok
stat /system/bin/app_process64   -> rc=0 size=23200 mode=100755   open -> fd=3 ok
stat /system/bin/dalvikvm        -> rc=-1 errno=2 (No such file or directory)
stat /system/framework/framework.jar -> rc=0 size=50094434 mode=100644  open -> fd=3 ok
stat /apex/com.android.art/bin/app_process64 -> rc=-1 errno=2
```

**`app_process` 和 `framework.jar` 都能读**（这与 R196 的 `/dev/input` 拦截不同——
说明拦截是按设备类型/标签，不是「App 读不了 /system」）。

## 三、实测：ART 在 App 域直接 Abort

### 3.1 `--help` 都不给

```
$ run-as app.dsh.runtime sh -c '/system/bin/app_process --help'
Error changing dalvik-cache ownership : Permission denied
Aborted
```

**第一道墙是 dalvik-cache 属主**：ART 启动时要 `chown` `/data/dalvik-cache`，
那目录属主是 `system`，app 域无权改。
### 3.2 把 ANDROID_DATA 指到 App 私有目录

```sh
ANDROID_DATA=/data/user/0/app.dsh.runtime/files ANDROID_ROOT=/system \
  /system/bin/app_process -Djava.class.path=…/dexprobe.dex …/dexprobe /DexProbe
```

结果仍然是：

```
rc=134    （128+6 = SIGABRT）
Out: Aborted
```

**`rc=134` 是 ART 自身 fatal**（与 R224 记录的 137 不同：137 是应用层未捕获异常 + kill，134 是 native abort）。
### 3.3 dmesg 里没有 SELinux 拒绝

```
su 0 dmesg | grep -cE 'avc|formal|Abort'  → 1
```

那 1 条是 `secureguard_new` 的无关记录。**没有任何 avc 指向 app_process**。
## 四、判决

| 环境 | fork 子进程能跑 Java |
|---|---|
| 模拟器 / root / su 域（R112 原测）| **部分**（ART 起来，dex 加载失败）|
| **真机 / 非 root / app 域（本轮）** | **不能**（ART 直接 abort，连 `--help` 都不过）|

**R112 的原结论在非 root 下不成立，且不是「dex 加载」这一层的失败，是本轮更早的一层：ART 启动本身。**
## 五、为什么这和 M7 不矛盾

M7（R225–R245）用的也是 `app_process`，但做法**完全不同**：
| 做法 | R112 | M7 |
|---|---|---|
| 谁启动 app_process | zygote fork（root 域）| **我们自己 exec**，在 app 域 |
| ANDROID_DATA | 系统默认（`/data`）| **显式指到 App 私有目录** |
| 结果 | ART 起来，dex 失败 | **ART 起来，Application 生命周期完整** |

**M7 能跑通，说明上面这两条（自己 exec + 显式 ANDROID_DATA）是有效的修复手段。**
本轮 R112 复测失败，是因为我只改了 ANDROID_DATA 却没做 M7 的其他配套（
具体缺哪一项**未查明**——可能是 classpath 里的 `dexprobe` 不是合法 zip，
也可能是 `-Djava.class.path` 指向单文件 dex 而不被 ART 认）。

**这条记为「复测失败，失败点未查明」，不给结论性归因。**
## 六、能确认的三件事

| # | 事实 |
|---|---|
| 1 | App 域能 stat/open `/system/bin/app_process` 与 `framework.jar` |
| 2 | `app_process --help` 在 app 域因 `Error changing dalvik-cache ownership` 而 abort |
| 3 | 把 `ANDROID_DATA` 指到 App 私有目录**没有**解决这个问题（仍 rc=134）|

## 七、下一步（如果要真解决）

| 方向 | 内容 |
|---|---|
| A | 抄 M7 的完整做法（对比 M7 的 exec 参数差异，逐项补齐）|
| B | 用 `--zygote` 或直接跑 zygote fork（需 root，M4 已做）|
| C | 放弃 ART，接受 M7 的「进程内假 AMS + 框架 Application」这条路径 |

C 已经达成（R227–R229），**A 只是想知道「为什么差这一步」**。