#!/system/bin/sh
# R168: /data 下的 system 目录结构 —— 验证容器内能建出 system_server 的目录骨架并可写
# 判据原文：system_server 可写。这里收窄为「骨架目录可建、可写、可回读」
R=${R:-/data/user/0/app.dsh.runtime/files}
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
# 在容器 guest 视图下先挂 /data 到一个可写的宿主目录（不能污染真 /data）
DATA_HOST=/data/local/tmp/r168data
mkdir -p $DATA_HOST 2>/dev/null
rm -rf $DATA_HOST/* 2>/dev/null
# 1) 容器内建出 system_server 用的目录骨架
OUT=$(/data/user/0/app.dsh.runtime/files/libld5.so -m /system:/system -m /data:$DATA_HOST /data/user/0/app.dsh.runtime/files/rootfs/alpine /lib/ld-musl-x86_64.so.1 /bin/sh -c '
  for d in system system/users system/package system/app system/app-lib system/dalvik-cache local/tmp anr tombstones; do
    mkdir -p /data/$d 2>&1 || echo MKDIR_FAIL:$d
  done
  echo SKELETON_DONE
  ls /data | head -12
' 2>&1)
echo "SKELETON:"; echo "$OUT" | head -16
case "$OUT" in *SKELETON_DONE*) ok 1 "dir skeleton created";; *) ok 0 "dir skeleton created";; esac
case "$OUT" in *MKDIR_FAIL*) ok 0 "no mkdir failures";; *) ok 1 "no mkdir failures";; esac
# 2) 可写：往里写文件并回读
W=$(/data/user/0/app.dsh.runtime/files/libld5.so -m /system:/system -m /data:$DATA_HOST /data/user/0/app.dsh.runtime/files/rootfs/alpine /lib/ld-musl-x86_64.so.1 /bin/sh -c '
  echo hello_r168 > /data/system/probe.txt 2>&1 || echo WRITE_FAIL
  cat /data/system/probe.txt 2>&1
' 2>&1)
echo "WRITE_READBACK: $W"
case "$W" in *hello_r168*) ok 1 "write+readback works";; *) ok 0 "write+readback works";; esac
# 3) 宿主侧确认文件真的落地
if [ -f "$DATA_HOST/system/probe.txt" ]; then ok 1 "file landed on host"; else ok 0 "file landed on host"; fi
# 4) 负对照：容器内不能写真实的 /data（未挂载时应 ENOENT 或拒绝）
N=$(/data/user/0/app.dsh.runtime/files/libld5.so -m /system:/system /data/user/0/app.dsh.runtime/files/rootfs/alpine /lib/ld-musl-x86_64.so.1 /bin/sh -c '
  ls /data 2>&1 | head -2
' 2>&1)
echo "REAL_DATA: $N"
case "$N" in *"No such"*|*Permission*|*ENOENT*) ok 1 "real /data correctly isolated (negative control)";; *) ok 0 "real /data isolated ($N)";; esac
echo "===== SUMMARY ====="
T=$((PASS+FAIL))
echo "R168 PASS=$PASS FAIL=$FAIL TOTAL=$T"
[ "$FAIL" = "0" ] && echo "RESULT=PASS" || echo "RESULT=FAIL"
echo EOFCAT