#!/system/bin/sh
# R154-R159 归因门禁：六项服务在 system_server 存活期间出现，消失后回基线
CFG=/linkerconfig/ld.config.txt
BAK=/data/local/tmp/ld.config.safe.bak
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
PRECHECK=0
[ "$(id -u)" = "0" ] || { echo PRECHECK_NEED_ROOT; PRECHECK=1; }
[ -f "$BAK" ] || { echo PRECHECK_MISSING_BAK; PRECHECK=1; }
if [ "$PRECHECK" = 1 ]; then echo "R154_159_GATE=PRECHECK_FAIL"; exit 2; fi
echo PRECHECK_OK

cp $BAK $CFG
# ---- 负对照 1：基线时 power/display 必须不存在（证明判据有区分度）----
B_PW=$(service check power 2>/dev/null | grep -c '^Service power: not found')
B_DP=$(service check display 2>/dev/null | grep -c '^Service display: not found')
echo "baseline power_notfound=$B_PW display_notfound=$B_DP"
[ "$B_PW" -ge 1 ] && ok 1 "baseline: power absent (discrimination)" || ok 0 "baseline: power absent"
[ "$B_DP" -ge 1 ] && ok 1 "baseline: display absent (discrimination)" || ok 0 "baseline: display absent"

# ---- 打补丁并跑 system_server，期间轮询 ----
awk 'NR==31 && !d { print;
  print "namespace.default.search.paths += /apex/com.android.adbd/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.os.statsd/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.i18n/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.runtime/${LIB}/bionic";
  d=1; next }
NR==49 && !p { print;
  print "namespace.default.permitted.paths += /apex/com.android.adbd/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.os.statsd/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.i18n/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.art/${LIB}";
  p=1; next } { print }' $CFG > /data/local/tmp/ld.k
cat /data/local/tmp/ld.k > $CFG
L=$(/system/bin/toybox echo LINKER_OK 2>&1); case "$L" in *LINKER_OK*) ok 1 "linker healthy";; *) ok 0 "linker healthy"; cp $BAK $CFG;; esac
logcat -c 2>/dev/null
app_process -Djava.class.path=/system/framework/services.jar:/apex/com.android.art/javalib/service-art.jar /system/bin com.android.server.SystemServer > /dev/null 2>&1 &
BG=$!
echo "our_pid=$BG"
: > /data/local/tmp/six2.txt
i=0
while [ -d /proc/$BG ] && [ $i -lt 400 ]; do
  for n in activity package window power display input; do
    R=$(service check $n 2>/dev/null | tr -d '\r')
    case "$R" in *": found"*) echo "$n" >> /data/local/tmp/six2.txt;; esac
  done
  i=$((i+1))
done
echo "poll_loops=$i"
sort -u /data/local/tmp/six2.txt > /data/local/tmp/sixu.txt
HITS=$(wc -l < /data/local/tmp/sixu.txt)
echo "distinct_hits=$HITS"
cat /data/local/tmp/sixu.txt
[ "$HITS" -ge 6 ] && ok 1 "all six services appear while ours alive" || ok 0 "all six appear ($HITS)"
for n in power display; do
  if grep -qx "$n" /data/local/tmp/sixu.txt; then ok 1 "$n registered by our process (absent at baseline)"; else ok 0 "$n registered by our process"; fi
done

# ---- 进程死后回基线（证明服务归属我们的进程，且不留污染）----
sleep 2
kill $BG 2>/dev/null
sleep 3
A_PW=$(service check power 2>/dev/null | grep -c '^Service power: not found')
A_DP=$(service check display 2>/dev/null | grep -c '^Service display: not found')
echo "after power_notfound=$A_PW display_notfound=$A_DP"
[ "$A_PW" -ge 1 ] && ok 1 "power gone after our process dies" || ok 0 "power gone after exit"
[ "$A_DP" -ge 1 ] && ok 1 "display gone after our process dies" || ok 0 "display gone after exit"
cp $BAK $CFG
echo "===== SUMMARY ====="
T=$((PASS+FAIL))
echo "R154_159_GATE PASS=$PASS FAIL=$FAIL TOTAL=$T"
[ "$FAIL" = "0" ] && echo DELIVERABLE_R154_159=PASS || echo DELIVERABLE_R154_159=FAIL
echo EOFCAT