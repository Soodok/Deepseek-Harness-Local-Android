# M3 rc 语法覆盖度盘点（R94）

日期：2026-12-07
对象：Android 14 模拟器（emulator-5570）上的真实 rc 文件

## 统计口径

    cat /system/etc/init/*.rc /system_ext/etc/init/*.rc /vendor/etc/init/*.rc \
      | sed 's/#.*//' | awk 'NF{print $1}' | sort | uniq -c | sort -rn | head -30

## 频次表（前 30）

| 指令 | 次数 | 我们支持 |
|---|---:|---|
| chmod | 454 | ✗ |
| on | 137 | ✓（仅 property 触发） |
| mkdir | 129 | ✗ |
| service | 103 | ✓ |
| user | 102 | ✓ |
| group | 91 | ✓ |
| class | 84 | ✓ |
| write | 72 | ✗ |
| setprop | 60 | ✗（命令形态未实现） |
| disabled | 44 | ✓ |
| task_profiles | 41 | ✗ |
| chown | 40 | ✗ |
| capabilities | 38 | ✗（需 libcap/prctl） |
| start | 36 | ✓ |
| oneshot | 36 | ✓ |
| socket | 30 | ✓ |
| onrestart | 26 | ✗ |
| stop | 22 | ✓ |
| interface | 16 | ✗（HIDL/AIDL 声明，不属 init 执行面） |
| file | 16 | ✗（同上） |
| ioprio | 14 | ✗ |
| exec | 11 | ✗ |
| exec_background | 9 | ✗ |
| copy | 8 | ✗ |
| rlimit | 6 | ✗ |
| reboot_on_failure | 6 | ✗ |
| shutdown | 5 | ✗ |
| restorecon_recursive | 5 | ✗ |
| priority | 5 | ✗ |
| exec_start | 5 | ✗ |

## 覆盖率

- **按指令种类**：10 / 30 ≈ 33%
- **按出现次数**：685 / 1651 ≈ 41%

其中出现最多的未支持项是 `chmod`（454 次）、`mkdir`（129 次）、`write`（72 次）、`setprop`（60 次）—— 这四个都是**文件/属性阶段的命令**，实现成本低、收益高，应作为 M3 剩余工作的第一优先级。

## 结论与下一步

1. 服务生命周期相关的指令（service/class/user/group/disabled/oneshot/socket/start/stop）已经覆盖，这是 M3 的主干，已经能用。
2. 缺的都是「动作类」指令。补 `chmod/chown/mkdir/write/copy/setprop` 能再把出现次数覆盖拉到 ~80%（+715 次）。
3. `capabilities/ioprio/task_profiles/rlimit` 涉及内核接口，留到后面；`interface/file` 是 HIDL/AIDL 声明，与 init 执行无关，本就不该实现。

## R97 之后复测（R98）

新增实现的动作指令：`mkdir` / `chmod` / `chown` / `write` / `copy` / `setprop`（on 段里执行）。

- **按指令种类**：16 / 30 ≈ 53%
- **按出现次数**：1448 / 1651 ≈ **88%**（新增覆盖 chmod 454 + mkdir 129 + write 72 + setprop 60 + chown 40 + copy 8 = 763 次）

剩余未支持的大头：`task_profiles`(41)、`capabilities`(38)、`onrestart`(26)、`ioprio`(14)、`exec`(11)、`exec_background`(9)、`rlimit`(6)、`reboot_on_failure`(6)、`shutdown`(5)、`restorecon_recursive`(5)、`priority`(5)、`exec_start`(5) —— 合计 171 次（10%）。

其中 `onrestart`、`shutdown`、`reboot_on_failure` 属于「事件语义」，`capabilities/ioprio/rlimit/priority/task_profiles` 属于「内核接口」，`exec/exec_background/exec_start` 属于「命令执行」。下一批优先 `exec*`（成本低）。

## R99 之后复测（R100）

新增：`exec` / `exec_background` / `exec_start`。

- **按指令种类**：19 / 30 ≈ 63%
- **按出现次数**：1473 / 1651 ≈ **89.2%**

剩余 178 次（10.8%）全是内核接口类（capabilities/ioprio/rlimit/priority/task_profiles = 104）与事件语义类（onrestart/shutdown/reboot_on_failure = 37）。

顺带修了失败判据：oneshot 服务本来就是短命命令，只有 rc≠0 才算失败（此前 `toybox id` 114ms 退出会被误标 FAILED）。
