#!/system/bin/sh
# 交付门禁：把三条独立能力合成一次判定
#   A) binder 服务栈（R171，10 项）
#   B) 渲染三路径（R203，9 项）
#   C) init 崩溃重启（R165，间隔<5s）
PKG=app.dsh.runtime
run-as $PKG mkdir -p files 2>/dev/null

# ★ 前置自检（R171 踩过：上轮清理删了 files/dsh_*，第一个断言才报错，白跑一轮）
MISSING=0
for f in dsh_br dsh_srv dsh_cli dsh_shim.so egl gpur shmf rl swr miniinit crash.sh r165.rc libld5.so; do
  run-as $PKG test -e files/$f 2>/dev/null || { echo "PRECHECK_MISSING files/$f"; MISSING=1; }
done
for f in /data/local/tmp/r171.sh /data/local/tmp/r203.sh /data/local/tmp/r8gate.sh; do
  [ -e $f ] || { echo "PRECHECK_MISSING $f"; MISSING=1; }
done
if [ "$MISSING" = "1" ]; then
  echo 'PRECHECK_FAIL — 先补齐上述文件再跑（不要在缺件时判定能力退化）'
  echo 'DELIVERABLE_GATE=PRECHECK_FAIL'
  exit 2
fi
echo 'PRECHECK_OK'
echo '===== A: binder (r171) ====='
A=$(sh /data/local/tmp/r171.sh 2>&1 | /system/bin/grep '^R171 PASS')
echo "$A"
echo '===== B: rendering (r203) ====='
B=$(sh /data/local/tmp/r203.sh 2>&1 | /system/bin/grep '^R203 PASS')
echo "$B"
echo '===== C: restart (r165) ====='
run-as $PKG sh -c 'rm -f files/stamps.txt files/r165.out'
run-as $PKG sh -c 'UB_SVC_LOGDIR=files UB_LOG_FILE=files/r165.log ./files/miniinit files/r165.rc --sockdir files/sock --run-seconds 6 > files/r165.out 2>&1'
PREV=0; MAX=0
for S in $(run-as $PKG cat files/stamps.txt 2>/dev/null); do
  if [ $PREV -ne 0 ]; then D=$((S-PREV)); [ $D -gt $MAX ] && MAX=$D; fi
  PREV=$S
done
RN=$(run-as $PKG cat files/stamps.txt 2>/dev/null | wc -l)
echo "restarts=$RN max_gap_ms=$MAX"
C=FAIL
[ $MAX -gt 0 ] && [ $MAX -lt 5000 ] && C=PASS
echo "C=$C"

echo '===== D: r8 fd-pass (r8_fdpass_gate) ====='
# D 组（fd 穿过 cleaner 边界）依赖 x86_64 的 musl rootfs 与两个 x86 探针，
# 在 arm64 真机上无法执行 —— 按三态约定记 SKIP，不记 FAIL（缺件不是能力退化）。
DABI=$(getprop ro.product.cpu.abi 2>/dev/null)
DR8=""
D_SKIP=0
case "$DABI" in
  x86_64) DR8=$(run-as $PKG sh -c 'sh /data/local/tmp/r8gate.sh' 2>&1 | /system/bin/grep '^R8_GATE PASS'); echo "$DR8" ;;
  *) echo "SKIP D: r8 门禁依赖 x86_64 rootfs（当前 abi=$DABI，rootfs=alpine x86）"; D_SKIP=1 ;;
esac
echo '===== E: r233 activity (r233_two_acts) ====='
ER233=$(sh /data/local/tmp/r233_two_acts.sh 2>&1)
echo "$ER233" | grep -E '^PASS|^FAIL|^SKIP|R233_GATE|PRECHECK'
E_SKIP=0
case "$ER233" in
  *'SKIP r233'*) E_SKIP=1; E_STATE=SKIP; echo 'E=SKIP (arch)' ;;
  *'FAIL=0'*)    E_STATE=PASS; echo 'E=PASS' ;;
  *)             E_STATE=FAIL; echo 'E=FAIL' ;;
esac
echo '===== SUMMARY ====='
OC=0
case "$A" in *'FAIL=0'*) echo 'A=PASS';; *) echo 'A=FAIL'; OC=1;; esac
case "$B" in *'FAIL=0'*) echo 'B=PASS';; *) echo 'B=FAIL'; OC=1;; esac
echo "C=$C"; [ "$C" = PASS ] || OC=1
echo "E=$E_STATE"
case "$E_STATE" in
  SKIP) ;;          # 架构不具备，不计回归
  PASS) ;;
  *)    OC=1 ;;
esac
if [ "$D_SKIP" = "1" ]; then
  echo 'D=SKIP (arch)'
else
  case "$DR8" in *'FAIL=0'*) echo 'D=PASS';; *) echo 'D=FAIL'; OC=1;; esac
fi
if [ $OC -eq 0 ]; then echo 'DELIVERABLE_GATE=PASS'; else echo 'DELIVERABLE_GATE=FAIL'; fi
exit $OC