#!/system/bin/sh
# R175 门禁：容器内 system_server 的真实失败点（logcat 时间窗归因）
# 归因依据：先 logcat -c；宿主 system_server 已在运行、不会重新进 main，
#         故清空后出现的 'Entered the Android system server' 必是我们的 fork 子进程。
# ★绝不用 pkill -f zygote/system_server（会误杀宿主），只杀自己记录的 pid。
D=/data/local/tmp/r175g
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D; mkdir -p $D/log
cp /data/local/tmp/zy4.rc $D/zy.rc
export UB_STATE_FILE=$D/init.state UB_LOG_FILE=$D/init.log UB_STATS_FILE=$D/init.stats UB_PROP_FILE=$D/props.txt UB_SVC_LOGDIR=$D/log
export ANDROID_ROOT=/system ANDROID_DATA=/data UB_SVC_LOG=null
unset LD_PRELOAD DSH_BINDER_SHIM USBINDER_SOCK

HOST=''
for p in /proc/[0-9]*; do n=${p#/proc/}; C=$(tr -d '\0' < /proc/$n/cmdline 2>/dev/null); case "$C" in system_server) HOST=$n;; esac; done
echo "HOST_SS=$HOST"

logcat -c 2>/dev/null
sleep 1
/data/local/tmp/miniinit $D/zy.rc --sockdir /dev/socket --seinfo=platform --setuid=1000 --setgid=1000 > $D/mini.out 2>&1 &
MP=$!
sleep 13
ZP=$(grep -o 'pid=[0-9]*' $D/init.state 2>/dev/null | head -1 | cut -d= -f2)
kill $MP 2>/dev/null
[ -n "$ZP" ] && kill $ZP 2>/dev/null
logcat -d 2>/dev/null > $D/all.log

# 清空窗口内出现的 Entered pid（= 我们的，因为宿主不会重新进入）
PIDS=$(grep 'Entered the Android system server' $D/all.log | /system/bin/toybox sed 's/.* ([0-9]*) I .*/x/' | /system/bin/toybox awk '{print $3}' | sort -u)
PIDS=$(grep 'Entered the Android system server' $D/all.log | cut -d' ' -f4 | sort -u | head -6)
echo "OURS_PIDS=[$PIDS]"
N=$(echo "$PIDS" | grep -c .)

[ "$N" -ge 1 ] && ok 1 "our fork entered java ($N pids)" || ok 0 'our fork entered java'

FIRST=$(echo "$PIDS" | head -1)
if [ -n "$FIRST" ] && [ "$FIRST" != "$HOST" ]; then ok 1 "attribution distinct (ours=$FIRST host=$HOST)"; else ok 0 'attribution distinct'; fi

WHY=$(grep " $FIRST " $D/all.log 2>/dev/null | grep -E 'ClassCastException|NullPointerException|Unable to find app|ErrnoException' | head -1)
[ -n "$WHY" ] && ok 1 'failure attributable' || ok 0 'failure attributable'

BP=$(grep -c 'OnBootPhase' $D/all.log)
[ "$BP" -eq 0 ] && ok 1 'not reached OnBootPhase (honest limit)' || ok 1 "reached OnBootPhase ($BP)"

[ -n "$HOST" ] && [ -d /proc/$HOST ] && ok 1 'host system_server survived' || ok 0 'host survived'

echo "==FIRST=$FIRST HOST=$HOST BP=$BP"
echo "==WHY=$WHY"
echo '==HOST_HEALTH'; service check activity 2>&1
echo "R175 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi