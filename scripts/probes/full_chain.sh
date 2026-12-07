#!/system/bin/sh
# 全链路一键启动 + 验收（R247，已按路线决策重新定义）
#
# 原计划是「从 0 到 system_server 一条命令」——system_server 需要 root + permissive/sepolicy，
# 与「普通 App 免 root」的交付定位冲突（见 2026-12-07-m4-m5-handoff-and-route-decision.md）。
# 这里改成交付主线真正会用的链路：
#   rootfs + loader（容器） → 文件视图/设备/包管理 → 进程内假 AMS → Application 就绪
#
# 用法：sh /data/local/tmp/full_chain.sh
ROOTFS=${ROOTFS:-/data/local/tmp/rootfs-x86}
LOADER=${LOADER:-/data/local/tmp/libdsh_alpine.so}
DEX=${DEX:-/data/local/tmp/amshook.dex}

say() { echo "== $1"; }

say "1/4 前置检查"
miss=0
for f in "$ROOTFS/lib/ld-musl-x86_64.so.1" "$LOADER" "$DEX"; do
    if [ -e "$f" ]; then echo "  OK   $f"; else echo "  MISS $f"; miss=$((miss+1)); fi
done
[ $miss -eq 0 ] || { echo "FULL_CHAIN RESULT=MISSING_FILES"; exit 1; }

say "2/4 容器文件视图门禁（m2_demo）"
sh /data/local/tmp/m2_demo.sh | tail -1
m2=$?

say "3/4 M7 骨架门禁（m7_demo）"
sh /data/local/tmp/m7_demo.sh | tail -1
m7=$?

say "4/4 汇总"
[ $m2 -eq 0 ] && [ $m7 -eq 0 ] && { echo "FULL_CHAIN RESULT=ALL_PASS"; exit 0; }
echo "FULL_CHAIN RESULT=FAILED (m2=$m2 m7=$m7)"
exit 1
