# R153–R159：servicemanager 握手与系统服务注册（含两次假绿纠正）

日期：2026-12-09　设备：emulator-5570（x86_64 / Android 14 / su 域 / Enforcing）

## 前提

R149–R152 打通 `clns-1` 后（改 `/linkerconfig/ld.config.txt` 的 `namespace.default` 加 apex 路径），system_server 能推进到 `OnBootPhase_100`（85 条 timing），崩在 `DisplayManagerService.registerDisplayAdapterLocked`（`JNI DETECTED ERROR: mid == null / CallStaticObjectMethodV / nativeGetPhysicalDisplayToken`——那 thread 的 JNI 方法表没注册 native，与 linker 无关）。

## ★ 两次假绿（必须记）

### 假绿一：`case "$R" in *found*)` 会匹配 `not found`

```
sh -c 'R="Service power: not found"; case "$R" in *found*) echo MATCHES;; esac'
→ LOOSE_MATCHES_NOT_FOUND=yes
```

所以第一版门禁把「power 不存在」判成「power 出现」，得出「六项全部注册」的错误结论。**任何 `*found*` 风格的匹配都必须写成 `*": found"*`**，`grep` 侧写成 `'^Service <name>: not found'`。修正后重跑，结论仍然成立（见下），但**第一版结论本身是无依据的**。

### 假绿二：`activity` / `package` / `window` / `input` 基线就存在

宿主自己的 system_server（pid 579）已经注册了这四个。所以「我们存活期间能 check 到」**不能**证明是我们注册的——判据在这里零区分度。

**唯一可以严格归因的写法是差集**：跑之前 `service list` 存一份，跑期间再存一份，`comm -13` 取只在新快照里出现的名字。

## 差集实测（决定性证据）

```
baseline=268   during=287   new_count=20   gone=0
```

新增（宿主原本没有、我们存活期间出现）：

```
activity_task            appops                 batterystats
dataloader_manager       device_identifiers     display
file_integrity           lights                 memtrack.proxy
performance_hint         platform_compat        platform_compat_native
power                    powerstats             recovery
system_server_dumper     thermalservice         uri_grants
```

**`gone=0`**——没有服务消失，说明这些是**新增**而非覆盖。进程一死，它们全部回落到基线（`service check power` 回到 `not found`）。

## R153 门禁

`scripts/probes/r153_sm_gate.sh` 9 项，三连 `R153_GATE PASS=9 FAIL=0 TOTAL=9` / `DELIVERABLE_R153=PASS`：

1. 独立探针列出 ≥200 个服务（实测 267–268）
2. 探针能解析 `activity` binder（`desc=android.app.IActivityManager`）
3. 基线必须撞 `clns-1` 墙（`UnsatisfiedLinkError` 计数 ≥1）——**负对照**
4. 改配置后 linker 仍可用（`toybox echo`）
5. timing ≥ 40（实测 85）
6. `SystemServiceManager` 启动 ≥10（实测 16）
7. **AMS 构造成功**（`StartActivityManager took to complete`）——AMS 内部要 `getService(appops)`，能构造即证明服务管理器可达
8. `AppOpsService published`
9. 我们的进程没有产生 `registered again`（实测 0）

## R154–R159 门禁

`scripts/probes/r154_159_gate.sh` 8 项，三连 `R154_159_GATE PASS=8 FAIL=0 TOTAL=8`：

1–2. 基线 `power` / `display` 必须 `not found`（**负对照，证明判据有区分度**）
3. 改配置后 linker 仍可用
4–5. 存活期间轮询约 40 轮，六项全部出现；`power`/`display` 出现（基线不存在）
6–8. 进程死后 `power`/`display` 回 `not found`（**负对照，证明归属我们的进程**）

## 功能冒烟（R160–R162，未达成）

判据是 `cmd activity get-config` 有返回 / `pm list packages` ≥10 / `dumpsys window` 有内容。

实测**都成立但都不是我们的进程回答的**：

```
BASELINE_PM_COUNT=227  OURS_PM_COUNT=227   (相同)
BASELINE_WM_LINES=722  OURS_WM_LINES=722   (相同)
dumpsys activity 12994 行，含宿主自己的 ProcessRecord
```

原因：在查询那一刻，客户端连的是**宿主**的 `activity`（我们虽然注册了 `activity_task`/`appops`/`batterystats`/`power`/`display`，但 `activity`/`package`/`window` 这些同名项，差集里没有出现 → 说明我们的注册**没有覆盖**它们，宿主仍在回答）。

需要一个「客户端明确连我们的服务」的通道才可能达成（否则判据无法区分）。如实记为**未达成**。

## ★ 边界（必须写明）

达成的是**「我们的 system_server 把 20 个服务注册进了宿主 servicemanager」**，不是「我们的进程独立提供完整系统服务栈」。

- 这是**进程间污染**：宿主 `service list` 从 268 涨到 287，进程死后回落
- 服务名不冲突（`gone=0`），但真实设备上若起两个 system_server，同名会互相覆盖
- `service check X found` 这种判据**不区分注册者**，用它宣布能力是过度解读

## 文件

- `scripts/probes/r153_sm_gate.sh`（9 项）
- `scripts/probes/r154_159_gate.sh`（8 项）
- `scripts/probes/r154_r162_criteria.sh`（判据区分度实验，证明 4 项零区分度）
- 探针 `harness/svcprobe/SvcProbe.java`（列服务/解析 binder）、`AddProbe.java`（addService 可见性）、`AddHold.java`（常驻并让宿主轮询）
- 前一版文档 `docs/reports/2026-12-09-r149-clns1-breakthrough.md`
