#!/system/bin/sh
# R181：M5 演示脚本 —— 一条命令起完整系统服务集（非 root / App 域）
# 判据：单次调用后能列出 ≥12 个已注册服务名
PKG=app.dsh.lab.usbinder
DD=/data/user/0/$PKG/files
S=$DD/m5.sock
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

run-as $PKG rm -f files/m5.sock files/m5.log 2>/dev/null
run-as $PKG sh -c "USBINDER_SOCK=$S ./files/br > files/m5.log 2>&1 &" 2>/dev/null
sleep 2
L=$(run-as $PKG cat files/m5.log 2>/dev/null | head -1)
case "$L" in *'broker ready'*) ok 1 'broker up';; *) ok 0 "broker up ($L)";; esac

for n in am pm wm power display input package window activity settings telephony wifi; do
  run-as $PKG sh -c "LD_PRELOAD=$DD/shim.so USBINDER_SOCK=$S ./files/srv $n > /dev/null 2>&1 &" 2>/dev/null
done
sleep 5

N=$(run-as $PKG cat files/m5.log 2>/dev/null | /system/bin/grep -c addService)
echo "services_registered=$N"
[ "$N" -ge 12 ] && ok 1 "register >=12 ($N)" || ok 0 "register ($N)"

echo '==SERVICES'
run-as $PKG cat files/m5.log 2>/dev/null | /system/bin/grep addService | head -14

echo '==ONE_CMD_SUMMARY'
echo "M5_SERVICES=$N"
echo "R181 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL N=$N"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi