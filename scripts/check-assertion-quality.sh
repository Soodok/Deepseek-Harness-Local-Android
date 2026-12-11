#!/usr/bin/env bash
# check-assertion-quality.sh —— 宿主侧门禁：检查常驻门禁脚本的断言质量。
#
# 把「弱断言审计」变成可回归的检查：常驻门禁里出现新的裸词断言就退出非零。
# 允许清单见 ALLOW（每条都要写清为什么合理）。
#
# 用法：bash scripts/check-assertion-quality.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
AUDIT="$HERE/probes/gate_assert_audit.sh"

GATES=(m2_matrix.sh m3_matrix.sh m7_matrix.sh r171_m5_matrix.sh r203_m6_matrix.sh r8_fdpass_gate.sh deliverable_gate.sh r233_two_acts.sh)

# 允许保留的候选（每条都要写清「除被测对象还有谁产生该串」的答案）：
#   r8_fdpass_gate.sh:67  负对照——要求别人那条 ANDROID_SOCKET_adbd 映射成 fdc=-1，
#                         case 只筛相关行，真正判据是内层 fdc=-1
#   m2_matrix.sh:42,61  "Linux version" 内核串，只来自 /proc/version
#   m2_matrix.sh:42,61    "processor"     同上 /proc/cpuinfo
#   m2_matrix.sh:45       "3\.20"         Alpine 版本号
#   m2_matrix.sh:49       "00 00 00 00"    /dev/zero 真实字节
#   m2_matrix.sh:58       "/bin/busybox"   readlink 目标
#   m2_matrix.sh:73-77  5 条 errno 文案  被测对象本身就是该字符串
#   m2_matrix.sh:79       "Read-only file system" 同上（EROFS）
#   m2_matrix.sh:81,110,112  BIONIC_OK / PROXY_INSTALLED / BIND returned OK
#                         程序自打印 token，错误信息不会含
#   m2_matrix.sh:114      "Basic Daydreams"  资源字符串值
#   r233_two_acts.sh 目前 0 条候选：两次启动断言已锚定 "ok com." 前缀（含 \.）防 null 假绿；
#                    HLA_ERR 用 grep -c 赋值、不在本审计的 grep -q 形态里。纳入 GATES 是为将来改动兜底。
ALLOW="r8_fdpass_gate.sh:67 m2_matrix.sh:42 m2_matrix.sh:43 m2_matrix.sh:46 m2_matrix.sh:50 m2_matrix.sh:59 m2_matrix.sh:61 m2_matrix.sh:62 m2_matrix.sh:73 m2_matrix.sh:74 m2_matrix.sh:75 m2_matrix.sh:76 m2_matrix.sh:77 m2_matrix.sh:81 m2_matrix.sh:83 m2_matrix.sh:119 m2_matrix.sh:121"

fail=0
PATHS=()
missing=0
for f in "${GATES[@]}"; do
  if [ -f "$HERE/probes/$f" ]; then
    PATHS+=("$HERE/probes/$f")
  else
    # 被检脚本不存在 = 这道检查失去对象，必须红；否则「删掉门禁」反而让质量门禁变绿
    echo "MISSING_GATE $f"
    missing=$((missing+1))
  fi
done
if [ "$missing" -gt 0 ]; then
  echo "ASSERT_QUALITY=FAIL missing_gates=$missing"
  exit 1
fi
OUT=$(sh "$AUDIT" "${PATHS[@]}" 2>&1)
COUNT=$(echo "$OUT" | grep -c '^REVIEW' || true)
echo "ASSERT_AUDIT candidates=$COUNT"

while IFS= read -r line; do
  case "$line" in REVIEW*) ;; *) continue;; esac
  # REVIEW path:line  tag=[pat]
  loc=$(echo "$line" | sed 's/^REVIEW //; s/  .*//')
  file=$(basename "${loc%%:*}")
  key="$file:${loc##*:}"
  case "$ALLOW" in
    *"$key"*) echo "  ALLOWED  $key  $(echo "$line" | sed 's/.*=//')" ;;
    *) echo "  UNEXPECTED  $key  $(echo "$line" | sed 's/.*=//')"; fail=$((fail+1)) ;;
  esac
done <<EOF
$OUT
EOF

# ── 管道陷阱：if VAR=$(cmd | foo) —— if 判的是 foo 的退出码，缺件会被判成存在 ──
PIPE_HITS=$(echo "$OUT" | grep '^PIPE_IF' || true)
if [ -n "$PIPE_HITS" ]; then
  echo "$PIPE_HITS" | while IFS= read -r l; do echo "  PIPE_TRAP  $(echo "$l" | sed 's/^PIPE_IF //')"; done
  fail=$((fail+1))
fi
echo "PIPE_IF_TRAPS=$(echo "$PIPE_HITS" | grep -c . || true)"

# ── 本地化陷阱：断言里写两个首字母大写的英文词（产品名/UI 文案）——
#    中文 ROM 上解析出的是本地化文案，这类断言必然假红。断言资源 ID 而不是文案。
LOC_HITS=$(echo "$OUT" | grep '^LOCALIZED' || true)
if [ -n "$LOC_HITS" ]; then
  echo "$LOC_HITS" | while IFS= read -r l; do echo "  LOCALIZED  $(echo "$l" | sed 's/^LOCALIZED //')"; done
  fail=$((fail+1))
fi
echo "LOCALIZED_TEXT=$(echo "$LOC_HITS" | grep -c . || true)"

if [ "$fail" -gt 0 ]; then
  echo "ASSERT_QUALITY=FAIL unexpected=$fail"
  exit 1
fi
echo "ASSERT_QUALITY=PASS"
exit 0