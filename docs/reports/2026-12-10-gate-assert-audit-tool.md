# 门禁弱断言审计：把「人工查一遍」变成常驻脚本

日期：2026-12-10

## 背景

本轮陆续修掉 9 条「永远成立」的断言（m2 七条、m3 两条），全部是**靠人眼一条条看**出来的。
这件事应该能自动提醒，否则下次改门禁还是同样的坑。

## 工具 `scripts/probes/gate_assert_audit.sh`

```sh
sh scripts/probes/gate_assert_audit.sh            # 默认扫 m2/m3/m7
sh scripts/probes/gate_assert_audit.sh 其他脚本.sh
```

判据：`ck <名称> "$oN" '<模式>'` 里的模式若**不含 `:`、`=`、`^`、`.*`** 这类标记/前缀特征，
就打印 `REVIEW 文件:行  pattern='…'`，交人判断。

定位是 **REVIEW 而非 SUSPECT** —— 启发式会误报，需要人复核，不能自动化定罪。

## 本次扫描结果（m2 17 条候选）

| 模式 | 判定 | 理由 |
|---|---|---|
| `Linux version` ×2、`processor` ×2 | 保留 | 内核字符串，只会来自 `/proc` 真实输出 |
| `3\.20` | 保留 | Alpine 版本号 |
| `00 00 00 00` | 保留 | `/dev/zero` 的真实字节 |
| `/bin/busybox` | 保留 | readlink 目标路径 |
| `No such file or directory` 等 5 条 errno 文案 | 保留 | **这些本身就是被测对象**（错误语义一致性） |
| `Read-only file system` | 保留 | 同上，EROFS 文案 |
| `BIONIC_OK` / `PROXY_INSTALLED` / `BIND returned OK` | 保留 | 程序自己打印的 token，错误信息不会含 |
| `Basic Daydreams` | 保留 | 资源字符串值 |

**结论：这 17 条都是合理的。**真正有问题的 9 条已在前面几轮改掉，
现在扫描列表里已经看不到它们（它们都带上了 `:` 或 `.*` 标记）。

## 已知误报类型

- 程序打印的大写 token（`BIONIC_OK`）
- 错误语义测试里的 errno 文案（`Is a directory`）
- 来自 `/proc`、资源的固定字符串

这些都是「被测对象本身就是那个字符串」，与 `grep 'gcc'` 那种「断言词恰好出现在错误信息里」不同。
**区分办法：问「这个字符串除了被测对象，还有谁会产生它？」**

## 用法建议

改完任何门禁脚本后跑一次，逐条回答上面那个问题；
回答不上「除了被测对象谁还会打印它」的，就改成标记行判据。

## 扩展：覆盖 `grep -q` 写法（awk 单独成文件）

第一版只认 `ck <名称> "$oN" '<模式>'`，扫完 66 个探针脚本只命中 m2 一家——
因为其他脚本用的是 `if grep -q '<模式>' 文件; then ok 1 ...`。

现在 awk 程序单独放在 `scripts/probes/gate_assert_audit.awk`（避免 shell 里层层引号打架），
两种写法都覆盖。

### 全量结果

```sh
sh scripts/probes/gate_assert_audit.sh $(ls scripts/probes/*.sh) | grep -c REVIEW
# 83
```

66 个脚本里 83 条候选。抽样看：

| 文件 | 模式 | 判定 |
|---|---|---|
| m3_matrix:60 | `trigger boot` | 保留——miniinit 自己打的触发器日志 |
| m3_matrix:64 | `ONCE_RAN` | 保留——服务输出 |
| m3_matrix:70 | `start s_once` | 保留——日志里的启动行 |
| m3_matrix:78 | `summary` | 保留——miniinit 输出关键字 |
| m7_matrix:23 | `$2` | **误报**——那是 `want()` 里的变量，不是字面量 |

### 关于 83 这个数

**它不是「83 个 bug」**，是「83 处需要人看一眼」。
本轮逐条过了 m2 的 17 条（全部合理），m3/m7 抽样 5 条（4 合理 1 误报）。
其余脚本的候选留给后续轮次分批复核——
把 83 条一次看完全部改掉，反而会因为疲劳把真绿改红（今天已经犯过两次）。

### 已知误报模式（写进工具注释）

- `grep -q "$VAR"`（变量而非字面量）
- 程序打印的大写 token
- errno 文案（被测对象本身）
