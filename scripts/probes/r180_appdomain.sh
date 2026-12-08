#!/system/bin/sh
# R180 门禁：非 root、App 域，broker 里注册 ≥12 个服务
PKG=app.dsh.lab.usbinder
DD=/data/user/0/$PKG/files
S=$DD/gb.sock
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

run-as $PKG rm -f files/gb.sock files/br.log 2>/dev/null
run-as $PKG sh -c "USBINDER_SOCK=$S ./files/br > files/br.log 2>&1 &" 2>/dev/null
sleep 2
L=$(run-as $PKG cat files/br.log 2>/dev/null | head -1)
case "$L" in *'broker ready'*) ok 1 'broker ready';; *) ok 0 "broker ready ($L)";; esac

i=0
for n in svc.a svc.b svc.c svc.d svc.e svc.f svc.g svc.h svc.i svc.j svc.k svc.l; do
  i=$((i+1))
  run-as $PKG sh -c "LD_PRELOAD=$DD/shim.so USBINDER_SOCK=$S ./files/srv $n > files/s$i.log 2>&1 &" 2>/dev/null
done
sleep 5

N=$(run-as $PKG cat files/br.log 2>/dev/null | /system/bin/grep -c addService)
echo "addService_count=$N"
[ "$N" -ge 12 ] && ok 1 "addService >= 12 ($N)" || ok 0 "addService ($N)"

U=$(run-as $PKG cat files/br.log 2>/dev/null | /system/bin/grep -o 'addService [a-z.]*' | sort -u | wc -l)
echo "unique=$U"
[ "$U" -ge 12 ] && ok 1 "unique services >= 12 ($U)" || ok 0 "unique ($U)"

H=$(run-as $PKG cat files/br.log 2>/dev/null | /system/bin/grep -o 'handle [0-9]*' | sort -u | wc -l)
echo "handles=$H"
[ "$H" -ge 12 ] && ok 1 "handles >= 12 ($H)" || ok 0 "handles ($H)"

OKS=$(run-as $PKG sh -c 'grep -l "registered" files/s*.log 2>/dev/null | wc -l' 2>/dev/null | tr -d ' \r')
echo "registered_logs=$OKS"
[ "$OKS" -ge 12 ] && ok 1 "12 service logs ($OKS)" || ok 0 "service logs ($OKS)"

echo '==SAMPLE'
run-as $PKG cat files/br.log 2>/dev/null | head -14
echo "R180 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL ADDS=$N UNIQ=$U"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi