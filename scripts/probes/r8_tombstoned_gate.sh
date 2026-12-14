#!/system/bin/sh
# r8_tombstoned_gate.sh —— R8 端到端门禁：tombstoned 真的起来（12 项）
#
# 为什么需要这一层：前几轮验证的是「fd 能穿过 cleaner 边界」，
# 那是协议层。端到端还差最后一步 —— 服务内部对 socket 路径的校验。
# 这个门禁覆盖「桩建 socket → loader 传 fd → cleaner 落位 → tombstoned 起来」全链。
#
# ★必须在 root 域跑（要写 /dev/socket，且 /system/bin/tombstoned 非 root 域不可读）
#   adb shell 'su 0 sh /data/local/tmp/r8_tombstoned_gate.sh'

PKG=${PKG:-app.dsh.runtime}
R=/data/user/0/$PKG/files
G=$R/rootfs/alpine
L=$R/libld5.so
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

# 前置自检：缺件直接报错
MISS=0
for f in "$L" "$G/tmp/is8"; do
  [ -e "$f" ] || { echo "PRECHECK_MISSING $f"; MISS=1; }
done
[ "$(id -u)" = "0" ] || { echo "PRECHECK_NEED_ROOT"; MISS=1; }
if [ "$MISS" = "1" ]; then echo "DELIVERABLE_TOMBSTONED=PRECHECK_FAIL"; exit 2; fi

for i in 1 2 3; do
  echo "--- run $i ---"
  logcat -c 2>/dev/null
  timeout 12 "$L" -m /system:/system -m /dev/socket:/dev/socket "$G" /lib/ld-musl-x86_64.so.1 /tmp/is8 /system/bin/tombstoned > "$G/tmp/r$i.out" 2>&1 &
  LP=$!
  sleep 5
  # 1) tombstoned 自己报初始化成功
  if logcat -d 2>/dev/null | grep -q "tombstoned successfully initialized"; then ok 1 "run$i initialized"; else ok 0 "run$i initialized"; fi
  # 2) 四个 socket 都建出来了
  N=$(ls /dev/socket 2>/dev/null | grep -c tombstoned)
  if [ "$N" -ge 4 ]; then ok 1 "run$i sockets=$N"; else ok 0 "run$i sockets=$N"; fi
  # 3) 进程存活且阻塞在 poll（不是初始化完就退出）
  ALIVE=0
  for p in /proc/[0-9]*; do
    C=$(cat $p/cmdline 2>/dev/null | tr "\0" " ")
    case "$C" in *rootfs/alpine*/system/bin/tombstoned*)
      W=$(cat $p/wchan 2>/dev/null)
      [ -n "$W" ] && ALIVE=1
    ;; esac
  done
  ok "$ALIVE" "run$i alive-with-wchan"
  # 4) 没有 fatal signal（负对照：不能只看 initialized 就算成功）
  if logcat -d 2>/dev/null | grep -q "received fatal signal"; then ok 0 "run$i no fatal"; else ok 1 "run$i no fatal"; fi
  kill $LP 2>/dev/null
  rm -f /dev/socket/tombstoned /dev/socket/tombstoned_crash /dev/socket/tombstoned_intercept /dev/socket/tombstoned_java_trace
  sleep 1
done

echo '===== SUMMARY ====='
T=$((PASS+FAIL))
echo "TB_GATE PASS=$PASS FAIL=$FAIL TOTAL=$T"
if [ "$FAIL" = "0" ] && [ "$T" -ge 12 ]; then echo "DELIVERABLE_TOMBSTONED=PASS"; exit 0; fi
echo "DELIVERABLE_TOMBSTONED=FAIL"; exit 1