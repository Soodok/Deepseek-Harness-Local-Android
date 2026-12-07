#!/system/bin/sh
# M7 压测 + RSS 采样（R250）。
# 可调：SAMPLES（默认 30）、SLEEP（默认 60 秒）、DURATION（默认 1800 秒）
LOG=/data/local/tmp/m7_soak_rss.log
JLOG=/data/local/tmp/m7_soak.log
SAMPLES=${SAMPLES:-30}
SLP=${SLEEP:-60}
DUR=${DURATION:-1800}
: > "$LOG"
HAPP_CLASS=android.app.Application CLASSPATH=/data/local/tmp/amshook.dex \
  timeout $DUR app_process /system/bin AmsHook > "$JLOG" 2>&1 &
i=0
while [ $i -lt $SAMPLES ]; do
    /system/bin/toybox sleep $SLP
    i=$((i+1))
    # ★不能用 pidof app_process：Android 14 的真实进程名是 app_process64。
    P=$(/system/bin/toybox pidof app_process64)
    [ -z "$P" ] && P=$(/system/bin/toybox pidof app_process)
    if [ -n "$P" ]; then
        set -- $(/system/bin/toybox cat /proc/$P/statm 2>/dev/null)
        R=$2
        echo "$i ${R:-NA}" >> "$LOG"
    else
        echo "$i DEAD" >> "$LOG"
    fi
done
echo SOAK_DONE
