#!/system/bin/sh
# M2 演示 + 门禁：一条命令展示 guest 里的 /proc 与 /system 视图。
#
# 用法（设备上）：
#   LOADER=/data/local/tmp/libdsh_alpine.so ROOTFS=/data/local/tmp/rootfs-x86 \
#     sh /data/local/tmp/m2_demo.sh
#
# 判据：
#   1. /proc/version 可读且是 Linux 版本串（透传宿主内核）
#   2. 写 /system 返回 EROFS（/system 由 -m 显式挂宿主视图）
#   3. /dev/zero 读到全零
#   4. /dev/socket 非空
#   5. bionic 二进制可在容器内执行（/system/bin/toybox）
LOADER=${LOADER:-/data/local/tmp/libdsh_alpine.so}
ROOTFS=${ROOTFS:-/data/local/tmp/rootfs-x86}
INTERP=${INTERP:-/lib/ld-musl-x86_64.so.1}

out=$("$LOADER" -m /system:/system "$ROOTFS" "$INTERP" /bin/sh -c '
bb=/bin/busybox
echo "PROC_VERSION:"; $bb cat /proc/version
echo "SYSTEM_WRITE:"; $bb touch /system/zzz 2>&1
echo "DEV_ZERO:"; $bb dd if=/dev/zero bs=4 count=1 2>/dev/null | $bb od -An -tx1
echo "DEVSOCKET:"; $bb ls /dev/socket | $bb wc -l
echo "BIONIC:"; /system/bin/toybox echo BIONIC_OK 2>&1
' 2>&1)

pass=0; fail=0
check() {
    if echo "$out" | grep -q "$2"; then
        echo "PASS $1"; pass=$((pass+1))
    else
        echo "FAIL $1"; fail=$((fail+1))
    fi
}
check "proc_version" "Linux version"
check "system_erofs"  "Read-only file system"
check "dev_zero"      "00 00 00 00"
check "devsocket"     "[1-9]"
check "bionic_exec"   "BIONIC_OK"
echo "M2_DEMO PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
