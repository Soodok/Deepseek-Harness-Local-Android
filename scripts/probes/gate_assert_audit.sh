#!/system/bin/sh
# gate_assert_audit.sh —— 列出「弱断言」候选，供人工复核（启发式，不是判决）。
#
# 判定规则：ck/case 的判据模式里若不含 : = ^ .* 这类「标记/前缀」特征，
# 就列为 REVIEW —— 说明它可能只匹配一个裸词，错误信息里出现同词也会通过。
#
# 已知误报：程序自己打印的大写 token（BIONIC_OK 等）也会被列出，属预期。
#
# 用法：sh scripts/probes/gate_assert_audit.sh [文件...]
DIR=${PROBES:-scripts/probes}
FILES="$@"
[ -z "$FILES" ] && FILES="$DIR/m2_matrix.sh $DIR/m3_matrix.sh $DIR/m7_matrix.sh"
for f in $FILES; do
    if [ ! -f "$f" ]; then echo "SKIP $f (missing)"; continue; fi
    awk '
      /^[ \t]*ck [a-z_0-9]+[ \t]+"\$o[0-9]"/ {
        n = split($0, a, "'\''");
        if (n >= 3) {
          pat = a[2];
          weak = 1;
          if (pat ~ /[=:^]/) weak = 0;
          if (pat ~ /\.\*/) weak = 0;
          if (weak) printf "REVIEW %s:%d  pattern=\047%s\047\n", FILENAME, NR, pat;
        }
      }
    ' "$f"
done
echo AUDIT_DONE