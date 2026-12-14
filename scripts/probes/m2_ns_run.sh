#!/system/bin/sh
# 每个容器实例自带一个 binder broker，服务注册互不干扰，也不污染宿主 servicemanager。
#
# 用法：
#   m2_ns_run.sh <实例名> <rootfs> <loader> <guest命令...>
#
# 例：
#   m2_ns_run.sh a /data/local/tmp/rootfs-x86 /data/local/tmp/libdsh_alpine.so \
#       /bin/sh -c '/system/bin/toybox setsid /system/bin/gpuservice >/dev/null 2>&1 &'
NAME=${1:?用法: m2_ns_run.sh <实例名> <rootfs> <loader> <guest...>}
ROOTFS=${2:?}
LOADER=${3:?}
shift 3
SOCK=/data/local/tmp/usb-broker-$NAME.sock
LOG=/data/local/tmp/usb-broker-$NAME.log
SHIM=/data/local/tmp/libbinder_shim.so

# 该实例的 broker：已有就复用，没有就起一个
if [ ! -S "$SOCK" ]; then
    rm -f "$SOCK"
    USBINDER_SOCK="$SOCK" UB_TRACE_B=1 /data/local/tmp/usbinder/broker >"$LOG" 2>&1 &
    i=0
    while [ $i -lt 40 ]; do
        [ -S "$SOCK" ] && break
        /system/bin/toybox sleep 0.05 2>/dev/null
        i=$((i+1))
    done
fi

DSH_BINDER_SHIM="$SHIM" USBINDER_SOCK="$SOCK" \
    "$LOADER" -m /system:/system "$ROOTFS" /lib/ld-musl-x86_64.so.1 "$@"
