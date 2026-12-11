<!-- 2026-12-11 06:30 设备状态变更 -->
## 设备状态变更（2026-12-11 06:30 EST）

真机 `192.168.101.21:9000` **再次离线**：

```
adb devices            → 只剩 emulator-5554 / emulator-5570
adb -s 192.168.101.21:9000 get-state → error: device not found
ping 192.168.101.21   → Sent=2 Received=0 Lost=2 (100% loss)
```

### 影响

- 12-11 早上那一串真机结论（R233 4/0、M7 10/0、M3 14/0、MATRIX 39/0、总门禁 A/B/C/E=PASS D=SKIP）**在其时间点成立且已留快照**（`docs/reports/2026-12-11-snapshot.log`），但在真机恢复前**无法复现**。
- 现在能跑的只有模拟器：`MATRIX 42/0`、`M3 14/0`、`M7 10/0`、`R233 SKIP (arch)`、总门禁 `A/B/C/D=PASS E=SKIP`。
- 需要 arm64 的项（R247、真机 R233、D 组要求 x86 反向）全部只能等设备回来。

### 复核方式（设备回来后先做）

```sh
adb devices -l | grep 192.168.101.21
ping -n 2 192.168.101.21
SERIAL=192.168.101.21:9000 ABI=arm64 bash scripts/bootstrap_device.sh   # 应打印 TARGET … abi=arm64-v8a
adb -s 192.168.101.21:9000 shell "sh /data/local/tmp/deliverable_gate.sh"
```

注意：不要把「12-11 早上的快照」当成「当前仍然为真」——**设备掉线期间这些 PASS 不可采信为现状**。

<!-- 2026-12-11 早：bootstrap 目标设备硬校验 -->
## 2026-12-11：bootstrap 加「目标设备硬校验」，PASS 不再可能覆盖另一台设备

### 问题

`SERIAL` 默认值是真机 serial（`192.168.101.21:9000`）。在模拟器上不加 `SERIAL=emulator-5570`，
脚本会**静默把产物推到真机**，然后照样打印 `BOOTSTRAP_RESULT=PASS`。
12-10 那次「换 loader 后总门禁 PASS」就是这么错的——PASS 覆盖的是另一台设备。

### 改法（`scripts/bootstrap_device.sh`，新增 0/5 步）

```sh
step '0/5 校验目标设备'
DEV_STATE=$("$ADB" -s "$SERIAL" get-state 2>&1 | tr -d '\r')
[ "$DEV_STATE" = "device" ] || fail "device not ready: $SERIAL ($DEV_STATE)"
DEV_MODEL=$(A shell getprop ro.product.model 2>/dev/null | tr -d '\r')
DEV_ABI=$(A shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')
echo "  TARGET serial=$SERIAL model=$DEV_MODEL abi=$DEV_ABI  build_abi=$ABI"
case "$ABI:$DEV_ABI" in
  arm64:arm64-v8a|arm64:arm64) ;;
  x86_64:x86_64|x86_64:x86) ;;
  *) fail "ABI 不匹配：编译的是 $ABI，设备 $SERIAL 是 $DEV_ABI" ;;
esac
```

### 三态实测

| 状态 | 命令 | 结果 |
|---|---|---|
| 正例（模拟器） | `SERIAL=emulator-5570 ABI=x86_64` | `TARGET … abi=x86_64`、`PASS`、rc=0 |
| 正例（真机） | `SERIAL=192.168.101.21:9000 ABI=arm64` | `TARGET … model=PLZ110 abi=arm64-v8a`、`PASS`、rc=0 |
| 负对照 | `SERIAL=真机 ABI=x86_64` | `BOOTSTRAP_FAIL: ABI 不匹配`、**REAL_RC=1** |

### 回归（双设备总门禁，rc 全部 0）

```
真机 arm64 ：A=PASS B=PASS C=PASS E=PASS  D=SKIP (arch)  DELIVERABLE_GATE=PASS
模拟器 x86_64：A=PASS B=PASS C=PASS E=SKIP  D=PASS        DELIVERABLE_GATE=PASS
```

### 现在 `BOOTSTRAP_RESULT=PASS` 的含义

1. 目标设备就是日志里 `TARGET serial=…` 那台；
2. 它的架构与本次编译架构一致；
3. 清单全部文件 sha256 与本地一致。

文件：`docs/reports/2026-12-11-bootstrap-target-check.md`（提交 `57c19897`）

<!-- 2026-12-10 夜：R233 三轮 -->
## 2026-12-10 夜：R233（假 AMS 跑 Activity）三轮递进

### 现在的结论

| 能力 | 状态 | 证据 |
|---|---|---|
| 创建并登记 1 个 Activity | ✅ | `LAUNCH_NEWACT ok` + `mActivities size=1` |
| 两次启动同一类 | ✅ | `LAUNCH_NEWACT0/1`、`size=2`、`HLA_ERR=0`、稳定 3 分钟 |
| 两个**不同类**（A→B 创建层） | ✅ | MainActivity + QuaresActivity → `size=2` |
| onCreate 走完（不依赖系统权限的 Activity） | ✅ | CaptivePortalLogin：`HLA_ERR=0`、`CP_CALL asBinder/call/query` |
| onCreate 走完（依赖 PMS 的 Activity） | ❌ | EasterEgg MainActivity → `SecurityException: Attempt to change component state` |
| 可见窗口 / 可交互跳转 | ❌ | 需真实 WMS + SurfaceFlinger |

### 三个关键实现（都在 `harness/amshook/AmsHook.java`）

1. **IContentProvider 桩**：假 AMS 的 `getContentProvider*` 返回 `ContentProviderHolder`，其 provider 是 `IContentProvider` 动态代理，所有方法返回默认值。
   修掉了 `NPE: IContentProvider.call(...) on a null object reference`。
2. **包名推导**：原来写死 `actApk.contains("EasterEgg") ? com.android.egg : com.android.dreams.basic`，
   任何别的 APK 都被映射成 dreams.basic。现支持 `HAPP_ACT_PKG` 显式指定，否则按 APK 路径倒数第二段推导；类名缺失时打 `LAUNCH_WARN`。
3. **第二次换类**：`HAPP_ACT2_PKG` / `HAPP_ACT2_CLS`，用于 A→B。

### 复跑命令（真机非 root）

```sh
run-as app.dsh.runtime sh -c 'CLASSPATH=files/amshook.dex \
  HAPP_CLASS=android.app.Application \
  HAPP_ACT_APK=/system/app/CaptivePortalLogin/CaptivePortalLogin.apk \
  HAPP_ACT_PKG=com.android.captiveportallogin \
  HAPP_ACT_CLS=com.android.captiveportallogin.CaptivePortalLoginActivity \
  app_process /system/bin AmsHook'
```

判读：`grep -c LAUNCH_NEWACT`、`grep -o 'mActivities size=[0-9]*'`、`grep -c HLA_ERR`。

### 这条线的边界（写死，别再试）

- 目标 Activity 的 onCreate 若要求系统身份（改别的包组件状态、读系统 Provider），**非 root 必然被 PMS 拒**；
  这不是桥接缺陷，是权限模型。
- 可见/可交互需要真实 WMS + SurfaceFlinger，属 M6 边界（R189/R198-212 已定）。

### 文件

- `docs/reports/2026-12-10-r233-two-launches.md`（两次创建 + 包名缺陷）
- `docs/reports/2026-12-10-r233-cp-stub.md`（CP 桩，HLA_ERR=0、稳定 3 分钟）
- `docs/reports/2026-12-10-r233-a-to-b.md`（A→B 异类创建 + PMS 卡点）

<!-- 2026-12-10 深夜：双设备全门禁 -->
## 2026-12-10 深夜：真机 arm64 与模拟器 x86_64 全门禁同规格跑通

### 结果（`docs/reports/2026-12-10-snapshot-both.log`）

| 门禁 | 真机 arm64（非 root） | 模拟器 x86_64 |
|---|---|---|
| M2 容器矩阵 | `PASS=39 FAIL=0`（4 SKIP） | `PASS=42 FAIL=0`（1 SKIP） |
| M3 init 矩阵 | `PASS=14 FAIL=0` | `PASS=14 FAIL=0` |
| M7 AMS 矩阵 | `PASS=10 FAIL=0` | `PASS=10 FAIL=0` |
| 总门禁 A/B/C/D | `PASS`（D=SKIP 架构） | `PASS`（D=16/16） |

### 真机首次跑通时修的判据问题（都属判据缺陷，不是能力问题）

| 项 | 问题 | 修法 |
|---|---|---|
| `sqlite_count` | `if $(cmd \| head)` 判的是 head 的退出码，恒 0 → 没装被判成装了 | 改 `test -x` |
| `sys_class` | 真机 `/sys/class` 首项大写（`SYNX_DEVICE_NAME`） | `[a-z]` → `[A-Za-z]` |
| `err_enotempty` | 靠 `rmdir /tmp` 触发，空 /tmp 上不成立 | 自造非空目录 |
| `m7_appctx` / `m7_matrix` | 断言英文文案 `Basic Daydreams`，中文 ROM 是另一串 | 断言资源 ID `0x7f050000` |
| `net_unix` | guest 在 shell 域 unix bind EACCES | 记 SKIP 并打印原因 |
| M3 `PRECHECK_FAIL` | `adb push` 保留 644，miniinit 不可执行 | bootstrap 新增「设备侧补执行位」 |

### 跨架构要点（新增）

- `m2_matrix.sh` 的 `INTERP` 已可配：x86_64 用 `/lib/ld-musl-x86_64.so.1`，aarch64 用 `/lib/ld-musl-aarch64.so.1`。
- 真机 arm64 的 rootfs 在 `/data/local/tmp/rootfs-arm64`，`statprobe`/`netprobe` 需 arm64 静态版（本轮编好并推入 `rootfs-arm64/tmp/`）。
- `m7_matrix.sh` 的 `OUT` 已可配（App 域写不了 `/data/local/tmp`）。

<!-- 2026-12-10 晚：arm64 编译修复 + 真机 R247 -->
## 2026-12-10 晚：arm64 首次编得出来，真机 R247 13/13

### 关键事实

- 真机 `192.168.101.21:9000`（PLZ110 / arm64 / SDK 36 / uid 2000 非 root）**2026-12-10 恢复在线，2026-12-11 06:30 再次离线**（见文末设备状态段）。
- `bootstrap_device.sh` 第 15 行 `SERIAL` 默认是**真机**；在模拟器上必须显式 `SERIAL=emulator-5570`，否则静默推到真机（当天踩过，见 `2026-12-10-bootstrap-device-mixup.md`）。
- 之前 `build/` 只有 x86_64 产物，**不是没编，是编不过**：aarch64 没有 `SYS_dup2/unlink/rename/mkdir/rmdir/link/symlink/mknod`（`2026-12-10-arm64-build-fix.md`）。

### 改了什么（runtime `0d3bc46`）

| 位置 | 改法 |
|---|---|
| `cp_place_fds()` | `#ifdef SYS_dup2` 用 dup2，否则 `dup3(old,new,0)`（此处保证 old != new，语义等价） |
| `cache_drop()` 判据 | `*at` 形态常态参与；老式编号用 `#if defined(DSH_ARCH_X86_64)` 包住 |

产物：x86_64 69920 字节 `/ 0x2000029EC0`；aarch64 **52864** 字节 `/ 0x20000270AC`。

### 验证

