#!/system/bin/sh
# R14：真机 arm64 回归（Android 16 / SDK 36 / PLZ110）
D=/data/local/tmp/r14
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D
mkdir -p $D
L=/data/local/tmp/libdsh_alpine.so
R=/data/local/tmp/rootfs-arm64
I=/lib/ld-musl-aarch64.so.1
G() { timeout 10 $L -m /system:/system $R $I /bin/sh -c "$1"; }

echo '==0 artifacts'
[ -x $L ] && [ -d $R ] && [ -x $R$I ] && ok 1 'artifacts present' || ok 0 'artifacts present'

echo '==1 basic exec'
G '/bin/busybox echo HELLO_ARM64' > $D/a.txt 2>&1
grep -q HELLO_ARM64 $D/a.txt && ok 1 'basic exec' || ok 0 'basic exec'

echo '==2 uname'
G '/bin/busybox uname -m' > $D/b.txt 2>&1
grep -q 'aarch64' $D/b.txt && ok 1 'uname aarch64' || ok 0 'uname aarch64'

echo '==3 /proc/version'
G '/bin/busybox cat /proc/version' > $D/c.txt 2>&1
grep -q 'Linux version' $D/c.txt && ok 1 '/proc/version' || ok 0 '/proc/version'

echo '==4 rootfs view'
G '/bin/busybox ls /etc/alpine-release' > $D/d.txt 2>&1
grep -q 'alpine-release' $D/d.txt && ok 1 'rootfs view' || ok 0 'rootfs view'

echo '==5 symlink readlink'
G '/bin/busybox readlink /bin/sh' > $D/e.txt 2>&1
grep -q '^/bin/busybox$' $D/e.txt && ok 1 'readlink' || ok 0 'readlink'

echo '==6 stat follow'
G '/bin/busybox stat -c %s /system/bin/toybox' > $D/f.txt 2>&1
V=$(tr -d ' \n' < $D/f.txt)
case "$V" in ''|*[!0-9]*) ok 0 "stat follow ($V)" ;; *) ok 1 "stat follow size=$V" ;; esac

echo '==7 ENOENT'
G '/bin/busybox cat /nonexistent_file_xyz' > $D/g.txt 2>&1
grep -qi 'No such file' $D/g.txt && ok 1 'ENOENT' || ok 0 'ENOENT'

echo '==8 /dev nodes'
G '/bin/busybox head -c 4 /dev/zero | /bin/busybox od -An -tx1' > $D/h.txt 2>&1
grep -q '00 00 00 00' $D/h.txt && ok 1 '/dev/zero' || ok 0 '/dev/zero'

echo '==9 concurrency'
G 'for i in 1 2 3 4; do (/bin/busybox echo w$i > /tmp/c$i &) ; done; /bin/busybox sleep 1; /bin/busybox ls /tmp | /bin/busybox grep -c c' > $D/i.txt 2>&1
N=$(tr -d ' \n' < $D/i.txt)
case "$N" in ''|*[!0-9]*) ok 0 "concurrency ($N)" ;; *) [ "$N" -ge 4 ] && ok 1 "concurrency ($N files)" || ok 0 "concurrency ($N)" ;; esac

echo '==10 mount /apex'
( timeout 10 $L -m /system:/system -m /apex:/apex $R $I /bin/sh -c '/bin/busybox ls /apex | /bin/busybox wc -l' ) > $D/j.txt 2>&1
N2=$(tr -d ' \n' < $D/j.txt)
case "$N2" in ''|*[!0-9]*) ok 0 "apex ($N2)" ;; *) [ "$N2" -ge 10 ] && ok 1 "apex ($N2 entries)" || ok 0 "apex ($N2)" ;; esac

echo '==11 no-mount control (/apex: 默认不可见)'
# ★/system 默认是**宿主透传**（R38 记录过：touch 返回 EROFS），不挂载也能读，
#   所以拿它当对照是错的（本轮实测 rc=0、436 行）。/apex 才是真正依赖挂载的路径。
( timeout 10 $L $R $I /bin/sh -c '/bin/busybox ls /apex' ) > $D/k.txt 2>&1
if grep -qiE 'No such file|not found' $D/k.txt; then
  ok 1 'no-mount: /apex ENOENT'
else
  ok 0 "no-mount: /apex unexpectedly visible ($(wc -l < $D/k.txt) lines)"
fi

echo '==12 write /tmp'
G '/bin/busybox echo w > /tmp/wtest && /bin/busybox cat /tmp/wtest' > $D/l.txt 2>&1
grep -q '^w$' $D/l.txt && ok 1 'write /tmp' || ok 0 'write /tmp'

echo '==13 /dev/null'
G 'echo x > /dev/null; echo RC_OK' > $D/m.txt 2>&1
grep -q 'RC_OK' $D/m.txt && ok 1 '/dev/null' || ok 0 '/dev/null'

echo '==14 uid'
G '/bin/busybox id -u' > $D/n2.txt 2>&1
N3=$(tr -d ' \n' < $D/n2.txt)
[ "$N3" = '0' ] && ok 1 'uid 0' || ok 0 "uid $N3"

echo '==15 SHELL'
G '/bin/busybox echo $SHELL' > $D/o.txt 2>&1
[ -s $D/o.txt ] && ok 1 'env SHELL readable' || ok 0 'env SHELL'

echo '==16 alpine release'
G '/bin/busybox cat /etc/alpine-release' > $D/p.txt 2>&1
V4=$(tr -d ' \n' < $D/p.txt)
case "$V4" in 3.*) ok 1 "alpine $V4" ;; *) ok 0 "alpine '$V4'" ;; esac

echo '==17 dev socket'
G '/bin/busybox ls /dev/socket | /bin/busybox wc -l' > $D/q.txt 2>&1
N5=$(tr -d ' \n' < $D/q.txt)
case "$N5" in ''|*[!0-9]*) ok 0 "dev/socket ($N5)" ;; *) [ "$N5" -ge 1 ] && ok 1 "dev/socket ($N5)" || ok 0 "dev/socket ($N5)" ;; esac

echo '==18 cleanup'
rm -rf $D
[ ! -d $D ] && ok 1 'cleanup' || ok 0 'cleanup'

echo "R14 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL ABI=$(getprop ro.product.cpu.abi) SDK=$(getprop ro.build.version.sdk)"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi