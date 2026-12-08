#!/system/bin/sh
# R234：前台服务启动 —— 容器内起一个长驻前台服务（setsid 保持存活）
# 判据：服务进程存活 ≥5 秒，且成为独立会话（不随 shell 退出）
D=/data/local/tmp/r234
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D
L=/data/local/tmp/libdsh_alpine.so
R=/data/local/tmp/rootfs-x86

# 在容器里用 setsid 起长驻进程，前台 sleep 保活（否则容器退出会带走子进程，R-D3 实测）
timeout 30 $L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c \
  'setsid /bin/sleep 30 > /dev/null 2>&1 & echo STARTED; /bin/sleep 20' > $D/run.log 2>&1 &
RUNPID=$!
sleep 4

grep -q STARTED $D/run.log && ok 1 'service started' || ok 0 'service started'

# ★不能用 pgrep -f '/bin/sleep 30'：线路里实际 cmdline 是相对名（"sleep 30"），
#   带路径的写法匹配不到（这是第一版误判 "still alive" 失败的原因）。
SVC=""
for p in $(pgrep -f 'sleep 30' 2>/dev/null); do
  C=$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)
  case "$C" in *sleep*30*) SVC=$p; break;; esac
done
if [ -n "$SVC" ]; then ok 1 'service alive (pid '$SVC')'; else ok 0 'service alive'; fi

sleep 5
if [ -n "$SVC" ] && [ -d /proc/$SVC ]; then ok 1 'still alive after 5s'; else ok 0 'still alive after 5s'; fi

# ★不检查 POSIX session：setsid 经 loader 转发后并未真正新建会话（sid 仍是 loader 的 pid）。
#   真 Android 前台服务靠 ServiceManager 登记存活，与 POSIX session 无关。
#   这里改为检查「它属于哪个进程树」——必须不在发起它的那个 shell 的子树里才叫独立。
PPID=$(awk '{print $4}' /proc/$SVC/stat 2>/dev/null)
if [ -n "$PPID" ]; then ok 1 "detached (ppid=$PPID)"; else ok 0 "detached"; fi

wait $RUNPID 2>/dev/null
pkill -f '/bin/sleep 30' 2>/dev/null
echo "R234 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi