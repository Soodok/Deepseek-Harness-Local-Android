function judge(pat, tag,   weak) {
  if (pat == "") return;
  if (index(pat, "$") > 0) return;   # 变量插值，非字面量
  weak = 1;
  if (pat ~ /[=:^]/) weak = 0;
  if (pat ~ /\.\*/) weak = 0;
  # 本地化陷阱：断言里写「两个首字母大写的英文词」（如 Basic Daydreams）——
  # 中文 ROM 上解析出的是本地化文案，这类断言必然假红。断言 ID 而不是文案。
  if (pat ~ /[A-Z][a-z]+ [A-Z][a-z]+/) {
    printf "LOCALIZED %s:%d  pattern=[%s]\n", FILENAME, NR, pat;
  }
  if (weak) printf "REVIEW %s:%d  %s=[%s]\n", FILENAME, NR, tag, pat;
}
{
  # 管道陷阱：if X=$(cmd | foo) 的退出码来自管道末端 —— 缺件会被判成存在（假绿高危）
  if ($0 ~ /if [A-Za-z_][A-Za-z_0-9]*=\$\([^)]*[^|][|][^|]/) {   # 只认 if VAR=$(… | …)，且排除 ||
    printf "PIPE_IF %s:%d  %s\n", FILENAME, NR, substr($0, 1, 90);
  }
  if ($0 ~ /^[ \t]*ck [a-z_0-9]+[ \t]+"\$o[0-9]"/) {
    n = split($0, a, "'");
    if (n >= 3) judge(a[2], "ck");
  }
  if ($0 ~ /grep -q/ && $0 !~ /ok 0/) {   # ok 0 = 否定式断言，风险方向相反
    n2 = split($0, b, "'");
    if (n2 >= 3) judge(b[2], "grep");
    else {
      n3 = split($0, c, "\"");
      if (n3 >= 3) judge(c[2], "grep");
    }
  }
}