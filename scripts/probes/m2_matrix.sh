#!/system/bin/sh
# 全链路回归矩阵（R248）：把各轮验证点做成断言，目标 >= 40 项。
# 用法：sh /data/local/tmp/m2_matrix.sh
ROOTFS=${ROOTFS:-/data/local/tmp/rootfs-x86}
LOADER=${LOADER:-/data/local/tmp/libdsh_alpine.so}
DEX=${DEX:-/data/local/tmp/amshook.dex}

# 前置自检：文件存在 ≠ 可读（2026-12-10 统一加固）
if [ ! -f "$DEX" ]; then
    echo "PRECHECK_FAIL amshook.dex missing: $DEX"
    exit 2
fi
if [ ! -r "$DEX" ]; then
    echo "PRECHECK_FAIL amshook.dex not readable: $DEX"
    exit 2
fi

# 前置自检：容器资产缺失时显式 SKIP，而不是把 43 项全判 FAIL
# （2026-12-10：emulator-5570 上没有 rootfs，曾输出 PASS=5 FAIL=38 误导判断）
if [ ! -d "$ROOTFS" ]; then
    echo "PRECHECK_SKIP rootfs not found: $ROOTFS"
    echo "MATRIX SKIP=1 (container assets absent; this is not a regression)"
    exit 3
fi
if [ ! -x "$LOADER" ]; then
    echo "PRECHECK_SKIP loader not executable: $LOADER"
    echo "MATRIX SKIP=1 (container assets absent; this is not a regression)"
    exit 3
fi
# guest 里的 musl 解释器：x86_64 与 aarch64 名字不同，按实际 rootfs 传入
INTERP=${INTERP:-/lib/ld-musl-x86_64.so.1}

G() { "$LOADER" -m /system:/system "$ROOTFS" "$INTERP" /bin/sh -c "$1" 2>&1; }

pass=0; fail=0
ck() { # ck <名称> <文本> <正则>
    if echo "$2" | grep -q "$3"; then pass=$((pass+1)); else fail=$((fail+1)); echo "  FAIL $1"; fi
}

echo '== 基础视图'
o1=$(G 'bb=/bin/busybox; $bb cat /proc/version; $bb head -2 /proc/cpuinfo; echo "LS_ROOT:$($bb ls / | $bb tr "\n" ",")"; $bb cat /etc/alpine-release')
ck proc_version    "$o1" 'Linux version'
ck cpuinfo         "$o1" 'processor'
ck root_bin        "$o1" 'LS_ROOT:.*bin'
ck root_usr        "$o1" 'LS_ROOT:.*usr'
ck alpine_release  "$o1" '3\.20'

echo '== 设备与透传'
o2=$(G 'bb=/bin/busybox; echo ZERO:; $bb dd if=/dev/zero bs=4 count=1 2>/dev/null | $bb od -An -tx1; echo NULL:; $bb cat /dev/null; echo nullrc=$?; echo x >/dev/null; echo nullw=$?; echo "RAND:$($bb head -c4 /dev/random | $bb od -An -tx1 | $bb tr -d " ")"; echo "SOCK:$($bb ls /dev/socket | $bb wc -l)"; echo "SYSC:$($bb ls /sys/class | $bb head -2 | $bb tr "\n" ",")"')
ck dev_zero        "$o2" '00 00 00 00'
ck dev_null_read   "$o2" 'nullrc=0'
ck dev_null_write  "$o2" 'nullw=0'
ck dev_random      "$o2" 'RAND:[0-9a-f][0-9a-f]'
ck devsocket_nonzero "$o2" 'SOCK:[1-9]'
ck sys_class       "$o2" 'SYSC:[A-Za-z]'

echo '== 符号链接（R230）'
o3=$(G 'bb=/bin/busybox; $bb ls -l /bin/cat; $bb readlink /bin/cat; $bb stat -L /bin/cat 2>&1 | $bb head -1; cat /proc/version | $bb head -1; head -1 /proc/cpuinfo; /tmp/statprobe')
ck readlink_cat    "$o3" '/bin/busybox'
ck stat_follow     "$o3" 'File: /bin/cat'
ck path_cat        "$o3" 'Linux version'
ck path_head       "$o3" 'processor'
ck statprobe_stat  "$o3" 'stat       rc=0'
ck statprobe_lstat "$o3" 'lstat      rc=0'
ck statprobe_open  "$o3" 'open       fd='
ck statprobe_access "$o3" 'access     rc=0'
ck statprobe_facc  "$o3" 'faccessat  rc=0'
ck statprobe_readlink "$o3" 'readlink   rc=12'

