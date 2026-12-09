#!/system/bin/sh
# R248: 假 AMS + Application 在真机非 root 下连续 10 分钟稳定性
# 判据：跑满 600s 且无 fatal signal、无 BIND ERR、进程未被杀
PKG=app.dsh.runtime
D=/data/user/0/$PKG/files
DUR=${1:-600}
echo "duration=${DUR}s"
run-as $PKG rm -f $D/soak.log $D/soak.tail
logcat -c 2>/dev/null
T0=$(/system/bin/date +%s)
run-as $PKG sh -c "ANDROID_DATA=$D HAPP_CLASS=android.app.Application CLASSPATH=$D/amshook.dex timeout $DUR app_process /system/bin AmsHook > $D/soak.log 2>&1; echo rc=\$? > $D/soak.rc"
T1=$(/system/bin/date +%s)
echo "elapsed=$((T1-T0))s"
echo '==RC'; run-as $PKG cat $D/soak.rc 2>&1
echo '==KEYLINES'
run-as $PKG cat $D/soak.log 2>&1 | /system/bin/grep -E 'PERF|BIND returned|APP_STATE|MYAPP_ONCREATE|APP_CTX' | head -8
echo '==ERRORS'
run-as $PKG cat $D/soak.log 2>&1 | /system/bin/grep -c 'BIND ERR'
FAT=$(logcat -d 2>/dev/null | /system/bin/grep -c 'Fatal signal')
echo "fatal_signals=$FAT"
echo "R248 elapsed=$((T1-T0)) fatal=$FAT"