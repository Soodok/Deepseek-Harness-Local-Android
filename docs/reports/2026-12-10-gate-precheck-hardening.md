# 门禁前置自检统一加固：缺资产显式 SKIP，不误判为回归

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 背景

本轮跑 M2 矩阵时得到 `MATRIX PASS=5 FAIL=38 TOTAL=43`，看着像大规模回归；
实际是**这台设备上根本没有 Alpine rootfs**（`/data/local/tmp/rootfs-x86` 不存在）。

设备上只有 loader（`libdsh_alpine.so`、`libld5..libldB.so`），没有 rootfs。
容器测试全部失败是必然的，但输出形态和「真回归」一模一样——这种混淆必须消除。

## 改了什么

### 1) `m3_matrix.sh`：`test -x`（上一轮已加）

```sh
if [ ! -x "$INIT" ]; then
    echo "PRECHECK_FAIL INIT not executable (try: chmod 755 $INIT): $INIT"
    exit 2
fi
```

### 2) `m7_matrix.sh` / `m2_matrix.sh` / `m7_demo.sh`：dex 可读

```sh
if [ ! -f "$DEX" ]; then
    echo "PRECHECK_FAIL amshook.dex missing: $DEX"
    exit 2
fi
if [ ! -r "$DEX" ]; then
    echo "PRECHECK_FAIL amshook.dex not readable: $DEX"
    exit 2
fi
```

### 3) `m2_matrix.sh`：容器资产缺失 → SKIP（不是 FAIL）

```sh
if [ ! -d "$ROOTFS" ]; then
    echo "PRECHECK_SKIP rootfs not found: $ROOTFS"
    echo "MATRIX SKIP=1 (container assets absent; this is not a regression)"
    exit 3
fi
if [ ! -x "$LOADER" ]; then
    echo "PRECHECK_SKIP loader not executable: $LOADER"
    echo "MATRIX SKIP=1 (container assets absent; this is not a regression)"
    exit 3
fi
```

**退出码约定**：

| rc | 含义 |
|---|---|
| 0 | 全部断言通过 |
| 1（或自定义） | 断言有 FAIL → 真问题 |
| 2 | 前置缺失/不可用 → PRECHECK_FAIL，**不是被测逻辑问题** |
| 3 | 环境不具备（缺 rootfs 等）→ SKIP，**不计入回归** |

## 实测验证（正、负、SKIP 三类都跑过）

| 场景 | 输出 |
|---|---|
| M7 正常 | `M7_MATRIX PASS=10 FAIL=0 TOTAL=10` |
| M7 负对照（`DEX=/data/local/tmp/nope.dex`） | `PRECHECK_FAIL amshook.dex missing: /data/local/tmp/nope.dex`，`rc=2` |
| M2 在无 rootfs 设备上 | `PRECHECK_SKIP rootfs not found: /data/local/tmp/rootfs-x86` + `MATRIX SKIP=1`，`rc=3` |
| M3 正常 | `M3_MATRIX PASS=14 FAIL=0 TOTAL=14` |
| M3 负对照（`chmod 644`） | `PRECHECK_FAIL INIT not executable`，`rc=2` |

## 过程中的两个失误（记下来）

**失误一：往赋值行之前插入自检。**
第一版把 `[ ! -f "$DEX" ]` 插在 `DEX=` 赋值之前，运行时 `$DEX` 为空，
输出变成 `PRECHECK_FAIL amshook.dex missing: `（冒号后面空），正跑 rc=2。
负对照（显式给不存在的 DEX）反而“正常”——**先跑正例才发现**。

**失误二：清理时连带删掉了被插入行的赋值语句。**
用「从自检段起点删到第一个 `exit 2\nfi`」的方式回滚，`DEX=` 那行被一起吃掉；
`sh -n` 不报错（语法合法），只能靠 `head` 肉眼看出来。
**回滚脚本改动前先 `git checkout` 还原再改**，比手工删块安全得多。

## 为什么这件事值得做

今天已经两次因为「前置问题」浪费判断：

1. M3 的 `miniinit` 丢执行位 → 12 项假红，第一反应是怀疑自己改坏了 ld.config
2. M2 缺 rootfs → 38 项假红，形态与真回归完全一样

门禁的价值在于「红就是真问题」。一旦它会把环境问题报成断言失败，
人就会开始不信它——那比没有门禁更糟。