```
x86_64:  R230 PASS=5/5   M2_DEMO PASS=5/5
arm64 :  R247 PASS=13 FAIL=0 TOTAL=13（真机非 root）
         PERF attach t=29ms rss=169720KB
         BIND returned OK t=271ms rss=183156KB
         PERF app_ready t=431ms rss=224112KB
         fatal_signals=0
```

### 注意

`bootstrap_device.sh` 的「门禁脚本」段不含 `r247_m7_nk.sh`，真机上需手动 push。

<!-- 2026-12-10 门禁假绿清查 + loader stderr 噪声修复 -->
## 2026-12-10：门禁弱断言清查（9 条修完，第 10 条撞出 loader 真缺陷）

### 做了什么

| 项 | 内容 | 证据 |
|---|---|---|
| m2 七条裸词断言 | `gcc`/`bin`/`usr`/`RAND:`/`SOCK:`/`SYSC:`/`apex` → 结构化标记 | `MATRIX PASS=42 FAIL=0` +1 SKIP ×3；负对照（去掉 `-m /system:/system`）→ `PASS=39 FAIL=3` |
| m3 两条 | `*oneshot*`/`*disabled*` → `grep 'svc s_once .*oneshot'` | `M3_MATRIX PASS=14 FAIL=0` ×3；负对照删 rc 里 oneshot 行 → `PASS=12 FAIL=2` |
| r14/r230 三条 | `busybox` ×2、单字符 `w` → 锚定 `^/bin/busybox$`、`^w$` | 宿主机逻辑对照 + R230 上机 `PASS=5 FAIL=0` |
| 审计工具 | `scripts/probes/gate_assert_audit.sh` + `.awk` | 66 个脚本 83 条 REVIEW 候选；m2 17 条逐条复核全部合理 |

### 撞出来的 loader 缺陷（runtime `54860c7`）

`src/dsh_alpine.c:755` 的 `ldr_log2("CLOOP_RECV …")` **无条件**写 stderr，cleaner 每次 exec 都打一行 → 污染任何 `$(...)` 捕获。
表现：`r230` 的 `stat -c %s` 结果被污染成 `CLOOP_RECVn=0ngot=0534792` → 断言判红。
修法：`if (g_dbg) ldr_log2(...)`（`g_dbg` 定义在 1436 行、赋值 5425 行，均在 755 之后 → 文件作用域补 tentative definition）。

### 回归（新 loader 69920 字节 / Entry `0x2000029EC0`）

```
R230        PASS=5  FAIL=0 TOTAL=5
M2_DEMO     PASS=5  FAIL=0
R8_GATE     PASS=16 FAIL=0   DELIVERABLE_FDPASS=PASS
M3_MATRIX   PASS=14 FAIL=0   (×3)
M7_MATRIX   PASS=10 FAIL=0   (×3)
```

**总门禁（x86_64 bootstrap 重推 + 新 loader）**：`DELIVERABLE_GATE=PASS`
——A binder 10/10、B 渲染 9/9、C 崩溃重启 `restarts=7 max_gap_ms=1314`、D fd 传递 16/16。

### 三条可复用教训

1. **收紧断言必须正例+负对照都跑**——只跑负对照会以为「变红=修好了」，本轮两次正例先红（`LS_ROOT:.*,bin,`、`svc s2`）。
2. **断言变红不等于断言写错**：先看输入文件里到底有什么，可能是被测程序污染了 stderr。
3. **库往 stderr 打调试行是缺陷**——会毁掉所有 `$(...)` 捕获，包括自己的门禁。

### 文件

- `docs/reports/2026-12-10-m2-false-green-audit.md`
- `docs/reports/2026-12-10-m3-assertion-hardening.md`
- `docs/reports/2026-12-10-gate-assert-audit-tool.md`
- `docs/reports/2026-12-10-loader-stderr-noise.md`

<!-- R164 final 2026-12-10 -->
## R164 最终结论（2026-12-10 收尾）

### 卡点是什么（一句话）

