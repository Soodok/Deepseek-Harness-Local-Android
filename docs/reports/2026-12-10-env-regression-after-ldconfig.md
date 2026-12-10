# 环境回归：今日多次改 ld.config 后，M3/M7 门禁复跑

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 为什么要做

今天为 R164 反复改过约 10 次 `/linkerconfig/ld.config.txt`（加 apex search 路径、改 `isolated`），
每次都 `cp` 备份还原，但**「改回来了」需要验证**，不能只看 md5。
跑既有门禁是最直接的办法。

## M7 门禁（ART + 假 AMS + APK 类加载 + Application 生命周期）

```
M7_MATRIX PASS=10 FAIL=0 TOTAL=10
M7_MATRIX PASS=10 FAIL=0 TOTAL=10
M7_MATRIX PASS=10 FAIL=0 TOTAL=10
```

连续三次全绿。这条链路正好覆盖 `app_process` + ART + JNI 注册 + APK classloader，
**是今天改动影响面最接近的一组**。

## M3 门禁（miniinit 解析 / 触发器 / 状态机）

第一次跑：`M3_MATRIX PASS=2 FAIL=12 TOTAL=14`，全部报

```
grep: /data/local/tmp/m3r/init.log: No such file or directory
```

查 miniinit 本身：

```
-rw-rw-rw- 1 shell shell 26296 /data/local/tmp/miniinit     <-- 666，没有执行位
sh: /data/local/tmp/miniinit: can't execute: Permission denied
```

**不是回归，是设备上的二进制丢了执行位。** `chmod 755` 之后：

```
M3_MATRIX PASS=14 FAIL=0 TOTAL=14
M3_MATRIX PASS=14 FAIL=0 TOTAL=14
M3_MATRIX PASS=14 FAIL=0 TOTAL=14
```

14 项全绿，连续三次。

## 结论

今天的 ld.config 反复改动**没有留下副作用**：M3 14/14、M7 10/10，均三连绿。

## 顺带一条教训

门禁红了 12 项，第一反应容易是「我的改动弄坏了什么」；
但报错是 `No such file or directory`（缺日志文件），而不是断言不符——
**先看失败形态**：缺文件 → 查前置；断言不符 → 查被测逻辑。
这次是前置（可执行位）的问题，一条 `chmod` 解决。

门禁脚本自身也应该自检这一条：二进制存在 ≠ 可执行。
（与 R171 那次「门禁应自检前置文件」同源，可以再加一项 `test -x`。）

## 顺手把这条教训固化进门禁（已改代码）

`scripts/probes/m3_matrix.sh` 开头新增前置自检：

```sh
if [ ! -e "$INIT" ]; then
    echo "PRECHECK_FAIL INIT missing: $INIT"
    exit 2
fi
if [ ! -x "$INIT" ]; then
    echo "PRECHECK_FAIL INIT not executable (try: chmod 755 $INIT): $INIT"
    exit 2
fi
```

### 正负对照（都实测过）

| 场景 | 输出 |
|---|---|
| `miniinit` 权限 755 | `M3_MATRIX PASS=14 FAIL=0 TOTAL=14` |
| `miniinit` 权限 644（负对照） | `PRECHECK_FAIL INIT not executable (try: chmod 755 /data/local/tmp/miniinit)` |
| 恢复 755 再跑 | `M3_MATRIX PASS=14 FAIL=0 TOTAL=14` |

负对照的真实退出码（不走管道）实测：

```
real_rc=2
```

### 一个容易自我欺骗的细节

第一次验证时我写的是 `sh m3_matrix.sh | tail -3; echo rc=$?`，得到 `rc=0`——
**那是 `tail` 的退出码，不是脚本的**（R145 踩过同一个坑）。
去掉管道重测才得到真实的 `real_rc=2`。

所以判断退出码时，输出重定向到文件、单独 `echo $?`，不要接管道。
