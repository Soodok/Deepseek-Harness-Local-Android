#!/system/bin/sh
# R110：补齐属性后 zygote 能起（无 fork）—— 给 zygote 需要的 ro.* 属性，验证它能启动到 accept
D=/data/local/tmp/r110
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D/log
# zygote 依赖的关键属性（从 framework 常用项整理）
cat > $D/props.txt <<'EOF'
ro.build.version.sdk=34
ro.product.cpu.abi=x86_64
ro.product.cpu.abilist=x86_64
ro.zygote=zygote64
ro.debuggable=1
ro.secure=0
ro.hardware=ranchu
ro.build.fingerprint=google/sdk_gphone64_x86_64/emu64xa:14/UE1A.230829.036/11224213:userdebug/dev-keys
dalvik.vm.heapsize=512m
dalvik.vm.heapstartsize=8m
dalvik.vm.heapgrowthlimit=256m
dalvik.vm.isa.x86_64.variant=x86_64
dalvik.vm.isa.x86_64.features=default
EOF

cat > $D/t.rc <<'EOF'
service zyg110 /system/bin/app_process64 -Xzygote /system/bin --zygote --socket-name=zygote_secondary
    class main
    user root
    group root
    socket zygote_secondary stream 0660 root system
    socket usap_pool_secondary seqpacket 0660 root system
EOF

export UB_STATE_FILE=$D/init.state UB_LOG_FILE=$D/init.log UB_STATS_FILE=$D/init.stats UB_PROP_FILE=$D/props.txt UB_SVC_LOGDIR=$D/log
export ANDROID_ROOT=/system ANDROID_DATA=/data
UB_SVC_LOG=x /data/local/tmp/miniinit $D/t.rc --sockdir /dev/socket --run-seconds 25 > $D/run.log 2>&1 &
sleep 8

echo '==STATE' >> $D/out.txt
cat $D/init.state >> $D/out.txt 2>&1
grep -q 'state=running' $D/init.state && ok 1 'zygote running' || ok 0 'zygote running'

[ -S /dev/socket/zygote_secondary ] && ok 1 'zygote socket' || ok 0 'zygote socket'

# ★zygote 用 ALOG 写日志（走 logcat），$D/log/zyg110.log 是 0 字节 —— 要在 logcat 里查
# ★本机没有 awk（toybox: Unknown command awk），用 grep -o + cut
ZPID=$(grep -o 'pid=[0-9]*' $D/init.state 2>/dev/null | head -1 | cut -d= -f2)
if [ -n "$ZPID" ]; then
  logcat -d 2>/dev/null | grep -q " $ZPID .*Accepting command socket connections" \
    && ok 1 "zygote accepting (pid $ZPID)" || ok 0 "zygote accepting (pid $ZPID)"
else
  ok 0 'zygote accepting (no pid)'
fi
# 启动耗时（ZygoteInit 完成时间）
ZT=$(logcat -d 2>/dev/null | grep " $ZPID " | grep -o 'ZygoteInit took to complete: [0-9]*ms' | head -1)
echo "ZygoteInit: $ZT" >> $D/out.txt
[ -n "$ZT" ] && ok 1 "zygote init timing ($ZT)" || ok 0 'zygote init timing'

wait 2>/dev/null
sleep 1
cat $D/out.txt
echo "R110 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
pkill -f miniinit 2>/dev/null
rm -f /dev/socket/zygote_secondary /dev/socket/usap_pool_secondary
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi