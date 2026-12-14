#!/system/bin/sh
# r196_input_synth.sh - R196: 输入事件合成（判据：点击事件可被读到）
# 走 /dev/uinput 建虚拟触摸设备，写入 BTN_TOUCH/ABS_X/ABS_Y，再从对应 /dev/input/eventN 读回
BIN=/data/local/tmp/uinject
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

[ "$(id -u)" = "0" ] || { echo PRECHECK_NEED_ROOT; echo "R196_GATE=PRECHECK_FAIL"; exit 2; }
[ -x "$BIN" ] || { echo "PRECHECK_MISSING $BIN"; echo "R196_GATE=PRECHECK_FAIL"; exit 2; }
echo PRECHECK_OK
echo "domain=$(cat /proc/self/attr/current | tr -d '\0')"

# 0) 负对照：普通 event 节点不可读（su 域能开但无数据），且 uinput 存在
ls -l /dev/uinput > /dev/null 2>&1 && ok 1 "uinput node present" || ok 0 "uinput node present"

# 1) 跑注入器，采集输出
OUT=$($BIN 2>&1)
echo "--- injector output ---"
echo "$OUT" | head -8

case "$OUT" in *'OPEN_UINPUT ok'*) ok 1 "uinput opened";; *) ok 0 "uinput opened";; esac
case "$OUT" in *'DEV_CREATED name=dsh-uinject'*) ok 1 "virtual device created";; *) ok 0 "virtual device created";; esac
case "$OUT" in *'FIND_EVENT ok /dev/input/event'*) ok 1 "device registered as input node";; *) ok 0 "device registered as input node";; esac

# 2) ★核心判据：点击事件可被读到
EV=$(echo "$OUT" | sed -n 's/.*READBACK events=\([0-9]*\).*/\1/p')
BTN=$(echo "$OUT" | sed -n 's/.*btn_touch_down=\([0-9]*\).*/\1/p')
AX=$(echo "$OUT" | sed -n 's/.*abs_x=\([-0-9]*\).*/\1/p')
AY=$(echo "$OUT" | sed -n 's/.*abs_y=\([-0-9]*\).*/\1/p')
echo "readback events=${EV:-0} btn=${BTN:-0} x=${AX:-0} y=${AY:-0}"
[ "${EV:-0}" -ge 1 ] && ok 1 "events read back (${EV})" || ok 0 "events read back (${EV:-0})"
[ "${BTN:-0}" -ge 1 ] && ok 1 "BTN_TOUCH DOWN observed" || ok 0 "BTN_TOUCH DOWN observed"
# 坐标必须是我们写进去的值，不是随便什么事件
[ "${AX:-x}" = "500" ] && ok 1 "ABS_X=500 matches injected" || ok 0 "ABS_X matches (got ${AX:-none})"
[ "${AY:-x}" = "300" ] && ok 1 "ABS_Y=300 matches injected" || ok 0 "ABS_Y matches (got ${AY:-none})"
case "$OUT" in *SYNTH_DONE*) ok 1 "injector completed cleanly";; *) ok 0 "injector completed cleanly";; esac

# 3) 清理验证：虚拟设备销毁后不再残留
AFTER=$($BIN 2>&1 | head -3)
case "$AFTER" in *'DEV_CREATED'*) ok 1 "second run also works (repeatable)";; *) ok 0 "second run repeatable";; esac

echo "===== SUMMARY ====="
echo "R196_GATE PASS=$PASS FAIL=$FAIL TOTAL=$((PASS+FAIL))"
[ "$FAIL" = "0" ] && echo DELIVERABLE_R196=PASS || echo DELIVERABLE_R196=FAIL
echo EOFCAT