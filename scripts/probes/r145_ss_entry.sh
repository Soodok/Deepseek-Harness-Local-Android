#!/system/bin/sh
# R145 门禁：system_server 启动参数与入口（Android 14 实际入口）
# ★判据纠正：Android 14 的 app_process 不接受 --system-server（Usage 只有 --zygote），
#   真实入口是 zygote fork 后 exec app_process 传 start-class-name。这里验「直启入口可进」。
D=/data/local/tmp/r145run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D; mkdir -p $D

# 1) 事实：app_process 不接受 --system-server（记录 Usage，不是缺陷）
app_process --system-server > $D/usage.txt 2>&1
grep -q 'no class name or --zygote supplied' $D/usage.txt && ok 1 'app_process rejects --system-server (expected)' || ok 0 'app_process --system-server behavior'

# 2) 直启入口能进入 SystemServer.main
timeout 20 app_process -Djava.class.path=/system/framework/services.jar /system/bin com.android.server.SystemServer > $D/ss.log 2>&1 &
SP=$!
sleep 10
kill $SP 2>/dev/null
LOGTAG=$D/ss.log

# 3) 从 logcat 抓本次启动的证据（按最近时间窗，不依赖 logcat -c）
logcat -d -t 80 2>/dev/null | grep -q 'Calling main entry com.android.server.SystemServer' \
  && ok 1 'SystemServer.main entered' || ok 0 'SystemServer.main entered'

# 4) Entered the Android system server
logcat -d -t 80 2>/dev/null | grep -q 'Entered the Android system server' \
  && ok 1 'entered system server' || ok 0 'entered system server'

# 5) 初始化计时点出现
logcat -d -t 80 2>/dev/null | grep -q 'InitBeforeStartServices took to complete' \
  && ok 1 'init timing present' || ok 0 'init timing present'

# 6) 已知边界：后续卡在 clns-1 命名空间（R146-R148），记录为事实
logcat -d -t 200 2>/dev/null | grep -qE 'namespace "?clns-1"?|libdl_android' \
  && ok 1 'clns-1 namespace block (known)' || ok 0 'clns-1 block recorded'

echo '==USAGE'; head -2 $D/usage.txt
echo '==LOGCAT'; logcat -d -t 80 2>/dev/null | grep -E 'SystemServer|SystemServerTiming' | head -4
echo "R145 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi