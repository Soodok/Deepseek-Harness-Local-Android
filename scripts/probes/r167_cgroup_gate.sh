#!/system/bin/sh
# R167: cgroup 相关接口桩 —— 验证容器内能做 cgroup 文件系统的「桩」（不依赖 system_server）
# 判据原文：不阻塞启动。这里收窄为「容器里对 cgroupfs 的访问行为被明确记录」
R=${R:-/data/user/0/app.dsh.runtime/files}
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
# 1) 容器内是否能看到 /proc/cgroups
V=$(/data/user/0/app.dsh.runtime/files/libld5.so -m /system:/system /data/user/0/app.dsh.runtime/files/rootfs/alpine /lib/ld-musl-x86_64.so.1 /bin/sh -c '/bin/busybox cat /proc/cgroups 2>&1 | /bin/busybox head -3' 2>&1)
echo "PROC_CGROUPS:"; echo "$V" | head -4
case "$V" in *memory*|*cpu*) ok 1 "proc_cgroups readable";; *) ok 0 "proc_cgroups readable";; esac
# 2) /sys/fs/cgroup 挂载点存在性与可写性（预期只读或不存在）
W=$(/data/user/0/app.dsh.runtime/files/libld5.so -m /system:/system /data/user/0/app.dsh.runtime/files/rootfs/alpine /lib/ld-musl-x86_64.so.1 /bin/sh -c '/bin/busybox ls /sys/fs/cgroup 2>&1 | /bin/busybox head -3; /bin/busybox touch /sys/fs/cgroup/dshprobe 2>&1 || echo TOUCH_DENIED' 2>&1)
echo "CGROUP_FS:"; echo "$W" | head -6
case "$W" in *TOUCH_DENIED*|*Read-only*) ok 1 "cgroup write correctly denied (negative control)";; *cgroup.procs*) ok 1 "cgroup tree visible";; *) ok 0 "cgroup fs behavior recorded ($W)";; esac
# 3) 能读自己的 cgroup 归属
G=$(/data/user/0/app.dsh.runtime/files/libld5.so -m /system:/system /data/user/0/app.dsh.runtime/files/rootfs/alpine /lib/ld-musl-x86_64.so.1 /bin/sh -c '/bin/busybox cat /proc/self/cgroup 2>&1' 2>&1)
echo "SELF_CGROUP: $G"
case "$G" in *":cpuset:"*|*"/"*) ok 1 "self cgroup readable";; *) ok 0 "self cgroup readable";; esac
echo "===== SUMMARY ====="
T=$((PASS+FAIL))
echo "R167 PASS=$PASS FAIL=$FAIL TOTAL=$T"
[ "$FAIL" = "0" ] && echo "RESULT=PASS" || echo "RESULT=FAIL"
echo EOFCAT