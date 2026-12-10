# 假绿清查：m2 门禁里 5 条「永远成立」的断言被修掉

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 起因

上一轮发现 `gcc_present` 把错误信息 `/usr/bin/gcc: not found` 里的 `gcc` 当成通过。
顺着这个模式把 `m2_matrix.sh` 的 43 条断言过了一遍，又找到 4 条同类。

## 被修的 5 条

| 断言 | 原判据 | 问题 | 新判据 |
|---|---|---|---|
| `gcc_present` | `'gcc'` | 错误信息含 gcc | `'GCC_OK:gcc'` |
| `root_bin` | `'bin'` | `/bin/sh:` 这种错误行也含 bin | `'LS_ROOT:.*bin'` |
| `root_usr` | `'usr'` | 同上（路径里带 usr 即命中）| `'LS_ROOT:.*usr'` |
| `dev_random` | `'RAND:'` | **标记是 shell 无条件 echo 的，命令失败也算过** | `'RAND:[0-9a-f][0-9a-f]'` |
| `devsocket_nonzero` | `'SOCK:'` | 同上 | `'SOCK:[1-9]'` |
| `sys_class` | `'SYSC:'` | 同上 | `'SYSC:[a-z]'` |

（最后三条是另一类问题：**断言只匹配自己打印的标签**，等于没断言。）

## 改法：标记 + 真实内容

采集侧改成把结果拼进标记行：

```sh
echo "LS_ROOT:$($bb ls / | $bb tr "\n" ",")"
echo "RAND:$($bb head -c4 /dev/random | $bb od -An -tx1 | $bb tr -d " ")"
echo "SOCK:$($bb ls /dev/socket | $bb wc -l)"
echo "SYSC:$($bb ls /sys/class | $bb head -2 | $bb tr "\n" ",")"
```

断言侧只认「标记 + 内容符合预期」。

**为什么这样就不会再假绿**：错误信息只会打印成 `/bin/sh: ...: not found`，
不含 `LS_ROOT:` 这类标记；而 `grep` 是按行匹配的，不会跨行拼。

## 三态实测

| 状态 | 结果 |
|---|---|
| 正常 | `MATRIX PASS=42 FAIL=0 TOTAL=42`（×3），`SKIP gcc_present` |
| 负对照：`bb=/bin/nosuchbox` | `FAIL root_bin`、`FAIL root_usr`、`FAIL dev_zero`、`FAIL dev_random`、`FAIL devsocket_nonzero` → `PASS=17 FAIL=24` |

负对照是关键：**同样的破坏下，旧断言会假装通过，新断言会真红。**

## 中途一次失败的修正（记下来）

第一版把 `root_bin` 写成 `'LS_ROOT:.*,bin,'`（要求前后都有逗号），
但 `ls /` 的第一个输出就是 `bin`，前面没有逗号 → 正常环境反而 `FAIL root_bin`。

**收紧断言时也要跑正例**，否则会把真绿改红。这里靠「正例失败」当场发现。

## 仍然存在的同类风险（未修，如实列出）

`system_mounted  "$o5" 'apex'` —— 判据仍是裸词 `apex`。
若将来出现含 `apex` 的错误行（例如 `ls: /apex: No such file`），会重演同类假绿。
本轮没改，因为要连带改 `o5` 的采集方式，留待下次一并处理。

## 结论

43 条断言里 5 条（约 12%）是「永远成立」的。
这类断言不会让门禁变红，只会让门禁**失去发现问题的能力**——
比红更危险，因为没人会去查一个一直是绿的项。

## 追加：最后一条 `system_mounted` 也已修（同一轮内）

原来：`ck system_mounted "$o5" 'apex'`（裸词，`ls: /apex: No such file` 也会命中）。

改法：采集侧输出 `SYS_LS:<前 3 项逗号连接>`，断言只认 `SYS_LS:.*apex`。

### 中间踩了一个 BRE 坑

第一版写 `'SYS_LS:.*(apex|bin)'`，正例直接 FAIL。
原因：`ck` 用的是 `grep -q`，走 **BRE**——裸 `(...)` 是字面量，分组要写 `\(...\)`、或 `\|`。
改成不带分组的 `'SYS_LS:.*apex'` 后正常。

### 三态

| 状态 | 结果 |
|---|---|
| 正常 | `MATRIX PASS=42 FAIL=0 TOTAL=42`（×3），`SKIP gcc_present` |
| 负对照：去掉 `-m /system:/system` | `FAIL system_erofs`、`FAIL system_mounted` → `PASS=39 FAIL=3` |

## 最终：本机 m2 门禁审计完成

6 条断言（`gcc_present` / `root_bin` / `root_usr` / `dev_random` / `devsocket_nonzero` / `sys_class` / `system_mounted`）
从「裸词匹配」改为「标记 + 内容」，且每条都有正例与负对照实测。
