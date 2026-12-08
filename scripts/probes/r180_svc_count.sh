#!/system/bin/sh
# R180：在我们自己的 broker 里注册 ≥12 个服务（真机 arm64）
D=/data/local/tmp/r180
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D
mkdir -p $D
BR=/data/local/tmp/broker
SRV=/data/local/tmp/server
SHIM=/data/local/tmp/libbinder_shim.so
[ -x $BR ] && ok 1 'broker present' || ok 0 'broker present'
[ -x $SRV ] && ok 1 'server present' || ok 0 'server present'
[ -f $SHIM ] && ok 1 'shim present' || ok 0 'shim present'

SOCK=$D/b.sock
rm -f $SOCK
USBINDER_SOCK=$SOCK $BR > $D/broker.log 2>&1 &
BP=$!
sleep 1
grep -q 'broker ready' $D/broker.log && ok 1 'broker ready' || ok 0 'broker ready'

i=0
for n in svc.a svc.b svc.c svc.d svc.e svc.f svc.g svc.h svc.i svc.j svc.k svc.l; do
  i=$((i+1))
  LD_PRELOAD=$SHIM USBINDER_SOCK=$SOCK $SRV $n > $D/s$i.log 2>&1 &
done
sleep 4

ADDS=$(grep -c addService $D/broker.log)
echo "addService_lines=$ADDS"
[ "$ADDS" -ge 12 ] && ok 1 "broker saw >=12 addService ($ADDS)" || ok 0 "broker addService ($ADDS)"

UNIQ=$(grep -o "addService [a-z.]*" $D/broker.log | sort -u | wc -l)
echo "unique_services=$UNIQ"
[ "$UNIQ" -ge 12 ] && ok 1 "unique names >=12 ($UNIQ)" || ok 0 "unique names ($UNIQ)"

ALIVE=0
for p in /proc/[0-9]*; do n=${p#/proc/}; C=$(tr -d '\0' < /proc/$n/cmdline 2>/dev/null); case "$C" in *'/data/local/tmp/server'*) ALIVE=$((ALIVE+1));; esac; done
echo "service_procs=$ALIVE"
[ "$ALIVE" -ge 12 ] && ok 1 "service processes >=12 ($ALIVE)" || ok 0 "service processes ($ALIVE)"

echo '==ADDS'; grep addService $D/broker.log | head -8
echo '==HANDLES'; grep -o 'handle [0-9]*' $D/broker.log | sort -u | tail -4

kill $BP 2>/dev/null
for p in /proc/[0-9]*; do n=${p#/proc/}; C=$(tr -d '\0' < /proc/$n/cmdline 2>/dev/null); case "$C" in *'/data/local/tmp/server'*|*'/data/local/tmp/broker'*) kill $n 2>/dev/null;; esac; done
rm -f $SOCK
echo "R180 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL ADDS=$ADDS UNIQ=$UNIQ ALIVE=$ALIVE"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi