#!/system/bin/sh
# R37：/dev/socket 目录合成 —— 服务能用 init 建的 socket（本轮用 R236/R87 的成果收口）
# 判据：init 在 /dev/socket 下建出 socket 文件，服务能拿到 fd 并真的 bind/listen 完成握手
D=/data/local/tmp/r37
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D/log
cat > $D/t.rc <<'EOF'
service socktest /data/local/tmp/socktest
    class main
    oneshot
    socket dsh_probe seqpacket 0660 root system
EOF
export UB_STATE_FILE=$D/init.state UB_LOG_FILE=$D/init.log UB_STATS_FILE=$D/init.stats UB_PROP_FILE=$D/props.txt UB_SVC_LOGDIR=$D/log
UB_SVC_LOG=x /data/local/tmp/miniinit $D/t.rc --sockdir /dev/socket --run-seconds 12 > $D/run.log 2>&1 &
MPID=$!
sleep 3

# 1) socket 文件真的建在 /dev/socket
[ -S /dev/socket/dsh_probe ] && ok 1 'socket file created' || ok 0 'socket file created'

# 2) 权限与属组正确（0660 root:system）
PERM=$(ls -l /dev/socket/dsh_probe 2>/dev/null | cut -c1-10)
case "$PERM" in srw-rw----) ok 1 "socket perms $PERM";; *) ok 0 "socket perms $PERM";; esac

# 3) 环境变量传到了服务（ANDROID_SOCKET_<name>=<fd>）
wait $MPID 2>/dev/null
grep -q 'SOCKTEST_ENV_OK' $D/log/socktest.log 2>/dev/null && ok 1 'service saw ANDROID_SOCKET' || ok 0 'service saw ANDROID_SOCKET'

# 4) 服务能在该 socket 上 listen（socktest 自己会 echo）
grep -q 'SOCKTEST_LISTEN_OK' $D/log/socktest.log 2>/dev/null && ok 1 'service can listen' || ok 0 'service can listen'

# 5) 并发 bind 到同名路径会被拒（证明是真实 socket 不是普通文件）
grep -q 'SOCKTEST_ALREADY_BOUND' $D/log/socktest.log 2>/dev/null && ok 1 'second bind rejected' || ok 0 'second bind rejected'

echo "R37 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
rm -f /dev/socket/dsh_probe
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi