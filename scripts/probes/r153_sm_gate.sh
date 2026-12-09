#!/system/bin/sh
# r153_sm_gate.sh - R153: system_server 与 servicemanager 的握手
CFG=/linkerconfig/ld.config.txt
BAK=/data/local/tmp/ld.config.safe.bak
PROBE=/data/local/tmp/svcprobe.dex
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
PRECHECK=0
[ "$(id -u)" = "0" ] || { echo "PRECHECK_NEED_ROOT"; PRECHECK=1; }
[ -f "$BAK" ] || { echo "PRECHECK_MISSING $BAK"; PRECHECK=1; }
[ -f "$PROBE" ] || { echo "PRECHECK_MISSING $PROBE"; PRECHECK=1; }
[ -f "$CFG" ] || { echo "PRECHECK_MISSING $CFG"; PRECHECK=1; }
if [ "$PRECHECK" = "1" ]; then echo "R153_GATE=PRECHECK_FAIL"; exit 2; fi
echo "PRECHECK_OK"

# ---------- A. 独立探针：本环境能否与 servicemanager 对话 ----------
cp $BAK $CFG
timeout 40 app_process -Djava.class.path=$PROBE /system/bin SvcProbe > /data/local/tmp/a1.txt 2>&1
A_RC=$?
echo "probe_rc=$A_RC"
A_CNT=$(sed -n 's/.*SVC_COUNT=([0-9]+).*/\1/p' /data/local/tmp/a1.txt | head -1)
A_CNT=$(grep -o 'SVC_COUNT=[0-9]*' /data/local/tmp/a1.txt | head -1 | cut -d= -f2)
A_DESC=$(grep -c 'desc=android.app.IActivityManager' /data/local/tmp/a1.txt)
echo "svc_count=$A_CNT act_desc=$A_DESC"
[ "${A_CNT:-0}" -ge 200 ] && ok 1 "probe lists >=200 services" || ok 0 "probe lists >=200 services (got ${A_CNT:-0})"
[ "${A_DESC:-0}" -ge 1 ] && ok 1 "probe resolves activity binder" || ok 0 "probe resolves activity binder"

# ---------- B. 负对照：未打补丁时 system_server 起不来 ----------
cp $BAK $CFG
logcat -c 2>/dev/null
timeout 25 app_process -Djava.class.path=/system/framework/services.jar /system/bin com.android.server.SystemServer > /data/local/tmp/b1.txt 2>&1
B_UNSAT=$(logcat -d 2>/dev/null | grep -c UnsatisfiedLinkError)
echo "baseline_unsatisfied=$B_UNSAT"
[ "$B_UNSAT" -ge 1 ] && ok 1 "baseline hits clns-1 wall" || ok 0 "baseline hits clns-1 wall"

# ---------- C. 打补丁后：system_server 走到 AMS 构造（说明 getService 真被执行）----------
awk 'NR==31 && !d { print;
  print "namespace.default.search.paths += /apex/com.android.adbd/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.os.statsd/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.i18n/${LIB}";
  print "namespace.default.search.paths += /apex/com.android.runtime/${LIB}/bionic";
  d=1; next }
NR==49 && !p { print;
  print "namespace.default.permitted.paths += /apex/com.android.abdd/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.os.statsd/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.i18n/${LIB}";
  print "namespace.default.permitted.paths += /apex/com.android.art/${LIB}";
  p=1; next } { print }' $CFG > /data/local/tmp/ld.gate
sed -i 's#/apex/com.android.abdd/#/apex/com.android.adbd/#' /data/local/tmp/ld.gate 2>/dev/null
cat /data/local/tmp/ld.gate > $CFG
L=$(/system/bin/toybox echo LINKER_OK 2>&1)
case "$L" in *LINKER_OK*) ok 1 "linker healthy after edit";; *) ok 0 "linker healthy after edit"; cp $BAK $CFG;; esac
logcat -c 2>/dev/null
timeout 30 app_process -Djava.class.path=/system/framework/services.jar:/apex/com.android.art/javalib/service-art.jar /system/bin com.android.server.SystemServer > /data/local/tmp/c1.txt 2>&1
logcat -d > /data/local/tmp/c1.log 2>/dev/null
C_TIM=$(grep -c SystemServerTiming /data/local/tmp/c1.log)
C_AMS=$(grep -c 'StartActivityManager took to complete' /data/local/tmp/c1.log)
C_APPOPS=$(grep -c 'AppOpsService published' /data/local/tmp/c1.log)
C_SVC=$(grep -c 'SystemServiceManager: Starting' /data/local/tmp/c1.log)
echo "timing=$C_TIM ams_started=$C_AMS appops_called=$C_APPOPS svc_started=$C_SVC"
[ "${C_TIM:-0}" -ge 40 ] && ok 1 "progress >=40 timing" || ok 0 "progress >=40 timing (${C_TIM:-0})"
[ "${C_SVC:-0}" -ge 10 ] && ok 1 "SystemServiceManager started >=10" || ok 0 "SystemServiceManager started >=10 (${C_SVC:-0})"
[ "${C_AMS:-0}" -ge 1 ] && ok 1 "ActivityManagerService constructed (needs ServiceManager)" || ok 0 "ActivityManagerService constructed"
[ "${C_APPOPS:-0}" -ge 1 ] && ok 1 "AppOpsService published (servicemanager getService + publish worked)" || ok 0 "AppOpsService published"

# ---------- D. 负对照：六项服务不是我们注册的（供 R154-R159 定 blocked）----------
cp $BAK $CFG
REG=$(logcat -d 2>/dev/null | grep -c 'registered again')
echo "registered_again=$REG"
if [ "$REG" -eq 0 ]; then ok 1 "no duplicate registration by our process"; else ok 0 "no duplicate registration"; fi

echo "===== SUMMARY ====="
T=$((PASS+FAIL))
echo "R153_GATE PASS=$PASS FAIL=$FAIL TOTAL=$T"
[ "$FAIL" = "0" ] && echo "DELIVERABLE_R153=PASS" || echo "DELIVERABLE_R153=FAIL"
echo EOFCAT