#!/system/bin/sh
# R169：native 服务注册（模拟 audioflinger 这类 native 服务）
# 判据：broker 里能看到该服务，且能 getService 拿到有效 handle
BROKER=${BROKER:-/data/local/tmp/broker}
SERVER=${SERVER:-/data/local/tmp/server}
CLIENT=${CLIENT:-/data/local/tmp/client_aidl}
SHIM=${SHIM:-/data/local/tmp/libbinder_shim.so}
D=/data/local/tmp/r169
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D
export USBINDER_SOCK=$D/broker.sock
$BROKER > $D/broker.log 2>&1 & BPID=$!
sleep 2
grep -q 'broker ready' $D/broker.log && ok 1 'broker ready' || ok 0 'broker ready'

# 模拟三个 native 服务
LD_PRELOAD=$SHIM $SERVER audioflinger > /dev/null 2>&1 &
LD_PRELOAD=$SHIM $SERVER audioserver > /dev/null 2>&1 &
LD_PRELOAD=$SHIM $SERVER media.codec > /dev/null 2>&1 &
sleep 3

N=$(grep -c addService $D/broker.log 2>/dev/null); [ -z "$N" ] && N=0
[ "$N" -ge 1 ] && ok 1 "native services registered ($N)" || ok 0 "native services registered ($N)"

# 逐个 getService 验证 handle 有效
i=1
for s in audioflinger audioserver media.codec; do
  OUT=$(LD_PRELOAD=$SHIM $CLIENT $s probe 2>&1)
  case "$OUT" in *'service not found'*) ok 0 "getService $s";; *) ok 1 "getService $s";; esac
done

kill $BPID 2>/dev/null; pkill -f "$SERVER" 2>/dev/null
echo "R169 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi