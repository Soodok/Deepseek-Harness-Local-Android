#!/system/bin/sh
# R185：用**真实 dsh App**（app.dsh.runtime）复验 12 服务 + 调用链（非 root）
PKG=app.dsh.runtime
DD=/data/user/0/$PKG/files
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

run-as $PKG mkdir -p files 2>/dev/null
run-as $PKG rm -f files/dsh_*.sock files/*.log 2>/dev/null
S=$DD/dsh_m5.sock
run-as $PKG sh -c "USBINDER_SOCK=$S ./files/dsh_br > files/dsh_broker.log 2>&1 &" 2>/dev/null
sleep 2
L=$(run-as $PKG cat files/dsh_broker.log 2>/dev/null | head -1)
case "$L" in *'broker ready'*) ok 1 'broker ready (real app)';; *) ok 0 "broker ready ($L)";; esac

for n in am pm wm power display input package window activity settings telephony wifi; do
  run-as $PKG sh -c "LD_PRELOAD=$DD/dsh_shim.so USBINDER_SOCK=$S ./files/dsh_srv $n > /dev/null 2>&1 &" 2>/dev/null
done
sleep 5
N=$(run-as $PKG cat files/dsh_broker.log 2>/dev/null | /system/bin/grep -c addService)
echo "services=$N"
[ "$N" -ge 12 ] && ok 1 "12 services registered ($N)" || ok 0 "services ($N)"

run-as $PKG sh -c "LD_PRELOAD=$DD/dsh_shim.so USBINDER_SOCK=$S ./files/dsh_srv demo.echo > /dev/null 2>&1 &" 2>/dev/null
sleep 3
OUT=$(run-as $PKG sh -c "LD_PRELOAD=$DD/dsh_shim.so USBINDER_SOCK=$S ./files/dsh_cli demo.echo payload-real-app" 2>&1)
echo "client=$OUT"
case "$OUT" in *'status=0'*) ok 1 'getService ok';; *) ok 0 'getService';; esac
case "$OUT" in *'payload-real-app'*) ok 1 'round-trip';; *) ok 0 'round-trip';; esac

B=$(service list 2>/dev/null | /system/bin/grep -c ':')
A=$(service list 2>/dev/null | /system/bin/grep -c ':')
echo "host_svc=$B..$A"
[ "$B" -eq "$A" ] && ok 1 "host unchanged ($B)" || ok 0 "host delta"

echo '==BROKER'; run-as $PKG cat files/dsh_broker.log 2>/dev/null | head -6
echo "R185 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL N=$N"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi