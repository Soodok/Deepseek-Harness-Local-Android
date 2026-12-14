#!/system/bin/sh
# R163 门禁：broker 服务命名空间里全量列出 ≥8 个系统服务。
# 判据来自 listprobe 的真实返回（status/count/名字），不看日志推断。
BROKER=${BROKER:-/data/local/tmp/broker}
SERVER=${SERVER:-/data/local/tmp/server}
PROBE=${PROBE:-/data/local/tmp/listprobe}
SHIM=${SHIM:-/data/local/tmp/libbinder_shim.so}
NEED=${NEED:-8}
D=/data/local/tmp/r163run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

pkill -f "$BROKER" 2>/dev/null; pkill -f "$SERVER" 2>/dev/null
rm -rf $D; mkdir -p $D
export USBINDER_SOCK=$D/broker.sock

$BROKER > $D/broker.log 2>&1 &
BPID=$!
sleep 2
if grep -q 'broker ready' $D/broker.log; then ok 1 'broker ready'; else ok 0 'broker ready'; fi

i=1
while [ $i -le $NEED ]; do
  LD_PRELOAD=$SHIM $SERVER r163.svc$i > /dev/null 2>&1 &
  i=$((i+1))
done
sleep 3

ADDS=$(grep -c 'addService' $D/broker.log 2>/dev/null)
[ -z "$ADDS" ] && ADDS=0
if [ "$ADDS" -ge "$NEED" ]; then ok 1 "registered $ADDS services"; else ok 0 "registered $ADDS services (need $NEED)"; fi

LD_PRELOAD=$SHIM $PROBE 6 > $D/list.txt 2>&1
if grep -q 'status=0' $D/list.txt; then ok 1 'listprobe status=0'; else ok 0 'listprobe status=0'; fi

# sed 的括号在 BRE 里是字面量（要转义才是分组），这里用 awk 更稳
CNT=$(awk '/count=/{sub(/.*count=/, ""); sub(/[^0-9].*/, ""); print; exit}' $D/list.txt 2>/dev/null)
[ -z "$CNT" ] && CNT=0
if [ "$CNT" -ge "$NEED" ]; then ok 1 "count=$CNT (>= $NEED)"; else ok 0 "count=$CNT (need $NEED)"; fi

FOUND=$(grep -c 'r163.svc' $D/list.txt 2>/dev/null)
[ -z "$FOUND" ] && FOUND=0
if [ "$FOUND" -ge "$NEED" ]; then ok 1 "names listed $FOUND"; else ok 0 "names listed $FOUND"; fi

# 隔离验证：宿主 servicemanager 不该多出这些服务
HOST=$(/system/bin/service list 2>/dev/null | grep -c 'r163.svc')
[ -z "$HOST" ] && HOST=0
if [ "$HOST" -eq 0 ]; then ok 1 'host servicemanager clean'; else ok 0 'host servicemanager clean'; fi

kill $BPID 2>/dev/null; pkill -f "$SERVER" 2>/dev/null
echo "R163 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ] && [ "$TOTAL" -ge 5 ]; then exit 0; else exit 1; fi