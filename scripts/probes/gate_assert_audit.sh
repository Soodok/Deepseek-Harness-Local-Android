#!/system/bin/sh
# gate_assert_audit.sh —— 列出弱断言候选供人工复核（启发式，不是判决）。
# 判定：判据模式里不含 : = ^ .* 这类标记/前缀特征 → REVIEW。
# 已知误报：程序自打印 token（BIONIC_OK）、errno 文案（被测对象本身）。
# 用法：sh scripts/probes/gate_assert_audit.sh [文件...]
DIR=${PROBES:-scripts/probes}
AWK=$DIR/gate_assert_audit.awk
# 用 "$@" 逐个取，路径里可能有空格（Windows 工作区名）
if [ $# -eq 0 ]; then
  set -- "$DIR/m2_matrix.sh" "$DIR/m3_matrix.sh" "$DIR/m7_matrix.sh"
fi
for f in "$@"; do
    [ -f "$f" ] || { echo "SKIP $f (missing)"; continue; }
    awk -f "$AWK" "$f"
done
echo AUDIT_DONE