#!/system/bin/sh
# M7 30 分钟压测 + RSS 采样（R250）
LOG=/data/local/tmp/m7_soak_rss.log
JLOG=/data/local/tmp/m7_soak.log
: > "$LOG"
HAPP_CLASS=android.app.Application CLASSPATH=/data/local/tmp/amshook.dex \
  timeout 1800 app_process /system/bin AmsHook > "$JLOG" 2>&1 &
i=0
while [ $i -lt 30 ]; do
    /system/bin/toybox sleep 60
    i=$((i+1))
    P=$(/system/bin/toybox pidof app_process | /system/bin/toybox tail -1)
    if [ -n "$P" ]; then
        R=$(/system/bin/toybox cat /proc/$P/statm 2>/dev/null | /system/bin/toybox awk '{print $2}')
        echo "$i ${R:-NA}" >> "$LOG"
    else
        echo "$i DEAD" >> "$LOG"
    fi
done
echo SOAK_DONE
