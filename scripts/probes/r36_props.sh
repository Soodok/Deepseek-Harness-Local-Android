#!/system/bin/sh
# R36 门禁：属性服务用户态化 —— prop_shim 接管 setprop/getprop，宿主属性零污染
# 关键：必须用 DSH_BINDER_SHIM 触发 loader 的 LD_PRELOAD 注入；直接设 LD_PRELOAD 无效
L=/data/local/tmp/libdsh_alpine.so
R=/data/local/tmp/rootfs-x86
SHIM=/data/local/tmp/libprop_shim.so
D=/data/local/tmp/r36run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

rm -rf $D; mkdir -p $D
setprop dsh.r36probe '' 2>/dev/null

RUN() { UB_PROP_FILE=$D/props.txt DSH_BINDER_SHIM=$SHIM $L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /bin/sh -c "$1" 2>&1; }

OUT=$(RUN '/system/bin/setprop dsh.k1 v1; echo RC=$?')
echo "$OUT" | grep -q 'RC=0' && ok 1 'setprop rc=0' || ok 0 'setprop rc=0'

V=$(RUN '/system/bin/getprop dsh.k1')
[ "$V" = "v1" ] && ok 1 'getprop returns v1' || ok 0 'getprop returns v1'

grep -q '^dsh.k1=v1$' $D/props.txt 2>/dev/null && ok 1 'prop file written' || ok 0 'prop file written'

H=$(getprop dsh.k1)
[ -z "$H" ] && ok 1 'host prop untouched' || ok 0 'host prop untouched'

V2=$(RUN '/system/bin/getprop dsh.notset')
[ -z "$V2" ] && ok 1 'unset prop empty' || ok 0 'unset prop empty'

# 同名属性覆盖
RUN '/system/bin/setprop dsh.k1 v2' >/dev/null
V3=$(RUN '/system/bin/getprop dsh.k1')
[ "$V3" = "v2" ] && ok 1 'overwrite works' || ok 0 'overwrite works'

# ro.* 只读保护
OUTC=$(RUN '/system/bin/setprop ro.dsh 1; echo RC=$?' 2>&1)
echo "$OUTC" | grep -q 'RC=0' && ok 0 'ro.* rejected' || ok 1 'ro.* rejected'

cat $D/props.txt 2>/dev/null | grep -q '^ro.dsh=' && ok 0 'ro.* not in file' || ok 1 'ro.* not in file'

echo "R36 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ] && [ "$TOTAL" -ge 8 ]; then exit 0; else exit 1; fi