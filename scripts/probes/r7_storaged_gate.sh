#!/system/bin/sh
# r7_storaged_gate.sh —— R7/R85 的新判据：用「隔离视角 + 进程级证据」判定
#
# 为什么重写：原判据 `service check storaged → found` 恒为真（宿主本身就有 storaged），
# 零区分度。改成断言「我们容器里那个 storaged 进程真的起来了并且在干 binder」。
#
# ★root 域（读 /system/bin/storaged 需要 root，R85 已证）
R=/data/user/0/app.dsh.runtime/files
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

# 前置自检
MISS=0
[ -e "$R/libld5.so" ] || { echo "PRECHECK_MISSING $R/libld5.so"; MISS=1; }
[ -e "$R/rootfs/alpine/tmp/es" ] || { echo "PRECHECK_MISSING es stub"; MISS=1; }
[ -e "/system/bin/storaged" ] || { echo "PRECHECK_MISSING /system/bin/storaged"; MISS=1; }
[ "$(id -u)" = "0" ] || { echo "PRECHECK_NEED_ROOT"; MISS=1; }
if [ "$MISS" = "1" ]; then echo "DELIVERABLE_STORAGED=PRECHECK_FAIL"; exit 2; fi

HOST_PID=$(ps -A 2>/dev/null | grep -w storaged | awk '{print $2}' | head -1)
echo "HOST_PID=$HOST_PID （宿主自己的，不动它）"
# 清掉历次实验的残留（保留宿主那个）
for p in $(ps -A 2>/dev/null | grep -w storaged | awk '{print $2}'); do
  [ "$p" = "$HOST_PID" ] && continue
  kill -9 "$p" 2>/dev/null
done
sleep 1
logcat -c 2>/dev/null
timeout 12 "$R/libld5.so" -m /system:/system "$R/rootfs/alpine" /lib/ld-musl-x86_64.so.1 /tmp/es /system/bin/storaged > "$R/rootfs/alpine/tmp/sg.out" 2>&1 &
LP=$!
sleep 5
OURS=$(ps -A 2>/dev/null | grep -w storaged | awk '{print $2}' | grep -v "$HOST_PID" | head -1)
echo "OURS=$OURS"

# 1) 我们的进程起来了
if [ -n "$OURS" ]; then ok 1 "ours_alive pid=$OURS"; else ok 0 "ours_alive"; fi
# 2) 它自己报 Start
if logcat -d 2>/dev/null | grep -q "I storaged: storaged: Start"; then ok 1 "storaged_start_log"; else ok 0 "storaged_start_log"; fi
# 3) ★它在做 binder 事务（wchan 带 binder）—— 比 servicemanager 日志更可靠，
#    因为那条日志只在「重复注册」时出现，首次注册不打印。
W=$(cat /proc/$OURS/wchan 2>/dev/null)
echo "wchan=$W"
case "$W" in *binder*) ok 1 "binder_transaction_active";; *) ok 0 "binder_transaction_active ($W)";; esac
# 4) 多线程（storaged 会起 binder 线程池）
TH=$(cat /proc/$OURS/status 2>/dev/null | grep Threads | awk '{print $2}')
echo "threads=$TH"
if [ -n "$TH" ] && [ "$TH" -ge 2 ]; then ok 1 "multi_threaded threads=$TH"; else ok 0 "multi_threaded threads=$TH"; fi
# 5) 负对照：无 fatal
if logcat -d 2>/dev/null | grep -q "received fatal signal"; then ok 0 "no_fatal"; else ok 1 "no_fatal"; fi

kill $LP 2>/dev/null; kill -9 $OURS 2>/dev/null
echo "===== SUMMARY ====="
T=$((PASS+FAIL))
echo "R7_GATE PASS=$PASS FAIL=$FAIL TOTAL=$T"
[ "$FAIL" = "0" ] && echo "DELIVERABLE_STORAGED=PASS" || echo "DELIVERABLE_STORAGED=FAIL"
exit 0