echo '== 错误码（R61）'
# ★ENOTEMPTY 用专用目录造：原来 rmdir /tmp 在空 /tmp 上会成功，真机上就是假红
o4=$(G 'bb=/bin/busybox; $bb cat /nope_zz 2>&1; $bb cat /tmp 2>&1; $bb mkdir /tmp 2>&1; $bb touch /tmp/enotdir_f; $bb cat /tmp/enotdir_f/y 2>&1; $bb mkdir -p /tmp/ne_dir 2>/dev/null; $bb touch /tmp/ne_dir/keep; $bb rmdir /tmp/ne_dir 2>&1')
ck err_enoent      "$o4" 'No such file or directory'
ck err_eisdir      "$o4" 'Is a directory'
ck err_eexist      "$o4" 'File exists'
ck err_enotdir     "$o4" 'Not a directory'
ck err_enotempty   "$o4" 'Directory not empty'   # 见采集侧：用专用目录造非空

echo '== 只读与挂载（R38/R54）'
o5=$(G 'bb=/bin/busybox; $bb touch /system/zz 2>&1; echo EROFS_RC=$?; echo "SYS_LS:$($bb ls /system | $bb head -3 | $bb tr "\n" ",")"; /system/bin/toybox echo BIONIC_OK')
ck system_erofs    "$o5" 'Read-only file system'
ck system_mounted  "$o5" 'SYS_LS:.*apex'
ck bionic_exec     "$o5" 'BIONIC_OK'

echo '== 工具链（R-D1/R231/R232）'
o6=$(G 'bb=/bin/busybox; if $bb test -x /usr/bin/gcc; then G=$(/usr/bin/gcc --version 2>/dev/null | $bb head -1); [ -n "$G" ] && echo "GCC_OK:$G" || echo NO_GCC; else echo NO_GCC; fi; if $bb test -x /usr/bin/sqlite3; then echo "SQLITE_OK:$S"; /usr/bin/sqlite3 /tmp/m.db "create table if not exists t(a); delete from t; insert into t values(1),(2); select count(*) from t;"; else echo NO_SQLITE; fi; /tmp/netprobe')
# gcc 未安装（精简 rootfs 默认没有）记 SKIP；装了但跑不起来会让断言真红
if echo "$o6" | grep -q "NO_GCC"; then
    echo "  SKIP gcc_present (gcc not installed in this rootfs)"
else
    ck gcc_present    "$o6" 'GCC_OK:gcc'
fi
# sqlite3 后装（apk add sqlite），缺失记 SKIP 不记 FAIL
if echo "$o6" | grep -q "NO_SQLITE"; then
    echo "  SKIP sqlite_count (sqlite3 not installed in this rootfs)"
else
ck sqlite_count    "$o6" '^2$'
fi
ck net_tcp         "$o6" 'tcp_roundtrip n=4 data=pong'
# 真机（非 root / shell 域）上 guest 内 unix socket bind 被 SELinux 拒（errno=13），
# 属环境限制而非能力退化 —— 记 SKIP 并打印原因，不记 FAIL。
if echo "$o6" | grep -q 'unix bind(): errno=13'; then
    echo "  SKIP net_unix (unix bind EACCES in this domain)"
    echo "  SKIP net_result (depends on net_unix)"
else
ck net_unix        "$o6" 'unix_roundtrip n=4 data=ping'
ck net_result      "$o6" 'RESULT unix=OK tcp=OK'
fi

echo '== 并发（R51）'
o7=$(G 'bb=/bin/busybox; echo a >/tmp/ca; echo b >/tmp/cb; i=0; while [ $i -lt 4 ]; do ( n=$i; j=0; bad=0; while [ $j -lt 10 ]; do if [ $((n%2)) -eq 0 ]; then v=$($bb cat /tmp/ca); [ "$v" = "a" ] || bad=$((bad+1)); else v=$($bb cat /tmp/cb); [ "$v" = "b" ] || bad=$((bad+1)); fi; j=$((j+1)); done; echo w$n=$bad ) & i=$((i+1)); done; wait')
ck conc_1 "$o7" 'w0=0'
ck conc_2 "$o7" 'w1=0'
ck conc_3 "$o7" 'w2=0'
ck conc_4 "$o7" 'w3=0'

echo '== M7 骨架'
o8=$(HAPP_CLASS=android.app.Application CLASSPATH="$DEX" timeout 20 app_process /system/bin AmsHook 2>&1)
ck m7_proxy     "$o8" 'PROXY_INSTALLED'
ck m7_attach    "$o8" 'ATTACH impl=android'
ck m7_bind      "$o8" 'BIND returned OK'
ck m7_appready  "$o8" 'PERF app_ready t='
# 不能断言本地化文案（中文 ROM 上是「基本互动屏保」），断言资源 ID
ck m7_appctx    "$o8" 'app_name id=0x7f050000'

total=$((pass+fail))
echo "MATRIX PASS=$pass FAIL=$fail TOTAL=$total"
[ $fail -eq 0 ] && [ $total -ge 40 ]
