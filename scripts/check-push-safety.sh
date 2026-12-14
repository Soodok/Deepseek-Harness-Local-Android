#!/usr/bin/env bash
# check-push-safety.sh —— 推送（对外发布）前的零成本自查。
#
# 只读本地 git 索引，不联网、不改仓库。检查三件事：
#   1) 敏感文件名（.env / keystore / 私钥 / 凭据）
#   2) 常见 token 模式（GitHub / OpenAI / AWS / Slack）
#   3) 超大文件（>10MB，提醒是否真该入库）
#
# 用法：bash scripts/check-push-safety.sh
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 2

fail=0

echo "== 1) 敏感文件名"
NAME_HITS=$(git ls-files | grep -Ei '(^|/)(\.env(\..*)?|.*\.keystore|.*\.jks|id_rsa|id_ed25519|.*\.p12|.*\.pem|credentials.*|secrets\.(json|ya?ml|toml))$' || true)
if [ -n "$NAME_HITS" ]; then
  echo "$NAME_HITS" | sed 's/^/  HIT  /'
  echo "  → 这些文件不该入库（或先确认已被 .gitignore 覆盖）"
  fail=1
else
  echo "  none"
fi

echo "== 2) token 模式"
TOK_HITS=$(git grep -lIE 'ghp_[A-Za-z0-9]{20,}|sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,}' -- . 2>/dev/null || true)
if [ -n "$TOK_HITS" ]; then
  echo "$TOK_HITS" | sed 's/^/  HIT  /'
  echo "  → 先在本地轮换这些凭据，再考虑推送"
  fail=1
else
  echo "  none"
fi

echo "== 3) 超大文件（>10MB）"
BIG=$(git ls-files -z | xargs -0 -I{} sh -c 'test -f "{}" && s=$(wc -c < "{}"); [ "$s" -gt 10485760 ] && echo "$s {}"' 2>/dev/null | sort -rn | head -5 || true)
if [ -n "$BIG" ]; then
  echo "$BIG" | awk '{printf "  BIG  %6.1fMB  %s\n", $1/1048576, $2}'
  echo "  → 只是提醒，不判失败"
else
  echo "  none"
fi

if [ "$fail" -ne 0 ]; then
  echo "PUSH_SAFETY=FAIL"
  exit 1
fi
echo "PUSH_SAFETY=PASS"
exit 0