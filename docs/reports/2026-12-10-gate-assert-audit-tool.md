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

## 第二轮：先过滤噪声，再看门禁

第一版 83 条里很大一部分是**已知误报类型**（变量插值 `$2`、否定式断言 `ok 0`）。
先把这两类在工具层过滤掉，剩下的才有信号：

```awk
if (index(pat, "$") > 0) return;              # 变量插值，非字面量
if ($0 ~ /grep -q/ && $0 !~ /ok 0/) { ... }   # ok 0 = 否定式断言，风险方向相反
```

（踩坑：awk 只有 `#` 注释，没有 `/* */`——第一版把注释写成 C 风格，报
`? * + or {interval} not preceded by valid subpattern`，全量候选数直接变 0。）

### 结果

| 范围 | 过滤前 | 过滤后 |
|---|---|---|
| 66 个探针脚本 | 83 | **28** |
| 常驻门禁（m2/m3/m7/r171/r203/r8/deliverable） | 6 | **1** |

剩下那 1 条是 `r8_fdpass_gate.sh:67` 的 `ANDROID_SOCKET_adbd`：

```sh
case "$OUT" in *'ANDROID_SOCKET_adbd'*)
  if echo "$OUT" | grep 'ANDROID_SOCKET_adbd' | grep -q 'fdc=-1'; then
    ok 1 'foreign ANDROID_SOCKET_adbd correctly ignored'
```

它是**负对照**：要求环境里别人那条 `ANDROID_SOCKET_adbd` 必须映射成 `fdc=-1`（即没被我们误认领），
外层 `case` 只是先筛出相关行，真正的判据是内层 `fdc=-1`。**保留，合理。**

### 结论

**常驻门禁上没有待修的弱断言了。** 剩余 27 条都在一次性探针脚本里（各轮次专项验证），
这些脚本跑完即留证，不再作为回归保护使用，优先级低。

## 第三轮：把审计变成可回归的宿主侧门禁

审计工具本身不会自动跑——「跑的时候才发现」还是靠人记得。
于是加了 `scripts/check-assertion-quality.sh`（宿主侧，不走 adb）：

```sh
bash scripts/check-assertion-quality.sh
# ASSERT_AUDIT candidates=18
#   ALLOWED  m2_matrix.sh:71  [No such file or directory]
#   …
# ASSERT_QUALITY=PASS
```

它扫 7 个常驻门禁脚本（m2/m3/m7/r171/r203/r8/deliverable），
把每条候选和 `ALLOW` 清单比对：不在清单里就 `UNEXPECTED` 并 `exit 1`。

`ALLOW` 里每条都写了「除被测对象还有谁会产生该串」的答案（内核串、errno 文案、程序 token、readlink 目标），
下次有人想往里加一条，必须先回答这个问题。

### 三态

| 状态 | 结果 |
|---|---|
| 正常 | `ASSERT_AUDIT candidates=18`、全部 ALLOWED、`ASSERT_QUALITY=PASS` |
| 负对照：往 m2 末尾注一条 `ck demo_bare "$o1" 'apex'` | `candidates=19`、`UNEXPECTED m2_matrix.sh:120 [apex]`、`ASSERT_QUALITY=FAIL unexpected=1` |
| 还原 | `PASS`，`git diff --stat` 无输出 |

### 两个踩坑

1. **工作区路径带空格**（`E:/Deepeek harness`）：审计脚本原来用 `for f in $FILES` 会按空格切开，
   导致传进去的绝对路径全变成 `SKIP … (missing)`，候选数恒 0、门禁假绿。
   改成 `for f in "$@"` 后正常。**这个坑的表现是「数字变好看」，很容易被当成通过。**
2. 负对照第一版注入时用了双引号 `"apex"`，而 awk 只解析单引号包裹的模式 → 没被检出、仍是 PASS。
   改成单引号后才真红。**注入的负对照必须和被检出的写法同构。**

## 第四轮：接进 CI（否则门禁没人跑）

宿主侧脚本只有「人记得敲」才生效。新增 `.github/workflows/probe-assertions.yml`：

```yaml
- name: Audit gate assertions
  run: bash scripts/check-assertion-quality.sh
```

触发：`pull_request` / `push(任意分支)` / 手动 dispatch。纯文本分析，不需要 Android SDK 与设备。
**裸词断言进主干即红。**

### dash 兼容性：已在本地用真 dash 验证

GitHub runner 的 `/bin/sh` 是 dash，而审计脚本按设备侧习惯用 `sh` 调用。
本机 Git Bash 里**正好有 `/usr/bin/dash`**，于是用 PATH 垫片把 `sh` 换成真 dash 复现 CI 环境：

```sh
mkdir -p /tmp/shshim && cp /usr/bin/dash /tmp/shshim/sh
PATH="/tmp/shshim:$PATH" bash scripts/check-assertion-quality.sh
```

| 状态 | 结果 |
|---|---|
| 正常 | `ASSERT_QUALITY=PASS`（18 条候选全 ALLOWED） |
| 负对照（注入 `ck demo_bare "$o1" 'apex'`） | `UNEXPECTED m2_matrix.sh:120 [apex]`、`FAIL unexpected=1` |
| 还原 | `PASS`，`git diff --stat` 无输出 |

即 **dash 下正例与负对照都与 bash 一致**，CI 预期可跑通（真正跑通仍以 CI 首次结果为最终证据）。

## 第五轮：干净检出模拟（排除「本地有未入库辅助文件」）

本地跑通不等于 CI 跑通——工作区可能有没入库的文件撑着。
用 `git archive HEAD` 导出干净树到 `/tmp/ci_clean` 再跑一遍，同时把 `sh` 换成 dash：

```sh
git archive HEAD | tar -x -C /tmp/ci_clean
cd /tmp/ci_clean && PATH="/tmp/shshim:$PATH" bash scripts/check-assertion-quality.sh
```

| 检查 | 结果 |
|---|---|
| 干净树里探针脚本数 | 284 个（工作区 292 个，差 8 个未入库的临时文件） |
| 7 个门禁脚本是否入库 | 全部 `tracked`（`m2/m3/m7/r171/r203/r8/deliverable` + 审计 `.sh`/`.awk`） |
| 干净树 + dash 跑质量门禁 | `ASSERT_QUALITY=PASS` |

## ⚠ 但 CI 现在根本不会跑：仓库落后 381 个提交

```sh
git rev-list --count origin/HEAD..HEAD   # 381
git log --oneline -1 origin/HEAD         # a2427ecc（很久以前）
```

**本地所有提交都没有推送**，远端最后一次是 `a2427ecc`。
所以 `probe-assertions.yml` 目前是「写在仓库里但从未被执行」的状态。

推送属于对外发布动作（目标仓库是公开仓库），需要先确认再执行；
本轮不改远端，只把事实记下来。

## 第六轮：质量门禁自己的假绿——被检脚本消失会变绿

推演攻击面时发现一个漏洞：

```sh
GATES=(m2_matrix.sh m3_matrix.sh …)
OUT=$(sh "$AUDIT" "${PATHS[@]}")   # 不存在的文件 → 审计打 SKIP (missing)
COUNT=$(echo "$OUT" | grep -c '^REVIEW')
```

如果某个门禁脚本被删掉或改名，审计只打一行 `SKIP … (missing)`，候选数**减少**，
结果仍然是 `ASSERT_QUALITY=PASS` ——
**「把门禁删了」反而让质量门禁变绿**。这与当初要解决的问题同构。

### 修法

```sh
missing=0
for f in "${GATES[@]}"; do
  if [ -f "$HERE/probes/$f" ]; then PATHS+=("$HERE/probes/$f")
  else echo "MISSING_GATE $f"; missing=$((missing+1)); fi
done
[ "$missing" -gt 0 ] && { echo "ASSERT_QUALITY=FAIL missing_gates=$missing"; exit 1; }
```

### 三态

| 状态 | 结果 |
|---|---|
| 正常 | `ASSERT_QUALITY=PASS`、`rc=0` |
| 负对照（干净树里删 `m3_matrix.sh`） | `MISSING_GATE m3_matrix.sh`、`ASSERT_QUALITY=FAIL missing_gates=1`、**`rc=1`** |

（注意：`bash script \| tail -3` 拿到的是 tail 的 rc，
判 rc 必须重定向到文件再取 `$?`——这是本项目第 N 次踩这个管道坑。）
