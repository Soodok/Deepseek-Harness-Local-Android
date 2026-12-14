# R230 复审暴露 loader 的一个真缺陷：cleaner 每跑一次就往 stderr 打日志

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 起因

审计脚本把 `r230_symlink.sh:15` 的 `grep -q 'busybox'` 列为弱断言（`/bin/sh: /bin/busybox: not found` 也会命中）。
改成锚定 `'^/bin/busybox$'` 后上机跑，结果：

```
PASS readlink resolves          ← 改的这条，正常
FAIL stat follow (CLOOP_RECVn=0ngot=0534792)   ← 冒出一条之前没见过的失败
R230 PASS=4 FAIL=1 TOTAL=5
```

## 根因：不是断言的问题，是 loader 往 stderr 打东西

`stat -c %s` 本应只输出 `534792`，实际文件里混进了 loader 的调试行：

```
CLOOP_RECV n=0 ngot=0
534792
```

断言做的是 `tr -d ' \n'` 后要求全是数字 → 含字母就判失败。

查源码：`src/dsh_alpine.c:755`

```c
ldr_log2("CLOOP_RECV n=", n, " ngot=", ngot);
```

这行在 cleaner 循环里，**无条件**写 fd 2，而 cleaner 每次 exec 都要收一条消息 → 每跑一个 guest 程序就污染一次 stderr。

文件里本来就有 `g_dbg`（由 `DSH_ALPINE_DEBUG` 控制），其他调试行都写成 `if (g_dbg)`，唯独这行漏了。

## 修法

```c
if (g_dbg) ldr_log2("CLOOP_RECV n=", n, " ngot=", ngot);
```

`g_dbg` 的定义在 1436 行、赋值在 5425 行，都比 755 行晚 → 在文件作用域补一个前置声明
（C 允许重复的 tentative definition）：

```c
static int g_dbg; /* tentative definition；真正的赋值在 ldr_main 里 */
```

## 验证

| 项目 | 结果 |
|---|---|
| 重编译 x86_64 | 69920 字节、`Type: EXEC`、Entry `0x2000029EC0`（原 0x2000029F20） |
| R230 | `R230 PASS=5 FAIL=0 TOTAL=5`，`stat follow size=534792` 恢复 |
| M2_DEMO | `M2_DEMO PASS=5 FAIL=0` |
| R8 门禁（fd 传递 16 项） | `R8_GATE PASS=16 FAIL=0 TOTAL=16`、`DELIVERABLE_FDPASS=PASS` |

R8 门禁依赖的 `CLEANER_MSG` / `CLEANER_GOT` / `CLEANER_FDS` 三行**没有改动**（它们只在真的传 fd 时打印），所以 16 项照旧全绿。

## 方法学

这次是「按审计清单改断言」意外撞出一个实现缺陷：**断言变红不一定说明断言写错了**。
先怀疑断言 → 看输入文件里到底有什么 → 发现是被测程序自己污染的。

顺带记一条可复用的判断：**库/加载器往 stderr 打调试行是缺陷，不是特性**——
它会毁掉任何 `$(...)` 捕获，包括我们自己的门禁。

## 追加：总门禁（DELIVERABLE_GATE）复跑

loader 换了二进制，必须把四条链路一起过一遍。x86_64 重新引导：

```sh
ABI=x86_64 bash scripts/bootstrap_device.sh    # → BOOTSTRAP_RESULT=PASS
adb shell "sh /data/local/tmp/deliverable_gate.sh"
```

```
A: R171 PASS=10 FAIL=0 TOTAL=10
B: R203 PASS=9  FAIL=0 TOTAL=9
C: restarts=7 max_gap_ms=1314  C=PASS
D: R8_GATE PASS=16 FAIL=0 TOTAL=16
DELIVERABLE_GATE=PASS
```

注意 `bootstrap_device.sh` 默认 `ABI=arm64`，模拟器上必须显式 `ABI=x86_64`，
否则第一步就报 `BOOTSTRAP_FAIL: loader 未构建：…-arm64.so`。
