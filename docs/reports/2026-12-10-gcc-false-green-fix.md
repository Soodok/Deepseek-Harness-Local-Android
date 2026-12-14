# 修掉一处假绿：`gcc_present` 断言把 "not found" 当成通过

日期：2026-12-10　设备：emulator-5570（Android 14 / SDK 34）

## 怎么发现的

上一轮我给 `sqlite_count` 加了 SKIP 守卫：`if echo "$o6" | grep -q "not found"; then SKIP`。

装上 sqlite 后重跑，结果**仍然 SKIP**。查容器内实际状态：

```
/bin/sh: /usr/bin/gcc: not found      <-- gcc 没装
SQLITE_PRESENT
3.45.3 2024-04-15 13:34:05 ...        <-- sqlite 装好了，能跑
```

**我的守卫匹配到的是 gcc 那行 `not found`，把 sqlite 误判成缺失了。**

## 顺带暴露了第二个问题：假绿

原来的 gcc 断言：

```sh
ck gcc_present "$o6" 'gcc'
```

`$o6` 里含 `/bin/sh: /usr/bin/gcc: not found` —— **这行本身就含 `gcc` 字样**，
所以 `grep -q gcc` 命中，断言判 **PASS**。

**gcc 根本没装，断言却是绿的。**这是典型的「判据宽于被测对象」。

证据：改动前那一轮输出里既没有 gcc 的 FAIL 也没有 SKIP，而容器内 `/usr/bin/gcc` 实测不存在。

## 改法：让容器输出显式标记，断言只认标记

容器内改成（一次性采集）：

```sh
if G=$(/usr/bin/gcc --version 2>/dev/null | head -1); then
    [ -n "$G" ] && echo "GCC_OK:$G" || echo NO_GCC
else echo NO_GCC; fi

if S=$(/usr/bin/sqlite3 --version 2>/dev/null | head -1); then
    echo "SQLITE_OK:$S";
    sqlite3 /tmp/m.db "...select count(*) from t;";
else echo NO_SQLITE; fi
```

断言侧：

```sh
if echo "$o6" | grep -q "NO_GCC"; then
    echo "  SKIP gcc_present (gcc not installed in this rootfs)"
else
    ck gcc_present "$o6" 'GCC_OK:gcc'
fi

if echo "$o6" | grep -q "NO_SQLITE"; then
    echo "  SKIP sqlite_count (sqlite3 not installed in this rootfs)"
else
    ck sqlite_count "$o6" '^2$'
fi
```

关键差别：**装了但跑不起来**时不会打印 `GCC_OK:`，断言会真红；
只有「确实没装」才走 `NO_GCC` → SKIP。三态互不掩盖。

## 实测（三连）

```
  SKIP gcc_present (gcc not installed in this rootfs)
MATRIX PASS=42 FAIL=0 TOTAL=42
MATRIX PASS=42 FAIL=0 TOTAL=42
MATRIX PASS=42 FAIL=0 TOTAL=42
```

43 项 = 42 PASS（含 **sqlite_count 现在真跑通**）+ 1 SKIP（gcc 未装）。

## 教训

1. **字符串匹配当断言，等于把「出现该词」当「功能可用」**。错误信息里天然带程序名。
   正确做法是让被测端输出**结构化标记**（`OK:` 前缀 + 真实内容），断言只认标记。
2. **一个守卫匹配整个输出块，会串味**。守卫条件必须绑定**那一条**命令的结果，不能 grep 全部。
3. 这两个问题互为因果：宽守卫造成假 SKIP，宽断言造成假 PASS，正好互相掩护了一轮。

## 复现

```sh
adb shell su 0 sh /data/local/tmp/m2_matrix.sh    # 期望 42 PASS / 0 FAIL / 1 SKIP
```
