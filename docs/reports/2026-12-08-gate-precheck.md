# 交付门禁的前置自检（PRECHECK）

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　非 root

## 一、修的是什么问题

`scripts/probes/deliverable_gate.sh` 合了三条能力（binder 10 项 / 渲染 9 项 / 崩溃重启）。
但它有个长期缺陷：**缺件时照常往下跑，然后在第一个断言处报红。**

R171 那轮就吃过这个亏：上一轮清理把 `files/dsh_*` 删了，门禁跑到第 1 项才发现，等于白跑一轮；
更糟的是**输出看起来像「能力退化」，而真实原因是「零件不在」。**

## 二、加的前置自检

```sh
# ★ 前置自检（R171 踩过：上轮清理删了 files/dsh_*，第一个断言才报错，白跑一轮）
MISSING=0
for f in dsh_br dsh_srv dsh_cli dsh_shim.so egl gpur shmf rl swr miniinit crash.sh r165.rc; do
  run-as $PKG test -e files/$f 2>/dev/null || { echo "PRECHECK_MISSING files/$f"; MISSING=1; }
done
for f in /data/local/tmp/r171.sh /data/local/tmp/r203.sh; do
  [ -e $f ] || { echo "PRECHECK_MISSING $f"; MISSING=1; }
done
if [ "$MISSING" = "1" ]; then
  echo 'PRECHECK_FAIL — 先补齐上述文件再跑（不要在缺件时判定能力退化）'
  echo 'DELIVERABLE_GATE=PRECHECK_FAIL'
  exit 2
fi
echo 'PRECHECK_OK'
```

## 三、两个方向都实测

### 3.1 齐备时（应该在参数原样跑通）

```
PRECHECK_OK
DELIVERABLE_GATE=PASS
```

### 3.2 故意移走 `files/r165.rc`

```
PRECHECK_MISSING files/r165.rc
PRECHECK_FAIL — 先补齐上述文件再跑（不要在缺件时判定能力退化）
DELIVERABLE_GATE=PRECHECK_FAIL
```

移回后确认恢复：`-rw-rw-rw- 1 u0_a338 u0_a338 90 files/r165.rc`。

**「齐备时通过」和「缺件时失败」两个方向都测了。**
只测前者很容易又变成假绿——这个项目反复犯的正是这类错。

## 四、`exit 2` 与 `exit 1` 分开的意义

| 退出码 | 含义 |
|---|---|
| 0 | 全绿 |
| 1 | **能力退化**（断言真的没过）|
| **2** | **环境不完整**（零件不在，不能判能力）|

门禁的作用是判定「能力有没有退化」。如果缺件时也照常跑到断言然后报红，
接手的人会以为「某项能力出问题了」，去查根本不存在的 bug。

**把「环境不完整」和「能力退化」分成两个退出码，是这个脚本最重要的语义。**
## 五、与既有教训的对应

| 教训 | 本轮的落实 |
|---|---|
| 「门禁脚本先自检依赖输入与二进制清单，缺失即报错」 | 12 个文件 + 2 个脚本全部前置检查 |
| 「清理不覆盖输入」 | 缺件时明确说「先补齐再跑」，而不是静默降级 |
| 「计数口径与状态行格式一致」 | `PRECHECK_MISSING` 逐个打印缺哪个，不是一个笼统的 fail |

## 六、可复现

```sh
# 正常
adb push scripts/probes/deliverable_gate.sh /data/local/tmp/gate.sh
adb shell 'sh /data/local/tmp/gate.sh'

# 造缺件看判定
adb shell "run-as app.dsh.runtime sh -c 'mv files/r165.rc files/r165.rc.bak'"
adb shell 'sh /data/local/tmp/gate.sh'   # 应 PRECHECK_FAIL / exit 2
adb shell "run-as app.dsh.runtime sh -c 'mv files/r165.rc.bak files/r165.rc'"
```