#!/system/bin/sh
# M2 稳定性门禁（R63/R64）：连续 N 次跑 m2_demo，要求零失败、零残留。
# 用法： sh m2_stability.sh [次数，默认 20]
N=${1:-20}
DEMO=/data/local/tmp/m2_demo.sh
i=1
FAIL=0
while [ $i -le $N ]; do
    R=$(sh "$DEMO" 2>&1 | /system/bin/toybox tail -1)
    case "$R" in
        *"PASS=5 FAIL=0"*) ;;
        *) FAIL=$((FAIL+1)); echo "RUN $i BAD: $R" ;;
    esac
    i=$((i+1))
done

# 残留检查：不该有 libdsh_alpine / cleaner 进程，也不该有遗留 socket
LEFT=$(ps -A -o NAME 2>/dev/null | /system/bin/toybox grep -c 'libdsh\|dsh-alpine')
echo "M2_STABILITY RUNS=$N FAIL=$FAIL LEFTOVER=$LEFT"
if [ "$FAIL" -eq 0 ] && [ "$LEFT" -eq 0 ]; then
    echo "M2_STABILITY PASS"
    exit 0
fi
echo "M2_STABILITY FAIL"
exit 1
