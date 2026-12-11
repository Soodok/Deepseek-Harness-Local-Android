# 把「管道吃掉退出码」做成常驻检查

日期：2026-12-10

## 为什么

今天在真机上发现 `sqlite_count` 是假绿：

```sh
if S=$(/usr/bin/sqlite3 --version 2>/dev/null | head -1); then echo "SQLITE_OK:$S"; …
```

`if` 判的是**管道最后一个命令**（`head`）的退出码，恒为 0 —— 没装 sqlite3 被判成装了。
同一写法在 m2 里还有一处（gcc），只是因为多写了个 `[ -n "$G" ]` 才没暴露。

这类错误和以前踩过的 `cmd | tail; echo $?` 是同一族，值得做成规则。

## 检查规则

在 `gate_assert_audit.awk` 里新增：

```awk
if ($0 ~ /if [A-Za-z_][A-Za-z_0-9]*=\$\([^)]*[^|][|][^|]/) {
  printf "PIPE_IF %s:%d  %s\n", FILENAME, NR, substr($0, 1, 90);
}
```

只认 `if VAR=$(… | …)` 这一形态，并且排除 `||`（逻辑或），避免误报。

`check-assertion-quality.sh` 把 `PIPE_IF` 视为**不允许**（当前无豁免项）：

```
PIPE_IF_TRAPS=0
ASSERT_QUALITY=PASS
```

## 三态

| 状态 | 结果 |
|---|---|
| 正例 | `PIPE_IF_TRAPS=0`、`ASSERT_QUALITY=PASS` |
| 负对照（向 m3 末尾注 `if V=$(cmd \| head -1); then :; fi`） | `PIPE_TRAP … m3_matrix.sh:83`、`PIPE_IF_TRAPS=1`、`FAIL unexpected=1` |
| 还原 | `PASS` |

## 顺带修掉的两处

1. **m2 的 gcc 检测**也改成 `test -x /usr/bin/gcc`（与 sqlite 一致），即使 `[ -n "$G" ]` 兜着也不留同类写法。
2. **误报修正**：第一版正则把 `[ "$v" = "a" ] || bad=…` 里的 `||` 当成了管道；
   以及 `if $bb test -x …; then G=$(cmd | head)` 这种「管道在 if 体内」也误报。收窄后均为 0。

## 回归

```
模拟器 x86_64：MATRIX PASS=42 FAIL=0（1 SKIP gcc）
真机 arm64 ：MATRIX PASS=39 FAIL=0（4 SKIP）
```
