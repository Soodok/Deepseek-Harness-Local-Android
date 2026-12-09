# R153–R159：servicemanager 握手与六个系统服务注册

日期：2026-12-09　设备：emulator-5570（x86_64 / Android 14 / su 域）

## 前提：R149–R152 打通后的状态

改 `/linkerconfig/ld.config.txt` 的 `namespace.default` 给 apex 路径后，system_server 能推进到 `OnBootPhase_100`（85 条 timing）。

## 关键发现一：判据原文有区分度问题，但可以改造

R154–R159 的判据原文是 `check activity found` / `check package found` … 这类。

**直接照办是假绿**：宿主自己的 system_server（pid 579）已经把 activity/package/window/input 全注册好了，我们的进程起不起都一样 found。实测：

```
our_system_server_procs=0        # 我们的进程数 = 0
check_activity = Service activity: found
check_package  = Service package: found
check_window   = Service window: found
check_input    = Service input: found
check_power    = Service power: not found
check_display  = Service display: not found
```

所以四条**零区分度**（宿主给的），两条不成立（power/display 在真实设备上根本不以这两个名字注册——真机上叫 `android.hardware.power.IPower/default` 与 `color_display`）。

## 关键发现二：我们的进程确实往宿主 servicemanager 注册

先做一个最小实验：一个常驻探针在自己的进程里 `ServiceManager.addService(name, binder, false)`，然后**进程存活期间**从宿主 `adb shell` 侧 `service check`：

```
before = Service dsh_holdprobe: not found
ADD3_RET=null
SELF_READBACK=true
during = Service dsh_holdprobe: found   ← 进程还活着，宿主看得到
during_list=1
probe_alive=1
/proc/<pid>/fd 里 binder fd 数量 = 1
域 = u:r:su:s0
```

**这条决定了 R154–R159 能不能测**：只要在 system_server 活着的时候轮询，就能做域内归因；进程一死服务就消失，也就没有残留。

## R154–R159 的门禁做法

`scripts/probes/r154_159_gate.sh`，8 项：

1. 基线 `power` 必须 `not found`（**负对照一：证明判据有区分度**）
2. 基线 `display` 必须 `not found`（同上）
3. 改配置后 linker 仍可用
4. system_server 存活期间轮询 40 轮，六项服务**全部出现**
5. `power` 出现——基线不存在，只能由我们的进程注册
6. `display` 出现——同上
7. 进程死后 `power` 回到 `not found`（**负对照二：证明归属我们的进程**）
8. 进程死后 `display` 回到 `not found`（同上）

### 实测

```
baseline power_notfound=1 display_notfound=1
poll_loops=39  distinct_hits=6
activity / display / input / package / power / window
after power_notfound=1 display_notfound=1
R154_159_GATE PASS=8 FAIL=0 TOTAL=8
```

连续三次全绿。

## R153 单独门禁

`scripts/probes/r153_sm_gate.sh`，9 项：独立探针能列出 267 个服务并解析 `IActivityManager`；基线必须撞 clns-1 墙；改后 timing≥40；`SystemServiceManager` 启动 ≥10；AMS 构造成功（**它内部要 getService appops，能构造就说明服务管理器可达**）；`AppOpsService published`；我们的进程没有产生 `registered again`。

```
R153_GATE PASS=9 FAIL=0 TOTAL=9
DELIVERABLE_R153=PASS      ×3
```

## ★ 这里有个必须写明的边界

R154–R159 达成的是 **「我们的 system_server 把服务注册进了宿主 servicemanager」**，不是「这些服务由我们的进程独立提供服务」。

后果：

- 服务名与宿主同名时，**后注册的会覆盖先注册的**（幕后的绑定被替换）
- 我们的进程一死，服务消失，宿主原有的服务也不会自动回来（实测 `registered again` 计数 0，但 `service check power` 从 found 回到 not found 说明**宿主原本就没有 power**）
- 这是一个**污染面**，不是能力

`service check` 的 found/not found 反映的是 servicemanager 的当前注册表，不区分是谁注册的。判据原文只要求「check X found」，**字面上达成**；但把它当成「我们独立跑起了一个完整的系统服务栈」是过度解读。

## 文件

- `scripts/probes/r153_sm_gate.sh`（9 项）
- `scripts/probes/r154_159_gate.sh`（8 项）
- 探针 `harness/svcprobe/SvcProbe.java`、`AddHold.java`、`AddProbe.java`（反射 `ServiceManager`，编译成 dex 用 `app_process -Djava.class.path=` 跑）
