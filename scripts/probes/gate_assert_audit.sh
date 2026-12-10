#!/system/bin/sh
# gate_assert_audit.sh —— 列出弱断言候选供人工复核（启发式，不是判决）。
# 判定：判据模式里不含 : = ^ .* 这类标记/前缀特征 → REVIEW。
# 已知误报：程序自打印 token（BIONIC_OK）、errno 文案（被测对象本身）。
# 用法：sh scripts/probes/gate_assert_audit.sh [文件...]
DIR=${PROBES:-scripts/probes}
AWK=$DIR/gate_assert_audit.awk
FILES="$@"
[ -z "$FILES" ] && FILES="$DIR/m2_matrix.sh $DIR/m3_matrix.sh $DIR/m7_matrix.sh"
for f in $FILES; do
    [ -f "$f" ] || { echo "SKIP $f (missing)"; continue; }
    awk -f "$AWK" "$f"
done
echo AUDIT_DONE