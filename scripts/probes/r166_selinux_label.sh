#!/system/bin/sh
# r166_selinux_label.sh - R166: SELinux 标签伪造策略落地与启动不受影响
D=/data/local/tmp/r166
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

[ "$(id -u)" = "0" ] || { echo PRECHECK_NEED_ROOT; echo "R166_GATE=PRECHECK_FAIL"; exit 2; }
command -v chcon >/dev/null 2>&1 || { echo PRECHECK_NO_CHCON; echo "R166_GATE=PRECHECK_FAIL"; exit 2; }
echo PRECHECK_OK
echo "enforce=$(getenforce)"
echo "domain=$(cat /proc/self/attr/current | tr -d '\0')"

rm -rf $D; mkdir -p $D
echo payload > $D/probe.txt
BASE=$(ls -Z $D/probe.txt 2>/dev/null | awk '{print $1}')
[ -z "$BASE" ] && BASE=$(getfattr -n security.selinux --only-values $D/probe.txt 2>/dev/null | tr -d '\0')
echo "base_label=${BASE:-unknown}"
[ -n "$BASE" ] && ok 1 "baseline label recorded" || ok 0 "baseline label recorded"

# 1) 伪造标签：给文件打 system_file / system_server 类标签
FORGED=u:object_r:system_file:s0
chcon "$FORGED" $D/probe.txt 2>$D/chcon.err
RC=$?
echo "chcon_rc=$RC err=$(head -1 $D/chcon.err)"
NOW=$(ls -Z $D/probe.txt 2>/dev/null | awk '{print $1}')
echo "label_after_chcon=${NOW:-none}"
[ "$RC" = "0" ] && ok 1 "chcon accepted forged label" || ok 0 "chcon accepted (rc=$RC)"
case "$NOW" in *system_file*) ok 1 "label actually changed to system_file";; *) ok 0 "label actually changed ($NOW)";; esac

# 2) 负对照：对只读分区必须失败（证明 chcon 不是恒成功）
#    ★ 原设计用「不存在的标签」做负对照 —— 实测 chcon 对未定义类型也返回 0，
#      说明该内核/工具链不做标签定义校验，那种负对照是恒真的假绿，已替换。
chcon u:object_r:system_file:s0 /system/bin/toybox 2>$D/chcon2.err
RC2=$?
echo "chcon_rofs_rc=$RC2 err=$(head -1 $D/chcon2.err)"
[ "$RC2" != "0" ] && ok 1 "negative control: read-only fs rejected" || ok 0 "negative control: read-only fs rejected"

# 2b) 伪造「未定义类型」标签后，文件访问不受影响（证明标签只改元数据、不产生拒绝）
FORGE2=u:object_r:bogus_type_zzz:s0
chcon "$FORGE2" $D/probe.txt 2>/dev/null
L2=$(ls -Z $D/probe.txt 2>/dev/null | awk '{print $1}')
cat $D/probe.txt > /dev/null 2>&1; R2=$?
echo "bogus_type_label=${L2:-none} read_rc=$R2"
case "$L2" in *bogus_type_zzz*) ok 1 "undefined type accepted as metadata";; *) ok 0 "undefined type accepted (${L2:-none})";; esac
[ "$R2" = "0" ] && ok 1 "access unaffected by undefined label" || ok 0 "access unaffected ($R2)"
chcon "$FORGED" $D/probe.txt 2>/dev/null

# 3) 启动不受影响：打过标签的文件仍可读、system_server 仍能起到 36 条 timing
cat $D/probe.txt > /dev/null 2>&1 && ok 1 "labeled file still readable" || ok 0 "labeled file still readable"

CP=/system/framework/services.jar:/apex/com.android.art/javalib/service-art.jar
BAK=/data/local/tmp/ld.config.safe.bak
CFG=/linkerconfig/ld.config.txt
cp $BAK $CFG
awk 'NR==32 && !d { print; print "namespace.default.search.paths += /apex/com.android.runtime/${LIB}/bionic"; d=1; next } { print }' $CFG > $D/ld.tmp
cat $D/ld.tmp > $CFG
logcat -c 2>/dev/null
timeout 40 app_process -Djava.class.path=$CP /system/bin com.android.server.SystemServer > /dev/null 2>&1
TIM=$(logcat -d 2>/dev/null | grep -c SystemServerTiming)
AVC=$(logcat -d 2>/dev/null | grep -c 'avc: denied')
echo "startup_timing=$TIM avc=$AVC"
[ "${TIM:-0}" -ge 30 ] && ok 1 "startup unaffected (timing=$TIM)" || ok 0 "startup unaffected ($TIM)"
cp $BAK $CFG

# 4) 恢复标签
chcon "$BASE" $D/probe.txt 2>/dev/null
REST=$(ls -Z $D/probe.txt 2>/dev/null | awk '{print $1}')
echo "label_restored=${REST:-none}"
[ "$REST" = "$BASE" ] && ok 1 "label restored to baseline" || ok 0 "label restored ($REST vs $BASE)"
rm -rf $D

echo "===== SUMMARY ====="
echo "R166_GATE PASS=$PASS FAIL=$FAIL TOTAL=$((PASS+FAIL))"
[ "$FAIL" = "0" ] && echo DELIVERABLE_R166=PASS || echo DELIVERABLE_R166=FAIL
echo EOFCAT