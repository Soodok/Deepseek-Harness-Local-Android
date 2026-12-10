function judge(pat, tag,   weak) {
  if (pat == "") return;
  weak = 1;
  if (pat ~ /[=:^]/) weak = 0;
  if (pat ~ /\.\*/) weak = 0;
  if (weak) printf "REVIEW %s:%d  %s=[%s]\n", FILENAME, NR, tag, pat;
}
{
  if ($0 ~ /^[ \t]*ck [a-z_0-9]+[ \t]+"\$o[0-9]"/) {
    n = split($0, a, "'");
    if (n >= 3) judge(a[2], "ck");
  }
  if ($0 ~ /grep -q/) {
    n2 = split($0, b, "'");
    if (n2 >= 3) judge(b[2], "grep");
    else {
      n3 = split($0, c, "\"");
      if (n3 >= 3) judge(c[2], "grep");
    }
  }
}