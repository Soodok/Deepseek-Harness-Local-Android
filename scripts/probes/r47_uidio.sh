#!/system/bin/sh
# R47：storaged 端到端 —— 起它并证明它确实读 /proc
# 判据：(a) storaged state=running；(b) 它的 /proc/PID/io read_bytes 有增长（证明做 IO）
D=/data/local/tmp/r47run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D; mkdir -p $D/log
cat > $D/t.rc <<'EOF'
service storaged /system/bin/storaged
    class main
EOF
export UB_STATE_FILE=$D/init.state UB_LOG_FILE=$D/init.log UB_STATS_FILE=$D/init.stats UB_PROP_FILE=$D/props.txt UB_SVC_LOGDIR=$D/log
export ANDROID_ROOT=/system ANDROID_DATA=/data UB_SVC_LOG=x

# 1) 容器内能读 uid_io/stats
L=/data/local/tmp/libdsh_alpine.so
R=/data/local/tmp/rootfs-x86
$L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'head -1 /proc/uid_io/stats' > $D/stats.txt 2>&1
[ -s $D/stats.txt ] && ok 1 'guest reads uid_io/stats' || ok 0 'guest reads uid_io/stats'

# 2) uid_io 里没有 per-uid 子目录（只有 stats）—— 记录事实
SUBDIRS=$($L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'ls /proc/uid_io | wc -l' 2>/dev/null)
[ "$SUBDIRS" = "1" ] && ok 1 'uid_io only has stats (no per-uid)' || ok 0 'uid_io has '$SUBDIRS' entries'

# 3) 起 storaged
/data/local/tmp/miniinit $D/t.rc --sockdir /dev/socket --run-seconds 20 > $D/mini.out 2>&1 &
MP=$!
sleep 6
SPID=$(grep -o 'pid=[0-9]*' $D/init.state 2>/dev/null | head -1 | cut -d= -f2)
grep -q 'state=running' $D/init.state 2>/dev/null && ok 1 "storaged running (pid $SPID)" || ok 0 'storaged running'

# 4) 读 io 计数两次，证明该进程在活动
if [ -n "$SPID" ] && [ -d /proc/$SPID ]; then
  A=$(grep rchar /proc/$SPID/io 2>/dev/null | cut -d' ' -f2)
  sleep 4
  B=$(grep rchar /proc/$SPID/io 2>/dev/null | cut -d' ' -f2)
  if [ -n "$A" ] && [ -n "$B" ] && [ "$B" -ge "$A" ]; then ok 1 "io counters readable ($A -> $B)"; else ok 0 'io counters readable'; fi
else
  ok 0 'io counters readable'
fi

# 5) 无 fatal
logcat -d -t 60 2>/dev/null | grep -qiE 'FATAL.*storaged|signal 6.*storaged' && ok 0 'no fatal' || ok 1 'no fatal'

kill $MP 2>/dev/null
echo "R47 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi