#!/system/bin/sh
# m4_demo.sh —— M4 一条命令演示 + 回归组
# 用法：sh m4_demo.sh [fork 次数]
# 断言：
#   1) 必须是 root
#   2) zygote socket 建立且是 socket 文件
#   3) zygote 进程在跑
#   4) 每次 fork 都返回 pid>0
#   5) 单次 fork 延迟 < 5000ms
#   6) 清理后无残留进程

set -u
DIR=/data/local/tmp/usbinder
NS=${1:-2}
SOCK=/dev/socket/zygote_secondary
PASS=0
FAIL=0

ok()   { echo "OK:   $1"; PASS=$((PASS+1)); }
bad()  { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

cleanup() {
  pkill -9 -x miniinit 2>/dev/null
  pkill -9 -x broker 2>/dev/null
  rm -f /dev/socket/zygote_secondary /dev/socket/usap_pool_secondary
}

echo "== 预检"
if [ "$(id -u)" = "0" ]; then ok "以 root 运行"; else bad "需要 root（先 adb root）"; exit 1; fi
cd "$DIR" || { bad "找不到 $DIR"; exit 1; }
for f in miniinit zfork zy4.rc; do
  [ -f "$f" ] || { bad "缺文件 $f"; exit 1; }
done
cleanup

echo "== 启动 zygote"
export ANDROID_ROOT=/system ANDROID_DATA=/data UB_SVC_LOG=null
nohup ./miniinit zy4.rc --sockdir /dev/socket --run-seconds 90 >m4demo.out 2>&1 </dev/null &
sleep 8

[ -S "$SOCK" ] && ok "socket $SOCK 就绪" || { bad "socket 未创建"; cleanup; exit 1; }
if ps -A -o NAME 2>/dev/null | grep -qE '^(app_process64|zygote64)$'; then
  ok "zygote 进程在跑"
else
  bad "没看到 zygote 进程"
fi

i=1
while [ $i -le $NS ]; do
  S=$(date +%s%N)
  OUT=$(timeout 15 ./zfork -p "$SOCK" --runtime-args --setuid=1000 --setgid=1000 --seinfo=platform --target-sdk-version=34 2>&1 | tail -1)
  E=$(date +%s%N)
  MS=$(( (E - S) / 1000000 ))
  echo "fork #$i: $OUT (${MS}ms)"
  case "$OUT" in
    "REPLY pid="*) ok "fork #$i 返回 pid" ;;
    *) bad "fork #$i 未返回 pid" ;;
  esac
  if [ "$MS" -lt 5000 ]; then ok "fork #$i 延迟 ${MS}ms < 5000ms"; else bad "fork #$i 延迟 ${MS}ms 过长"; fi
  i=$((i + 1))
done

cleanup
sleep 1
LEFT=$(ps -A -o NAME 2>/dev/null | grep -cE '^(miniinit|broker)$')
if [ "$LEFT" -eq 0 ]; then ok "清理后无残留进程"; else bad "残留进程 $LEFT 个"; fi

echo "M4_DEMO PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi
