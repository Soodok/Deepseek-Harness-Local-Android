#!/system/bin/sh
# R48 门禁：驱动类文件缺失的处理 —— /dev/dri 不存在时不崩溃，且报错可预期
D=/data/local/tmp/r48run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D; mkdir -p $D
L=${L:-/data/local/tmp/libdsh_alpine.so}
R=${R:-/data/local/tmp/rootfs-x86}

# 1) /dev/dri 不存在（事实确认，不是缺陷）
$L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'ls /dev/dri' > $D/a.txt 2>&1
case "$(cat $D/a.txt)" in *'No such file'*) ok 1 'dev/dri missing (expected)';; *) ok 0 'dev/dri missing (expected)';; esac

# 2) 打开缺失的设备返回错误码，不崩
$L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'cat /dev/dri/card0 > /dev/null; echo RC=$?' > $D/b.txt 2>&1
grep -q 'RC=1' $D/b.txt && ok 1 'open missing dev returns 1' || ok 0 'open missing dev returns 1'

# 3) shell 继续存活（没被信号杀掉）
grep -q 'RC=1' $D/b.txt && ok 1 'shell survived' || ok 0 'shell survived'

# 4) 报错文案是 ENOENT 而不是段错误
case "$(cat $D/b.txt)" in *'No such file'*) ok 1 'ENOENT text';; *Segmentation*) ok 0 'got segfault, not ENOENT';; *) ok 0 'unexpected error text';; esac

# 5) 对照：容器内可用的设备节点仍正常（/dev/null 写读）
$L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'echo hi > /dev/null; echo RC=$?' > $D/c.txt 2>&1
grep -q 'RC=0' $D/c.txt && ok 1 'dev/null still works' || ok 0 'dev/null still works'

echo '==A'; cat $D/a.txt | head -2
echo '==B'; cat $D/b.txt | head -2
echo "R48 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi