#!/system/bin/sh
# R235 门禁：多进程 —— 两个假 App 进程各自独立跑
# 判据：两个都存活、各自的包名/资源不同、各自打出 app_ready
DEX=${DEX:-/data/local/tmp/amshook.dex}
D=/data/local/tmp/r235run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D

HAPP_PKG=com.android.dreams.basic HAPP_CLASS=android.app.Application CLASSPATH=$DEX \
  timeout 18 app_process /system/bin AmsHook > $D/a.log 2>&1 &
PA=$!
sleep 5
HAPP_PKG=com.android.settings HAPP_CLASS=android.app.Application CLASSPATH=$DEX \
  timeout 18 app_process /system/bin AmsHook > $D/b.log 2>&1 &
PB=$!
sleep 5

[ -d /proc/$PA ] && ok 1 'proc A alive' || ok 0 'proc A alive'
[ -d /proc/$PB ] && ok 1 'proc B alive' || ok 0 'proc B alive'

grep -q 'PERF app_ready' $D/a.log && ok 1 'A app_ready' || ok 0 'A app_ready'
grep -q 'PERF app_ready' $D/b.log && ok 1 'B app_ready' || ok 0 'B app_ready'

grep -q 'pkg=com.android.dreams.basic' $D/a.log && ok 1 'A pkg correct' || ok 0 'A pkg correct'
grep -q 'pkg=com.android.settings' $D/b.log && ok 1 'B pkg correct' || ok 0 'B pkg correct'

# 两个进程的 Application 实例必须不同（不同进程各自一份）
AINST=$(grep -o 'initialApplication=[^ ]*' $D/a.log | head -1)
BINST=$(grep -o 'initialApplication=[^ ]*' $D/b.log | head -1)
if [ "$AINST" != "$BINST" ]; then ok 1 'distinct Application instances'; else ok 0 'distinct Application instances'; fi

wait 2>/dev/null
echo "R235 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi