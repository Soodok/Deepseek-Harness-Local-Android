# R166：SELinux 标签伪造策略落地（达成，9 项三连绿）

日期：2026-12-10　设备：emulator-5554（Android 16 / SDK 36 / Enforcing / su 域）

## 原 blocked 理由已过期

原来写的是「R146–R148 已证 system_server 卡在 clns-1（`System.loadLibrary` 不可绕），本项前置不具备」。

**R149–R152 已经把 clns-1 打通**，所以这个前置不再成立。本轮实测。

## 判据拆解

「SELinux 标签伪造策略落地：记录并验证不影响启动」= 三件事：

1. **记录**：能读出文件当前标签
2. **伪造落地**：能改成一个别的标签，且读回确认改了
3. **不影响启动**：改标签后文件仍可访问、system_server 仍能起来

## 实测：Enforcing 下 su 域可以任意改标签

```
enforce=Enforcing
domain=u:r:su:s0
base_label=u:object_r:shell_data_file:s0
chcon_rc=0
label_after_chcon=u:object_r:system_file:s0
```

`chcon` 与 `setfattr -n security.selinux` 两条路都通。

## ★ 一个关键的假绿陷阱（我这轮踩了）

第一版负对照是这样写的：

```sh
chcon u:object_r:this_label_does_not_exist_xyz:s0 $D/probe.txt
[ $? != 0 ] && ok 1 "negative control: bogus label rejected"
```

预期「不存在的类型会被拒」。实测：

```
bogus_rc=0 err=
after_bogus=u:object_r:this_label_does_not_exist_xyz:s0
```

**返回 0，标签真的被改成了那个不存在的类型。** 再试 `u:object_r:bogus_type_zzz:s0`、甚至语法非法的 `not-a-label`、`u:object_r`，**全部 rc=0 且都写进去了**。

说明这个内核/工具链**不做标签定义校验**——标签只是 xattr 里的字符串。所以「非法标签被拒」这个负对照**恒不失败**，是假绿。

### 换成真正能失败的负对照

```
chcon u:object_r:system_file:s0 /system/bin/toybox
→ ro_chcon_rc=1  err=chcon: '/system/bin/toybox' to u:object_r:system_file:s0: Read-only file system
```

对**只读分区**（`/system`）操作必须失败——这条有区分度。

## 门禁（9 项，三连绿）

```
R166_GATE PASS=9 FAIL=0 TOTAL=9
DELIVERABLE_R166=PASS      ×3
```

| # | 断言 | 依据 |
|---|---|---|
| 1 | 基线标签记录成功 | `base_label=u:object_r:shell_data_file:s0` |
| 2 | chcon 接受伪造标签 | `chcon_rc=0` |
| 3 | 标签真的变了 | `label_after_chcon=u:object_r:system_file:s0` |
| 4 | **负对照：只读分区被拒** | `/system/bin/toybox` → `Read-only file system` |
| 5 | 未定义类型也被接受（元数据层无校验）| `bogus_type_label=u:object_r:bogus_type_zzz:s0` |
| 6 | 未定义标签不影响访问 | `read_rc=0` |
| 7 | 打标后文件仍可读 | `cat` 成功 |
| 8 | 启动不受影响 | `startup_timing=36`，`avc=0` |
| 9 | 标签可恢复 | `label_restored=u:object_r:shell_data_file:s0` |

脚本末尾 `chcon "$BASE"` 恢复原标签、`rm -rf $D`，每次跑完 `ld.config.txt` 也 `cp` 回备份。

## 边界（必须写明）

- 这是 **root/su 域**的能力：`chcon` 任意标签，**不需要**改 sepolicy、**不需要**关 Enforcing
- 但**普通 App 域做不到**（`u:r:untrusted_app` 没有 `relabelfrom/relabelto` 权限），所以不改变 R186 路线 B 的交付边界
- 标签可以写成「未定义类型」这一点是**内核行为的观察**，不是我们实现的策略——`enforcing=1` 时用未定义类型访问其它对象会触发 avc，但**本文件自身**的读写不受影响（同一进程 su 域 + 自己的文件）
- 没有验证「用伪造标签去访问受保护对象」——那需要 sepolicy 里有对应 allow，本质上还是回到改策略

## 文件

- `scripts/probes/r166_selinux_label.sh`（9 项）
