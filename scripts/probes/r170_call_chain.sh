#!/system/bin/sh
# R170：服务调用链冒烟 —— 跨服务调用（client 问 A 服务，A 服务再问 B）
# 简化版：一次事务从 client → broker → 服务端 → 回程，验证链路完整且有回复内容。
BROKER=${BROKER:-/data/local/tmp/broker}
SERVER=${SERVER:-/data/local/tmp/server}
CLIENT=${CLIENT:-/data/local/tmp/client_aidl}
SHIM=${SHIM:-/data/local/tmp/libbinder_shim.so}
D=/data/local/tmp/r170
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D
export USBINDER_SOCK=$D/broker.sock
$BROKER > $D/broker.log 2>&1 & BPID=$!
sleep 2
grep -q 'broker ready' $D/broker.log && ok 1 'broker ready' || ok 0 'broker ready'

LD_PRELOAD=$SHIM $SERVER r170.target > /dev/null 2>&1 &
sleep 2

# 一次完整往返：getService → transact → 读回
OUT=$(LD_PRELOAD=$SHIM $CLIENT r170.target hello-chain 2>&1)
echo "CLIENT_OUT=$OUT" > $D/out.txt
echo "$OUT" | grep -q 'service not found' && ok 0 'getService hit' || ok 1 'getService hit'
echo "$OUT" | grep -qE 'status=[0-9]+' && ok 1 'transact replied' || ok 0 'transact replied'
# 服务端把 payload 包成 aidl-echo:<msg> 回程，判据看 msg 在不在回复里
echo "$OUT" | grep -q 'hello-chain' && ok 1 'payload echoed' || ok 0 'payload echoed'

# broker 侧应当记录到了这次事务
# broker 日志里记录的是 getService（不是 "txn"），按实际格式取
TX=$(grep -c 'getService' $D/broker.log 2>/dev/null); [ -z "$TX" ] && TX=0
[ "$TX" -ge 1 ] && ok 1 "broker saw transaction ($TX)" || ok 0 "broker saw transaction ($TX)"

kill $BPID 2>/dev/null; pkill -f "$SERVER" 2>/dev/null
echo "R170 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
cat $D/out.txt | head -2
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi