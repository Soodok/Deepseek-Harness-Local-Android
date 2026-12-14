# 给 bootstrap 加「目标设备硬校验」：PASS 不再可能覆盖另一台设备

日期：2026-12-11　设备：真机 PLZ110（arm64-v8a）+ 模拟器（x86_64）

## 起因

昨天有一次 `DELIVERABLE_GATE=PASS`，实际跑在模拟器的**旧 loader** 上——
因为 `SERIAL` 默认值是**真机 serial**，在模拟器上不加 `SERIAL=emulator-5570` 就静默推到了真机。

脚本当时打印的是 `BOOTSTRAP_RESULT=PASS`，
**PASS 只说明「某台设备上的文件哈希对上了」，不说明「是你要的那台」**。

## 改法（`scripts/bootstrap_device.sh`，新增 0/5 步）

```sh
step '0/5 校验目标设备'
DEV_STATE=$("$ADB" -s "$SERIAL" get-state 2>&1 | tr -d '\r')
[ "$DEV_STATE" = "device" ] || fail "device not ready: $SERIAL ($DEV_STATE)"
DEV_MODEL=$(A shell getprop ro.product.model 2>/dev/null | tr -d '\r')
DEV_ABI=$(A shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')
echo "  TARGET serial=$SERIAL model=$DEV_MODEL abi=$DEV_ABI  build_abi=$ABI"
case "$ABI:$DEV_ABI" in
  arm64:arm64-v8a|arm64:arm64) ;;
  x86_64:x86_64|x86_64:x86) ;;
  *) fail "ABI 不匹配：编译的是 $ABI，设备 $SERIAL 是 $DEV_ABI" ;;
esac
```

两道：

1. **日志自己回答「推给了谁」** —— 每次跑都会打 `TARGET serial=… model=… abi=…  build_abi=…`。
2. **架构不符直接失败** —— 这正是昨天那个坑的判定条件（编 x86_64 却推到 arm64 真机）。

## 三态实测

| 状态 | 命令 | 结果 |
|---|---|---|
| 正例（模拟器） | `SERIAL=emulator-5570 ABI=x86_64` | `TARGET … abi=x86_64 build_abi=x86_64`、`BOOTSTRAP_RESULT=PASS`、rc=0 |
| 正例（真机） | `SERIAL=192.168.101.21:9000 ABI=arm64` | `TARGET … model=PLZ110 abi=arm64-v8a build_abi=arm64`、`PASS`、rc=0 |
| 负对照 | `SERIAL=192.168.101.21:9000 ABI=x86_64` | `BOOTSTRAP_FAIL: ABI 不匹配…`、**rc=1** |

## 一个自查时的反例（也记下来）

我第一次取负对照的退出码用的是：

```sh
SERIAL=… ABI=x86_64 bash scripts/bootstrap_device.sh 2>&1 | tail -4
echo "rc=$?"
```

打印 `rc=0` —— 那是 **`tail` 的退出码**。重定向到文件再取 `$?` 才是 `REAL_RC=1`。
这正是昨天固化成常驻规则的那条陷阱，自己又踩了一次。

## 现在的含义

`BOOTSTRAP_RESULT=PASS` 现在同时意味着：

- 目标设备就是日志里 `TARGET serial=…` 那台；
- 它的架构与本次编译的架构一致；
- 清单里全部文件的 sha256 与本地一致。
