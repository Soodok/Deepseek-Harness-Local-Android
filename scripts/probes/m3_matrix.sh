#!/system/bin/sh
# M3 回归组（R89）：一条命令跑完 14 项断言。
# 断言全部来自真实输出（日志/状态文件/目录），不看代码分支。
D=/data/local/tmp/m3r
PF=$D/props.txt
RC=$D/test.rc
LOG=$D/init.log
INIT=${INIT:-/data/local/tmp/miniinit}
PASS=0; FAIL=0; TOTAL=0

ok() {
    TOTAL=$((TOTAL+1))
    if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi
}

# 前置自检：文件存在 ≠ 可执行（2026-12-10 踩过 miniinit 丢执行位，12 项假红）
if [ ! -e "$INIT" ]; then
    echo "PRECHECK_FAIL INIT missing: $INIT"
    exit 2
fi
if [ ! -x "$INIT" ]; then
    echo "PRECHECK_FAIL INIT not executable (try: chmod 755 $INIT): $INIT"
    exit 2
fi

rm -rf $D; mkdir -p $D/socket
cat > $RC <<'EOF'
on boot
    mkdir /data/local/tmp/m3r/boot_dir 0755
    setprop m3.boot 1

service s_sleep /system/bin/toybox sleep 30
    class main

service s_once /system/bin/toybox echo ONCE_RAN
    class main
    oneshot
    disabled

on property:m3.go=1
    start s_once
EOF

# ★日志/状态文件指向自己的临时目录（默认是全局 /data/local/tmp/guest/dev）
export UB_STATE_FILE=$D/init.state UB_LOG_FILE=$LOG UB_STATS_FILE=$D/init.stats UB_PROP_FILE=$PF

# 1-5) 解析
OUT=$($INIT $RC --check 2>&1)
case "$OUT" in *"2 services"*) ok 1 'parse service count';; *) ok 0 'parse service count';; esac
case "$OUT" in *"0 sockets"*)  ok 1 'parse socket count';;  *) ok 0 'parse socket count';; esac
case "$OUT" in *"2 actions"*)  ok 1 'parse action count';;  *) ok 0 'parse action count';; esac
if echo "$OUT" | grep -q 'svc s_once .*oneshot'; then ok 1 'oneshot flag'; else ok 0 'oneshot flag'; fi
if echo "$OUT" | grep -q 'svc s_once .*disabled'; then ok 1 'disabled flag'; else ok 0 'disabled flag'; fi
# 6) --check 不启动服务
case "$OUT" in *"start "*) ok 0 'check does not start';; *) ok 1 'check does not start';; esac

# 7-8) boot 触发器
UB_SVC_LOG=null $INIT $RC --sockdir $D/socket --run-seconds 3 > $D/run1.log 2>&1
if [ -d $D/boot_dir ]; then ok 1 'boot trigger mkdir'; else ok 0 'boot trigger mkdir'; fi
if grep -q 'trigger boot' $LOG; then ok 1 'boot trigger logged'; else ok 0 'boot trigger logged'; fi
# 9) setprop 写进属性文件
if grep -q '^m3.boot=1' $PF; then ok 1 'setprop wrote prop'; else ok 0 'setprop wrote prop'; fi
# 10) disabled 服务默认不启动
if grep -q 'ONCE_RAN' $D/run1.log; then ok 0 'disabled not started'; else ok 1 'disabled not started'; fi

# 11-12) 属性触发器
rm -rf $D/boot_dir; : > $LOG
echo 'm3.go=1' >> $PF
UB_SVC_LOG=null $INIT $RC --sockdir $D/socket --run-seconds 3 > $D/run2.log 2>&1
if grep -q 'start s_once' $LOG; then ok 1 'property trigger start'; else ok 0 'property trigger start'; fi
if grep -q 'state=done' $D/init.state; then ok 1 'oneshot done state'; else ok 0 'oneshot done state'; fi

# 13) 状态文件里两个服务
NS=$(grep -c '^service ' $D/init.state 2>/dev/null)
[ -z "$NS" ] && NS=0
if [ "$NS" -ge 2 ]; then ok 1 'state file services'; else ok 0 'state file services'; fi
# 14) 正常收尾
if grep -q 'summary' $D/run2.log; then ok 1 'run completed'; else ok 0 'run completed'; fi

pkill -f 'toybox sleep 30' 2>/dev/null
echo "M3_MATRIX PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ] && [ "$TOTAL" -ge 8 ]; then exit 0; else exit 1; fi
