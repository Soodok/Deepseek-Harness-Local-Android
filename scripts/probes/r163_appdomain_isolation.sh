#!/system/bin/sh
# R163b：App 域下宿主 servicemanager 是否被污染（R184 未做项之一）
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
PKG=app.dsh.lab.usbinder
DD=/data/user/0/$PKG/files
S=$DD/p.sock

B=$(service list 2>/dev/null | /system/bin/grep -c ':')
echo "host_svc_before=$B"
ok 1 'baseline captured'

run-as $PKG rm -f files/p.sock files/p.log 2>/dev/null
run-as $PKG sh -c "USBINDER_SOCK=$S ./files/br > files/p.log 2>&1 &" 2>/dev/null
sleep 2
for n in am pm wm power display input package window activity settings telephony wifi; do
  run-as $PKG sh -c "LD_PRELOAD=$DD/shim.so USBINDER_SOCK=$S ./files/srv $n > /dev/null 2>&1 &" 2>/dev/null
done
sleep 5

A=$(service list 2>/dev/null | /system/bin/grep -c ':')
echo "host_svc_during=$A delta=$((A-B))"
[ "$A" -eq "$B" ] && ok 1 "host servicemanager unchanged ($B -> $A)" || ok 0 "host changed ($B -> $A)"

R=$(logcat -d -t 200 2>/dev/null | /system/bin/grep -c 'registered again')
echo "registered_again=$R"
[ "$R" -eq 0 ] && ok 1 'no registered-again' || ok 0 "registered_again=$R"

OURS=$(run-as $PKG cat files/p.log 2>/dev/null | /system/bin/grep -c addService)
echo "our_broker_services=$OURS"
[ "$OURS" -ge 12 ] && ok 1 "our broker has 12 ($OURS)" || ok 0 "our broker ($OURS)"

echo "R163b PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL HOST $B->$A"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi