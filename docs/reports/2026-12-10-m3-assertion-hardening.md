# m3 门禁两条裸词断言加固：从「出现过该词」到「绑定到具体服务」

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 问题

```sh
case "$OUT" in *oneshot*)  ok 1 'oneshot flag';;  *) ok 0 ...;; esac
case "$OUT" in *disabled*) ok 1 'disabled flag';; *) ok 0 ...;; esac
```

只要输出里出现 `oneshot` / `disabled` 任一处就算通过——
**没有绑定到具体服务，也没有验证它确实出现在该服务的标志位上**。
与 m2 里 `gcc_present` 那批同源（裸词匹配）。

## 先看真实输出长什么样

`miniinit <rc> --check` 的实际格式：

```
miniinit: 2 services, 0 sockets, 1 actions
  svc s_sleep           class=main         
  svc s_once            class=main         oneshot disabled 
  on   property:boot (1 cmds)
check ok
```

每行一个服务，标志位跟在 class 后面。

## 改法：按服务行 grep

```sh
if echo "$OUT" | grep -q 'svc s_once .*oneshot'; then ok 1 'oneshot flag'; else ok 0 'oneshot flag'; fi
if echo "$OUT" | grep -q 'svc s_once .*disabled'; then ok 1 'disabled flag'; else ok 0 'disabled flag'; fi
```

现在必须：①输出里存在 `s_once` 这一行 ②该行含 `oneshot`/`disabled`。
解析器把标志位错挂到 `s_sleep` 上、或干脆没解析出标志，都会红。

## 三态实测

| 状态 | 结果 |
|---|---|
| 正常 | `PASS oneshot flag`、`PASS disabled flag`、`M3_MATRIX PASS=14 FAIL=0 TOTAL=14`（×3） |
| 负对照：把 rc 里 `oneshot` 那行删掉 | `FAIL oneshot flag` → `PASS=12 FAIL=2` |

## 中途踩的坑

第一版我按自己临时探针里的服务名写成 `svc s2`，但矩阵里实际叫 `s_sleep` / `s_once` →
**正例直接 FAIL 两项**（`PASS=12 FAIL=2`）。

这是本轮第二次同类失误（m2 的 `LS_ROOT:.*,bin,` 也是正例先红）。
教训：**改判据时正例和负对照都要跑**——
只跑负对照会以为「变红了 = 修好了」，其实正例也跟着红了。

## 剩余未加固项

`case "$OUT" in *"start "*) ok 0 'check does not start'` —— 判据是「输出里没有 `start `」。
它是**否定式**断言，风险方向相反（容易假红而不是假绿），暂未动。
