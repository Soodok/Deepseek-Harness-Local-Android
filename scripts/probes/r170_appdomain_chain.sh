#!/system/bin/sh
# R170b：真机非 root / App 域 —— client 侧 getService + transact 完整调用链
# 补齐 R184 交接文档列的「未做项」
PKG=app.dsh.lab.usbinder
DD=/data/user/0/$PKG/files
S=$DD/c.sock
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

run-as $PKG rm -f files/c.sock files/c.log files/s.log 2>/dev/null
run-as $PKG sh -c "USBINDER_SOCK=$S ./files/br > files/c.log 2>&1 &" 2>/dev/null
sleep 2
L=$(run-as $PKG cat files/c.log 2>/dev/null | head -1)
case "$L" in *'broker ready'*) ok 1 'broker ready';; *) ok 0 "broker ready ($L)";; esac

# 起一个 echo 服务
run-as $PKG sh -c "LD_PRELOAD=$DD/shim.so USBINDER_SOCK=$S ./files/srv demo.echo > files/s.log 2>&1 &" 2>/dev/null
sleep 3
REG=$(run-as $PKG cat files/s.log 2>/dev/null | head -1)
case "$REG" in *'registered'*) ok 1 "server registered ($REG)";; *) ok 0 "server registered ($REG)";; esac

# client：getService + transact
OUT=$(run-as $PKG sh -c "LD_PRELOAD=$DD/shim.so USBINDER_SOCK=$S ./files/cli demo.echo hello-app-domain" 2>&1)
echo "client_out=$OUT"
case "$OUT" in *'status=0'*) ok 1 'getService ok (status=0)';; *) ok 0 'getService ok';; esac
case "$OUT" in *'hello-app-domain'*) ok 1 'payload round-trip';; *) ok 0 'payload round-trip';; esac
case "$OUT" in *'reply='*) ok 1 'reply present';; *) ok 0 'reply present';; esac

echo '==BROKER_LOG'
run-as $PKG cat files/c.log 2>/dev/null | head -8
echo "R170b PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi