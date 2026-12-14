#!/system/bin/sh
# R61 门禁：错误码语义对齐（含 EACCES）
# 做法：在 rootfs 里造一个 0600 root-only 文件，用 root / 2000 两种身份分别试读写，
#       宿主侧与容器侧各跑一次，比对结果与文案。
L=${L:-/data/local/tmp/libdsh_alpine.so}
R=${R:-/data/local/tmp/rootfs-x86}
D=/data/local/tmp/r61run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D
mkdir -p $R/r61secret
echo secret > $R/r61secret/f.txt
chown 0:0 $R/r61secret/f.txt $R/r61secret 2>/dev/null
chmod 700 $R/r61secret
chmod 600 $R/r61secret/f.txt

# 1) root 能读（宿主）
H=$(cat $R/r61secret/f.txt 2>&1)
[ "$H" = "secret" ] && ok 1 'host root can read' || ok 0 'host root can read'

# 2) 2000 不能读（宿主）→ EACCES
H2=$(su 2000 cat $R/r61secret/f.txt 2>&1)
case "$H2" in *'Permission denied'*) ok 1 'host 2000 gets Permission denied';; *) ok 0 'host 2000 gets Permission denied';; esac

# 3) root 能读（容器内）
G=$($L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'cat /r61secret/f.txt' 2>&1)
[ "$G" = "secret" ] && ok 1 'guest root can read' || ok 0 'guest root can read'

# 4) 2000 不能读（容器内）→ EACCES
G2=$(su 2000 $L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'cat /r61secret/f.txt' 2>&1)
case "$G2" in *'Permission denied'*) ok 1 'guest 2000 gets Permission denied';; *) ok 0 'guest 2000 gets Permission denied';; esac

# 5) 两侧文案都含 Permission denied（EACCES 语义一致）
case "$H2" in *'Permission denied'*) case "$G2" in *'Permission denied'*) ok 1 'both sides say Permission denied';; *) ok 0 'both sides';; esac;; *) ok 0 'both sides';; esac

# 6) ENOENT 对照
# ★必须用 root：0700 目录下 2000 用户连搜目录都不行，内核先返 EACCES 才轮到 ENOENT
#   （POSIX 正确语义，第一版用 su 2000 测 ENOENT 是判据写错）
E1=$(cat $R/r61secret/nope.txt 2>&1)
case "$E1" in *'No such file'*) ok 1 'host ENOENT text';; *) ok 0 'host ENOENT text';; esac
E2=$($L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'cat /r61secret/nope.txt' 2>&1)
case "$E2" in *'No such file'*) ok 1 'guest ENOENT text';; *) ok 0 'guest ENOENT text';; esac

# 7) EISDIR（对目录做 cat）
D1=$(cat $R/r61secret 2>&1)
case "$D1" in *'Is a directory'*) ok 1 'EISDIR text (host)';; *) ok 0 'EISDIR text (host)';; esac
D2=$($L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'cat /r61secret' 2>&1)
case "$D2" in *'Is a directory'*) ok 1 'EISDIR text (guest)';; *) ok 0 'EISDIR text (guest)';; esac

rm -rf $R/r61secret
echo "R61 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi