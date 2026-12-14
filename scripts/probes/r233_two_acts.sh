#!/system/bin/sh
# r233_two_acts.sh —— R233 常驻门禁：假 AMS 上 Activity 的创建/登记/onCreate 三档。
#
# 判据（全部来自 AmsHook 的真实输出）：
#   1) LAUNCH_NEWACT 出现 2 次（两次启动）
#   2) mActivities size=2（两个都登记进 ActivityThread）
#   3) HLA_ERR 计数 = 0（onCreate 没有被异常打断）
#   4) 无 FATAL / 未捕获异常
#
# 架构说明：x86_64 模拟器上 Typeface 五个 native 字段全 null（R233 已记的环境缺陷），
# Activity 起不来，本门禁在 x86_64 记 SKIP（rc=3），不记 FAIL。
PKG=${PKG:-app.dsh.runtime}
ACT_APK=${ACT_APK:-/system/app/CaptivePortalLogin/CaptivePortalLogin.apk}
ACT_PKG=${ACT_PKG:-com.android.captiveportallogin}
ACT_CLS=${ACT_CLS:-com.android.captiveportallogin.CaptivePortalLoginActivity}
SECS=${SECS:-20}

abi=$(getprop ro.product.cpu.abi 2>/dev/null)
case "$abi" in
  x86_64) echo "SKIP r233 (abi=$abi: emulator Typeface native null, Activity 起不来)"; exit 3 ;;
esac

PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

for f in files/amshook.dex; do
  run-as $PKG test -f "$f" 2>/dev/null || { echo "PRECHECK_MISSING $PKG/$f"; echo 'R233_GATE=PRECHECK_FAIL'; exit 2; }
done

OUT=$(run-as $PKG sh -c "CLASSPATH=files/amshook.dex HAPP_CLASS=android.app.Application \
HAPP_ACT_APK=$ACT_APK HAPP_ACT_PKG=$ACT_PKG HAPP_ACT_CLS=$ACT_CLS \
timeout $SECS app_process /system/bin AmsHook" 2>&1)

# ★只数「真的造出对象」的行：类名不存在时 AmsHook 仍会打印 LAUNCH_NEWACT，
#   内容是 "ok null class=null" —— 只 grep 关键字会假绿（负对照实测踩到）。
N=$(echo "$OUT" | grep -cE 'LAUNCH_NEWACT[0-9]+ ok com\.')
ok "$( [ "$N" -ge 2 ] && echo 1 || echo 0 )" "two activity launches (got $N)"

case "$OUT" in *'mActivities size=2'*) ok 1 'mActivities size=2';; *) ok 0 'mActivities size=2';; esac

E=$(echo "$OUT" | grep -c 'HLA_ERR')
ok "$( [ "$E" -eq 0 ] && echo 1 || echo 0 )" "no HLA_ERR (got $E)"

case "$OUT" in *'FATAL EXCEPTION'*) ok 0 'no fatal exception';; *) ok 1 'no fatal exception';; esac

echo "R233_GATE PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1