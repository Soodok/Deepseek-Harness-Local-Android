#!/system/bin/sh
# R230 复核：符号链接跟随 stat（此前标 done 但状态字段写法异常，重新验证）
D=/data/local/tmp/r230s
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D
mkdir -p $D
L=/data/local/tmp/libdsh_alpine.so
R=/data/local/tmp/rootfs-x86
I=/lib/ld-musl-x86_64.so.1
G="$L -m /system:/system $R $I /bin/sh -c"

# 1) readlink 能读出目标
( timeout 8 $G 'readlink /bin/cat' ) > $D/a.txt 2>&1
grep -q '^/bin/busybox$' $D/a.txt && ok 1 'readlink resolves' || ok 0 'readlink resolves'

# 2) 跟随 stat 成功（stat 会解析链接链）
( timeout 8 $G 'stat -c %s /system/bin/toybox' ) > $D/b.txt 2>&1
V=$(cat $D/b.txt | tr -d ' \n')
case "$V" in ''|*[!0-9]*) ok 0 "stat follow ($V)" ;; *) [ "$V" -gt 0 ] && ok 1 "stat follow size=$V" || ok 0 "stat follow size=0" ;; esac

# 3) lstat 不跟随（返回链接自身）
( timeout 8 $G 'ls -l /system/bin/toybox | cut -c1-10' ) > $D/c.txt 2>&1
head -1 $D/c.txt

# 4) /bin/cat 经翻译后可执行（PATH 查找恢复）
( timeout 8 $G 'cat /proc/version' ) > $D/d.txt 2>&1
grep -q 'Linux version' $D/d.txt && ok 1 'cat via PATH works' || ok 0 'cat via PATH works'

# 5) 对照：**只有 /proc 是透传的**，所以不挂 /system 时 cat /proc/version 仍成功；
#    真正需要 /system 的是 ls /system/bin —— 用它做对照才具判别力。
#    （第一版拿 cat /proc/version 当对照，是假绿：透传路径本来就不依赖挂载。）
( timeout 8 $L $R $I /bin/sh -c 'ls /system/bin' ) > $D/e.txt 2>&1
RC5=$?
if [ "$RC5" -ne 0 ] && grep -qiE 'No such file|not found|ENOENT' $D/e.txt; then
  ok 1 "no-mount: /system/bin ENOENT (rc=$RC5)"
else
  ok 0 "no-mount control not discriminating (rc=$RC5)"
fi
# 6) 对照另一半：同样不挂载，/proc/version 仍可读（证明透传路径与挂载无关）
( timeout 8 $L $R $I /bin/sh -c 'cat /proc/version' ) > $D/f.txt 2>&1
grep -q 'Linux version' $D/f.txt && ok 1 'no-mount: /proc still readable' || ok 0 'no-mount: /proc readable'

echo '==A'; head -1 $D/a.txt
echo '==B'; head -1 $D/b.txt
echo '==C'; head -1 $D/c.txt
echo "R230 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi