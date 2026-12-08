#!/system/bin/sh
# R177 门禁：shim 生效性验证（bionic 进程能否被导到 broker）
D=/data/local/tmp/r177g
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D; mkdir -p $D
SHIM=/data/local/tmp/libbinder_shim.so
BROKER=/data/local/tmp/broker
[ -f $SHIM ] && ok 1 'shim exists' || ok 0 'shim exists'
[ -x $BROKER ] && ok 1 'broker exists' || ok 0 'broker exists'

# 对照：不注入 shim，走真实 servicemanager
S0=$D/c.sock; rm -f $S0
USBINDER_SOCK=$S0 $BROKER > $D/b0.log 2>&1 & B0=$!
sleep 1
/system/bin/service list > $D/c.out 2>&1
RC0=$?
N0=$(wc -l < $D/c.out); BL0=$(wc -l < $D/b0.log)
kill $B0 2>/dev/null
[ "$RC0" -eq 0 ] && ok 1 'control run rc=0' || ok 0 'control run'
[ "$N0" -ge 100 ] && ok 1 "control sees real services ($N0 lines)" || ok 0 "control sees services ($N0)"
[ "$BL0" -le 1 ] && ok 1 'control not routed to broker' || ok 0 'control not routed'

# 实验：注入 shim，应被导到我们的 broker（broker 里没有服务 -> 0 个）
S1=$D/s.sock; rm -f $S1
USBINDER_SOCK=$S1 $BROKER > $D/b1.log 2>&1 & B1=$!
sleep 1
LD_PRELOAD=$SHIM USBINDER_SOCK=$S1 /system/bin/service list > $D/s.out 2>&1
RC1=$?
N1=$(wc -l < $D/s.out); BL1=$(wc -l < $D/b1.log)
kill $B1 2>/dev/null
[ "$RC1" -eq 0 ] && ok 1 'shim run rc=0' || ok 0 'shim run'
[ "$BL1" -ge 2 ] && ok 1 "shim routed to our broker (broker lines $BL1)" || ok 0 "shim routed (lines $BL1)"
grep -q 'Found 0 services' $D/s.out && ok 1 'shim client saw isolated namespace' || ok 0 'shim client namespace'

echo '==CONTROL'; head -2 $D/c.out
echo '==SHIM'; head -2 $D/s.out
echo '==BROKER'; head -3 $D/b1.log
echo "R177 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi