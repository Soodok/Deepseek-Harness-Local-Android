#!/system/bin/sh
# r149_clns1_gate.sh —— R149~R152 新判据：clns-1 墙能否被「改 linkerconfig」绕过
# 判据原文是「启动进度推进」，所以断言是「推进到哪一阶段」，不是「跑起来」
CFG=/linkerconfig/ld.config.txt
BAK=/data/local/tmp/ld.config.safe.bak
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
MISS=0
[ "$(id -u)" = "0" ] || { echo "PRECHECK_NEED_ROOT"; MISS=1; }
[ -e "$CFG" ] || { echo "PRECHECK_MISSING $CFG"; MISS=1; }
[ -e "$BAK" ] || { echo "PRECHECK_MISSING $BAK"; MISS=1; }
if [ "$MISS" = "1" ]; then echo "R149_GATE=PRECHECK_FAIL"; exit 2; fi

# 1) 基线：未改配置时应报 UnsatisfiedLinkError（证明墙存在）
cp $BAK $CFG
logcat -c 2>/dev/null
timeout 25 app_process -Djava.class.path=/system/framework/services.jar /system/bin com.android.server.SystemServer > /dev/null 2>&1 &
LP=$!; sleep 10
B=$(logcat -d 2>/dev/null | grep -c "UnsatisfiedLinkError")
echo "baseline_unsatisfied=$B"
if [ "$B" -ge 1 ]; then ok 1 "baseline shows clns-1 wall"; else ok 0 "baseline shows clns-1 wall"; fi
kill $LP 2>/dev/null; sleep 1

# 2) 改配置：加 apex search/permitted（不含 art search，避免 SIGSEGV）
awk '
NR==31 && !d { print;
  print "namespace.default.search.paths += /apex/com.android.adbd/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.os.statsd/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.i18n/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.runtime/${LIB}/bionic";
  d=1; next
}
NR==49 && !p { print;
  print "namespace.default.permitted.paths += /apex/com.android.adbd/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.os.statsd/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.i18n/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.art/${LIB}";
  p=1; next
} { print }' $CFG > /data/local/tmp/ld.gate
cat /data/local/tmp/ld.gate > $CFG
# linker 必须还活着（否则立即恢复）
R=$(/system/bin/toybox echo LINKER_OK 2>&1)
case "$R" in *LINKER_OK*) ok 1 "linker still functional after edit";; *) ok 0 "linker still functional"; cp $BAK $CFG;; esac

# 3) 改后推进：Timing 条数与最深阶段
logcat -c 2>/dev/null
timeout 40 app_process -Djava.class.path=/system/framework/services.jar:/apex/com.android.art/javalib/service-art.jar /system/bin com.android.server.SystemServer > /dev/null 2>&1 &
LP=$!; sleep 20
N=$(logcat -d 2>/dev/null | grep -c SystemServerTiming)
echo "timing_count=$N"
if [ "$N" -ge 40 ]; then ok 1 "progress advanced (timing=$N >= 40)"; else ok 0 "progress advanced (timing=$N)"; fi
P=$(logcat -d 2>/dev/null | grep -oE 'OnBootPhase_[0-9]+' | sort -u | tail -1)
echo "deepest_phase=$P"
case "$P" in OnBootPhase_1*|OnBootPhase_[2-9]*) ok 1 "reached $P (>= 100)";; *) ok 0 "reached $P";; esac
U=$(logcat -d 2>/dev/null | grep -c "UnsatisfiedLinkError")
echo "unsatisfied=$U (baseline was $B)"
if [ "$U" -eq 0 ]; then ok 1 "no UnsatisfiedLinkError after patch"; else ok 0 "no UnsatisfiedLinkError ($U)"; fi
kill $LP 2>/dev/null

# 恢复配置（可逆）
cp $BAK $CFG
echo "config_restored=$(md5sum $CFG | cut -c1-8)"

echo "===== SUMMARY ====="
T=$((PASS+FAIL))
echo "R149_GATE PASS=$PASS FAIL=$FAIL TOTAL=$T"
[ "$FAIL" = "0" ] && echo "DELIVERABLE_CLNS1=PASS" || echo "DELIVERABLE_CLNS1=FAIL"
echo EOFCAT