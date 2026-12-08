#!/system/bin/sh
# R176：服务命名空间污染取证（只读，不杀任何进程）
# 问题：AMS 构造时 getService(platform_compat) 拿到 BinderProxy 而本地实例缺失
# 假设待验：我们的 system_server 往**宿主** servicemanager 注册了服务（污染）
D=/data/local/tmp/r176
rm -rf $D; mkdir -p $D/log
cp /data/local/tmp/zy4.rc $D/zy.rc
export UB_STATE_FILE=$D/init.state UB_LOG_FILE=$D/init.log UB_STATS_FILE=$D/init.stats UB_PROP_FILE=$D/props.txt UB_SVC_LOGDIR=$D/log
export ANDROID_ROOT=/system ANDROID_DATA=/data UB_SVC_LOG=null
unset LD_PRELOAD DSH_BINDER_SHIM USBINDER_SOCK

host_svc() { service list 2>/dev/null | grep -c ':'; }

echo '==BASELINE'
B=$(host_svc); echo "HOST_SVC_BEFORE=$B"
PC0=$(service check platform_compat 2>&1); echo "PC_BEFORE=$PC0"
logcat -c 2>/dev/null

/data/local/tmp/miniinit $D/zy.rc --sockdir /dev/socket --seinfo=platform --setuid=1000 --setgid=1000 > $D/mini.out 2>&1 &
MP=$!
sleep 14
A=$(host_svc); echo "HOST_SVC_AFTER=$A"
PC1=$(service check platform_compat 2>&1); echo "PC_AFTER=$PC1"
echo '==POLLUTION'
echo "DELTA=$((A-B))"
kill $MP 2>/dev/null
ZP=$(grep -o 'pid=[0-9]*' $D/init.state 2>/dev/null | head -1 | cut -d= -f2)
[ -n "$ZP" ] && kill $ZP 2>/dev/null
logcat -d 2>/dev/null > $D/all.log

echo '==REGISTERED_AGAIN'
echo -n 'count='; grep -c 'registered again' $D/all.log
grep 'registered again' $D/all.log | head -4

echo '==OUR_PIDS'
PIDS=$(grep 'Entered the Android system server' $D/all.log | cut -d' ' -f4 | sort -u)
echo "pids=[$PIDS]"

ECHO_PID=0
for k in $PIDS; do
  T=$(grep " $k " $D/all.log 2>/dev/null | grep -c 'SystemServerTiming')
  PC=$(grep " $k " $D/all.log 2>/dev/null | grep -c 'StartPlatformCompatService')
  OBP=$(grep " $k " $D/all.log 2>/dev/null | grep 'OnBootPhase' | tail -1 | sed 's/.*SystemServerTiming: //')
  WH=$(grep " $k " $D/all.log 2>/dev/null | grep -E 'ClassCastException|NullPointerException' | head -1 | sed 's/.*Exception: //' | cut -c1-90)
  echo "pid=$k timing=$T platform_compat_start=$PC onboot=[$OBP]"
  [ -n "$WH" ] && echo "    why=$WH"
done

echo '==PC_TIMING_ANY'
grep 'StartPlatformCompatService' $D/all.log | head -3
echo '==FINAL_HEALTH'
getprop sys.boot_completed; service check activity 2>&1