`app_process` 直启 system_server 时，`System.loadLibrary("android_servers")` 会在 **clns-1 命名空间**再加载一份
`libandroid_runtime.so` + `libbinder.so`，第二份的 `gBinderOffsets` 从未被 ART 初始化；
`libandroid_servers.so` 的 `nativeGetPhysicalDisplayToken` 用的正是这份空的 → `mid == null` → abort。

### 完整证据链（都可复现）

| 步骤 | 证据 |
|---|---|
| JNI 注册是完成的 | `Binder.getCallingUid/getCallingPid/clearCallingIdentity` 全 OK |
| `javaObjectForIBinder` 启动早期正常 | `BEFORE_MAIN binder=android.os.BinderProxy` |
| 一直正常到 805ms | `POLL 1/202/403/604/805ms ok`（20ms 轮询无一次 FAIL） |
| 加载 android_servers 后库变两份 | 进程内读 `/proc/self/maps`：4 行 → 8 行 |
| 第二份与 android_servers 同地址区 | 第二份 `7567…` vs 第一份 `756a…` |
| 换 boot 命名空间会撞类可见性 | `Unable to find class com/android/server/broadcastradio/hal1/Convert` |
| 命令行传不了 `-Xbootclasspath` | 三种写法，两种空输出、一种无效 |

### 为什么命令行层不可解

- clns-1：类可见 ✅ / 库两份 ❌
- boot：库一份 ✅ / 类不可见 ❌

两条路缺项互补，`app_process [java-options]` 不接受 `-Xbootclasspath`，zygote `--runtime-flags` 需要 root。

### 什么不受影响

M7（APK 路径）不碰 `android_servers`，走真实 PackageManager 提供类可见性，**完全不受这个两难影响**。
R186 路线 B 不变。

### 关键工具（可复用）

- `harness/svcprobe/LibProbe.java` —— 加载前后数 `/proc/self/maps` 行数，定位「哪个 loadLibrary 引入第二份」
- `harness/svcprobe/LibProbe2.java` —— dump 相关库地址，靠**地址邻接**判断命名空间归属
- `harness/svcprobe/SsHook5.java` —— 20ms 轮询 + 绝对时间戳，给失败时刻夹窗
- `harness/svcprobe/Sleeper.java` —— 最小长存活对照（证明不是所有 app_process 都双份）

### 之后若还要碰 R164

必须先拿到 root，然后二选一：
1. zygote fork（R122/R142 已证明可行，`--seinfo=platform --setuid=1000`）
2. 用 `--runtime-flags` 给 VM 传 `-Xbootclasspath`，让 boot CL 看到 services.jar

<!-- R164/R233 2026-12-10 -->
## 2026-12-10 收口：12 项非 done 全部在目标域复核完毕

### 结论一览

| 轮次 | 状态 | 精确原因（可反证） |
|---|---|---|
| R130 | 未达成 | zygote fork 的 system_server 每 2–4s 重启，10 分钟约 60 次，非偶发 |
| R160 | blocked | `activity` 未注册：AMS 构造未完成（只注册了 ATM 的 `activity_task`） |
| R161 | blocked | `package` 未注册：`grep -c PackageManager = 0`，PMS 从未创建 |
| R162 | blocked | `window` 未注册：`grep -c WindowManager = 0`，WMS 从未创建 |
| R164 | 部分 | 四段：clns-1 ✅、PackageWatchdog ✅、getContentProvider ✅、`gBinderOffsets mid==null` ❌（C++ 静态结构，Java 层无解） |
| R197 | blocked | 事件**已进 Dispatcher**（`mLastTouchEvents`/`RecentQueue` 有 deviceId），无窗口接收（唯一通道 `monitor=true`） |
| R198–R200/R211/R212 | deferred | 建根 layer 需 platform API 或已存在 window；NDK `ASurfaceControl_create(NULL,…)` 实测 Aborted |
| R233 | 部分（真机达成） | 真机 PLZ110 拿到 `LAUNCH_NEWACT ok` + `mActivities size=1`；模拟器 Typeface native 断言，环境缺陷 |

### 关键方法学（新 AI 必读）

1. **否定结论多一道校验**：先确认对象在采样时点存活，再确认观测通道必然显示该标识。本会话踩了两次——`grep -c dsh-uinject` 在 Dispatcher 段返 0 判「未接管」（实际已接管，字段是 `mLastTouchEvents`）；`sleep 10` 采样差集为空（进程 3 秒已崩）。
2. **每层有自己的状态字段**：EventHub → `EventHub Devices: [N]`；Dispatcher → `mLastTouchEvents`/`RecentQueue`；窗口分发 → `TouchedWindow`/`focusedWindowHandle`。
3. **`ClassLoaderContext expected=N` 是线索不是答案**；判定类可加载只能用 `PathClassLoader` + `Class.forName`。
4. **改 `/linkerconfig/ld.config.txt` 按内容锚点不用行号**（AVD 间行号不同），改完 `/system/bin/toybox echo LINKER_OK` 验证再还原。
5. **模拟器 Typeface 全 null 是环境缺陷**（native `src == nullptr && gDefaultTypeface == nullptr`），涉及 Typeface 的验证只能真机。

### 设备状态

- `emulator-5570`（**dsh34 / Android 14 / SDK 34**，此前误记为 SDK 36）在线，`boot_completed=1`，ld.config md5 `8408fd3451449ca082decbaeff95833c` 已还原
- 三台 AVD 均已实测：`dsh34`(android-34/SDK34)、`dsh36`(android-36/SDK36) 的 `app_process` 直启进程 **Typeface 五字段全 null**（逐字相同），属直启路径共性而非单机缺陷
- 重启命令：`cd "/e/Deepeek harness" && nohup /e/Android/Sdk/emulator/emulator.exe -avd dsh34 -port 5570 -no-snapshot-load -no-boot-anim > ./emu_start.log 2>&1 &`
- 真机 `192.168.101.21:9000` 持续离线（ping 100% loss，9000/5555 均 10060），待用户侧确认网络/无线调试端口

### 下一步（都需要外部条件）

1. 真机恢复 → 跑 R233 第二次跳转（代码已就绪，ff0caac8）
2. 若要继续 R164/R160–R162 → 只剩 zygote fork（R122 已证明可行，需 root + `--seinfo=platform` + `--setuid=1000`）

## 第一百六十七章（v1.8.x · 2026-12-07）上游引擎移植 0.2.2-rc.3 → 0.2.2-rc.5

**触发**：功能开发前先对齐上游，以便提前暴露接口变化。`bash scripts/check-upstream-dsh.sh`
给出 npm latest = next = 0.2.2-rc.5，桌面 nightly feed 也是 rc.5；本仓钉位 rc.3 落后。
dsh-base 另有 0.2.3-alpha.4（12-05）的 alpha 标签，未采用。

### 一、差异规模
- 依赖清单不变：dsh 元包 91 项依赖逐项相同，`@deepseek-ai` 下仍为 338 包。
- 以 npm registry 的 `unpackedSize/fileCount` 粗筛、再对可疑包 `npm pack` 逐文件比对：
  327 个 rc.5 版本包里只有 14 个内容变化（dsh、dsh-base、dsh-web、dsh-llm、dsh-llm-deepseek、
  dsh-tool-web、dsh-tool-cordis、dsh-web-search-deepseek、dsh-web-deepseek-api、
  dsh-client-ui-settings-web-search、dsh-session-persistence-jsonl、dsh-repeat-tool-reminder、
  dsh-tmux-context、dsh-experimental-liveshare）。
- 官方升级指南两份（`dsh/docs/upgrade-guide/`）：
  1. v0.2.2-rc.3 `deepseek-refusal-code`：DeepSeek 以 `stop_reason: "refusal"` 结束时，
     错误码由 `MALFORMED_RESPONSE` 改为 `CONTENT_REFUSED`，客户端应向用户说明提供方拒答。
  2. v0.2.2-rc.4 `web-search-deepseek-model-default`：dsh-base 不再固定
     `web.searchProvider`；DeepSeek 模型路由上的搜索改走旧版 Messages 搜索，并在会话日志追加
     `web/deepseek-search-llm-request` 事件。本仓未设置 searchProvider，按新默认值走。

### 二、锚点与补丁实打
- 14 个锚点文件中仅两份字节变化：`dsh-session-persistence-jsonl/lib/worker.cjs`（错误码表多一项
  CONTENT_REFUSED）与 `dsh-llm-deepseek/lib/index.js`（新增 refusal 分支）。其余与 rc.3 相同。
- 在**未打补丁的 rc.5 副本**上逐个实打：llm-deepseek-transport（五项）、fs-local-android、
  steer-android（index.js + client.js 三处）、plugin-build-approval、ptc-runtime-android、
  agent-preset-fallback、attachment-local（五项校验）均命中；collect 内联四处
  （session-persistence import、worker.cjs link 属性、fs-local linkFile、
  node-addon-require-builtin）锚点仍在。
- `node-addon-require-builtin` 0.1.9 → 0.1.10，导出面不变（requireBuiltin /
  isAllowedInternalId / getBindingInfo / default），兼容层照旧适用。

### 三、客户端接口
原生客户端依赖的包（api-session-controller、workspace-changes、client-ui-deliverables、
session-turn-outline、api-workspace-files、schedule、goal、session-reference、
api-terminal-controller、session-query(-sqlite)、session-stats、message-feedback、
session-log-export、web-app）rc.3 → rc.5 逐文件零差异；与 rc.2 相比仅 session-controller 的
错误详情表多一项 `deepseekChatImport/owner-only`。

### 四、改动
- 九处钉位（同第一百一十二章清单）改为 0.2.2-rc.5；README 中文版已无版本钉。
- `collect-termux-runtime.sh` 顶部版本注释追加 rc.5 实打结论。

### 五、验证
- 门禁 `bash scripts/gate-memory.sh static`：JVM 2509 / 0，py 探针 183 / 0，i18n 0，GATE PASS。
  新 worktree 首跑三项红（runtime_chain、steer_patch、steer_patch_behavior）均因缺 gitignore 的
  `_runtime_bak/rt-x86_64-current.zip`，从主检出复制该产物后全过，与钉位无关。
- 模拟器（emulator-5570 / x86_64 / Android 14）：本机 rc.5 树按 collect 第 190–694 行的
  Android 补丁处理后替换 `files/engine/lib/node_modules`（旧树留作 `node_modules.rc2`），
  插件健康 `ok=true`；原生会话中写文件回合正常结束，`workspace/changes` 摘要与逐行差异可读。

### 六、坑
1. Windows 上 Python 默认 cp1252 输出，补丁脚本打印中文即崩，须 `PYTHONIOENCODING=utf-8`。
   崩溃发生在写盘之后，第二次运行会显示「已是补丁形态」——判断命中要看未打补丁副本上的首次运行。
2. 推设备时按名字排除 win32 包，**不能**排除 `@deepseek-ai/dsh-win32-process`：
   dsh-subprocess-local 静态 import 它，缺失即 subprocess 失败、7 个插件 pending。
3. `restorecon` 给出的是不带 MLS 类别的 `app_data_file:s0`，需按旧树的上下文 `chcon -R`。
4. collect 的 ripgrep 注入在 Windows 上 `test -x` 恒假，本机复演时跳过该段，平台包从设备旧树取。

### 七、未做
- CI `runtime.zip` 未重建（需推分支并触发 upstream-staging / runtime-build）。
- 分支 `feat/upstream-rc5`（worktree `E:/tmp/wt-rc5`）未提交、未推。
