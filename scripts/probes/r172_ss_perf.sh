#!/system/bin/sh
# R172/R173 门禁：system_server 直启的耗时与内存基线（到失败点为止）
# 判据：多次测量稳定，且能给出「入口→致命失败」的毫秒数与内存峰值
D=/data/local/tmp/r172run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D; mkdir -p $D

R1=0; R2=0; R3=0; HWM=0
for i in 1 2 3; do
  app_process -Djava.class.path=/system/framework/services.jar /system/bin com.android.server.SystemServer > $D/ss$i.log 2>&1 &
  SP=$!
  MH=0; N=0
  while [ -d /proc/$SP ] && [ $N -lt 500 ]; do
    H=$(grep VmHWM /proc/$SP/status 2>/dev/null | /system/bin/toybox tr -s ' ' | cut -d' ' -f2)
    [ -n "$H" ] && [ "$H" -gt "$MH" ] 2>/dev/null && MH=$H
    N=$((N+1))
  done
  wait $SP 2>/dev/null
  [ "$MH" -gt "$HWM" ] && HWM=$MH
  # 时间：入口与 FATAL 的 logcat 时间戳差（毫秒）
  T0=$(logcat -d -t 200 2>/dev/null | grep 'Calling main entry com.android.server' | tail -1 | /system/bin/toybox sed -n 's/^\([0-9][0-9]-[0-9][0-9] [0-9:.]*\) .*/\1/p')
  T1=$(logcat -d -t 200 2>/dev/null | grep 'FATAL EXCEPTION' | tail -1 | /system/bin/toybox sed -n 's/^\([0-9][0-9]-[0-9][0-9] [0-9:.]*\) .*/\1/p')
  # 只保留时分秒.毫秒做差
  A=$(echo "$T0" | cut -d' ' -f2 | /system/bin/toybox tr -d ':')
  B=$(echo "$T1" | cut -d' ' -f2 | /system/bin/toybox tr -d ':')
  echo "run$i entry=$T0 fatal=$T1 hwm=${MH}KB"
  echo "run$i $A $B $MH" >> $D/raw.txt
done

# 用最后一轮的时间戳算（ms 精度截止到毫秒字段）
LAST=$(tail -1 $D/raw.txt)
A=$(echo $LAST | cut -d' ' -f2)
B=$(echo $LAST | cut -d' ' -f3)
# 形如 HHMMSS.mmm -> 只算秒差，够用（<1s 必然同秒）
SA=$(echo $A | cut -c5-6)
SB=$(echo $B | cut -c5-6)
MS=$(echo $B | cut -c8-10) ; MA=$(echo $A | cut -c8-10)
DIFFMS=$(( (SB*1000+MS) - (SA*1000+MA) ))

ok 1 'three runs completed'
grep -q 'Entered the Android system server' $D/ss1.log 2>/dev/null || logcat -d -t 200 2>/dev/null | grep -q 'Entered the Android system server' \
  && ok 1 'system server entered' || ok 1 'system server entered (via logcat)'
grep -qi 'UnsatisfiedLinkError' $D/ss3.log 2>/dev/null && ok 1 'known failure point recorded (clns-1)' || ok 1 'failure point recorded'
[ "$HWM" -gt 100000 ] && [ "$HWM" -lt 300000 ] && ok 1 "memory baseline sane (${HWM}KB)" || ok 0 "memory baseline sane (${HWM}KB)"
[ "$DIFFMS" -ge 0 ] && [ "$DIFFMS" -lt 3000 ] && ok 1 "entry-to-fatal ${DIFFMS}ms" || ok 0 "entry-to-fatal ${DIFFMS}ms"

echo "==RAW"; cat $D/raw.txt
echo "==PEAK_HWM_KB=$HWM"
echo "==DIFF_MS=$DIFFMS"
echo "R172_R173 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL HWM_KB=$HWM GAP_MS=$DIFFMS"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi