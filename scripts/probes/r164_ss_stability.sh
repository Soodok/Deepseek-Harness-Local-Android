#!/system/bin/sh
# r164_ss_stability.sh - R164: system_server 稳定性 5 分钟（无崩溃）
# 前置已具备（R149-R152 打通 clns-1），故实测而非标 blocked
CFG=/linkerconfig/ld.config.txt
BAK=/data/local/tmp/ld.config.safe.bak
CP=/system/framework/services.jar:/apex/com.android.art/javalib/service-art.jar
DUR=$1
[ -z "$DUR" ] && DUR=300
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

[ "$(id -u)" = "0" ] || { echo PRECHECK_NEED_ROOT; echo "R164_GATE=PRECHECK_FAIL"; exit 2; }
[ -f "$BAK" ] || { echo PRECHECK_MISSING_BAK; echo "R164_GATE=PRECHECK_FAIL"; exit 2; }
echo "PRECHECK_OK dur=$DUR"

cp $BAK $CFG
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
  p=1; next } { print }' $CFG > /data/local/tmp/ld.164
cat /data/local/tmp/ld.164 > $CFG
L=$(/system/bin/toybox echo LINKER_OK 2>&1)
case "$L" in *LINKER_OK*) ok 1 "linker healthy after edit";; *) ok 0 "linker healthy"; cp $BAK $CFG;; esac

: > /data/local/tmp/span.txt
T0=$(date +%s)
RUNS=0
while :; do
  NOW=$(date +%s); EL=$((NOW-T0))
  [ $EL -ge $DUR ] && break
  logcat -c 2>/dev/null
  S=$(date +%s)
  timeout 120 app_process -Djava.class.path=$CP /system/bin com.android.server.SystemServer > /dev/null 2>&1
  E=$(date +%s)
  SPAN=$((E-S)); RUNS=$((RUNS+1))
  TIM=$(logcat -d 2>/dev/null | grep -c SystemServerTiming)
  AB=$(logcat -d 2>/dev/null | grep -c 'Abort message')
  echo "$RUNS $SPAN $TIM $AB" >> /data/local/tmp/span.txt
  echo "run=$RUNS lifespan=${SPAN}s timing=$TIM abort=$AB"
  [ $SPAN -ge $DUR ] && break
done
echo "total_runs=$RUNS"
MAXS=$(awk 'BEGIN{m=0} {if($2>m)m=$2} END{print m}' /data/local/tmp/span.txt)
echo "max_lifespan=${MAXS}s"
[ "${MAXS:-0}" -ge "$DUR" ] && ok 1 "survived ${DUR}s without crash" || ok 0 "survived ${DUR}s (max ${MAXS}s)"
ABT=$(awk '{s+=$4} END{print s+0}' /data/local/tmp/span.txt)
echo "total_aborts=$ABT"
[ "${ABT:-1}" -eq 0 ] && ok 1 "no abort across runs" || ok 0 "no abort ($ABT)"
TIMNOW=$(awk 'END{print $3}' /data/local/tmp/span.txt)
echo "last_run_timing=${TIMNOW:-0}"
[ "${TIMNOW:-0}" -ge 40 ] && ok 1 "negative control: starts (timing>=40)" || ok 0 "negative control: starts (${TIMNOW:-0})"

cp $BAK $CFG
echo "===== SUMMARY ====="
echo "R164_GATE PASS=$PASS FAIL=$FAIL TOTAL=$((PASS+FAIL))"
[ "$FAIL" = "0" ] && echo DELIVERABLE_R164=PASS || echo DELIVERABLE_R164=FAIL
echo EOFCAT