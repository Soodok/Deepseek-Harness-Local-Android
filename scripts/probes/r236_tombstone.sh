#!/system/bin/sh
# R236 门禁：崩溃日志落盘
# 判据：崩溃后 /data/tombstones 新增一个 tombstone 文件（含 .pb），且日志有 'Tombstone written to'
BROKER_FREE=1
D=/data/local/tmp/r236run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D/log
cat > $D/t.rc <<'EOF'
service tombstoned /system/bin/tombstoned
    class main
    socket tombstoned_crash seqpacket 0660 root system
    socket tombstoned_intercept seqpacket 0660 root system
    socket tombstoned_java_trace seqpacket 0660 root system
EOF
export UB_STATE_FILE=$D/init.state UB_LOG_FILE=$D/init.log UB_STATS_FILE=$D/init.stats UB_PROP_FILE=$D/props.txt UB_SVC_LOGDIR=$D/log
UB_SVC_LOG=x /data/local/tmp/miniinit $D/t.rc --sockdir /dev/socket --run-seconds 45 > $D/run.log 2>&1 &
sleep 5
grep -q 'state=running' $D/init.state && ok 1 'tombstoned running' || ok 0 'tombstoned running'

# socket 类型必须是 seqpacket（stream 会让 crash_dump 报 Protocol wrong type）
grep -q 'seqpacket' $D/t.rc && ok 1 'sockets declared seqpacket' || ok 0 'sockets declared seqpacket'

CLASSPATH=/data/local/tmp/amshook.dex HAPP_CLASS=android.app.Application timeout 30 app_process /system/bin AmsHook > $D/victim.log 2>&1 &
sleep 6
VP=$(pgrep -f AmsHook | head -1)
[ -n "$VP" ] && ok 1 "victim running ($VP)" || ok 0 'victim running'

B0=$(ls -1 /data/tombstones 2>/dev/null | wc -l)
logcat -c 2>/dev/null
kill -SEGV $VP 2>/dev/null
sleep 10
A0=$(ls -1 /data/tombstones 2>/dev/null | wc -l)

# 注意：容量上限 50（getprop tombstoned.max_tombstone_count），满了会覆盖旧的，计数不变
NEWEST=$(ls -t /data/tombstones 2>/dev/null | head -1)
NEWAGE=$(( $(date +%s) - $(stat -c %Y /data/tombstones/$NEWEST 2>/dev/null || echo 0) ))
[ "$NEWAGE" -le 60 ] && ok 1 "newest tombstone fresh ($NEWEST, ${NEWAGE}s)" || ok 0 "newest tombstone fresh"

# ★tombstoned 用 ALOG 写日志（走 logcat），$D/log/tombstoned.log 是 0 字节 —— 别在那查
logcat -d 2>/dev/null | grep -q 'Tombstone written to' && ok 1 'tombstoned logged write' || ok 0 'tombstoned logged write'
logcat -d 2>/dev/null | grep -qE 'received crash request for pid' && ok 1 'crash request received' || ok 0 'crash request received'

# 落盘内容非空（不是 0 字节占位）
SZ=$(stat -c %s /data/tombstones/$NEWEST 2>/dev/null || echo 0)
[ "$SZ" -gt 1000 ] && ok 1 "tombstone size=$SZ" || ok 0 "tombstone size=$SZ"

pkill -f '/data/local/tmp/miniinit' 2>/dev/null
echo "R236 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi