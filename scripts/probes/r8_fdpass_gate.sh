#!/system/bin/sh
# r8_fdpass_gate.sh —— R8 新增能力的常驻门禁：fd 穿过 cleaner 边界并落到指定号上
#
# 为什么单独做门禁：这不是一次性的实验结论，而是 loader 的协议能力。
# 任何改动 cleaner_exec / cleaner_loop / SCM_RIGHTS 相关代码后，必须重跑它。
#
# 用法（设备上，App 私有目录内）：
#   run-as app.dsh.runtime sh -c 'sh /data/local/tmp/r8_fdpass_gate.sh'
#
# 依赖：files/libld.so（loader）、files/rootfs/alpine/tmp/{initsock4,sp2}
#       initsock4 = 静态桩（建 1 个 socket 装到 fd 5，setenv 后 exec 目标）
#       sp2       = 动态 bionic 探针（必须带 PT_INTERP=/system/bin/linker64）

PKG=${PKG:-app.dsh.runtime}
R=/data/user/0/$PKG/files
S=$R/rootfs/alpine/tmp
# ★loader 路径可配，且默认用**协议 v2 的产物**。
#   踩过的坑：files/libld.so 是旧版（协议 v1），跑出来 want=23；
#   而 libld5.so 是协议 v2，跑出来 want=5。用错二进制 → 门禁全红但不是能力退化。
LOADER=${LOADER:-$R/libld5.so}
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

# 0) 前置自检：缺件直接报错，不把「环境不全」误判成「能力退化」
MISS=0
for f in "$LOADER" "$S/initsock4" "$S/sp2"; do
  [ -e "$f" ] || { echo "PRECHECK_MISSING $f"; MISS=1; }
done
if [ "$MISS" = "1" ]; then
  echo 'DELIVERABLE_FDPASS=PRECHECK_FAIL'
  exit 2
fi

# 1) 跑一次：桩建 fd 5 → loader 交给 cleaner → 探针在 fd 5 上验
OUT=$(timeout 20 "$LOADER" -m /system:/system "$R/rootfs/alpine" /lib/ld-musl-x86_64.so.1 /tmp/initsock4 /tmp/sp2 2>&1)
RC=$?

# 2) 断言：桩确实建了 fd 5
case "$OUT" in *'ANDROID_SOCKET_dshprobe=5'*) ok 1 'stub created fd 5';; *) ok 0 'stub created fd 5';; esac
ok "$( [ "$RC" = '0' ] && echo 1 || echo 0 )" "loader exit code 0 (got $RC)"

# 2b) ★断言：被测 loader 是协议 v2（有 CLEANER_MSG 打点）。
#     没有这一项，就会在「二进制过期」时把门禁红当成能力退化——
#     本轮实际踩到：旧 libld.so 跑出 want=23，门禁红 7 项，全是假红。
case "$OUT" in *'CLEANER_MSG n='*) ok 1 'loader speaks protocol v2' ;; *) ok 0 "loader speaks protocol v2 (may be stale: $LOADER)" ;; esac

# 3) 断言：fd 进了 SCM_RIGHTS
case "$OUT" in *'CLEANER_SEND_FDS n=1'*) ok 1 'fd sent via SCM_RIGHTS';; *) ok 0 'fd sent via SCM_RIGHTS';; esac

# 4) ★关键断言：装到的是**正确的号**，不是「列表里出现过某个号」
#    上一轮的假绿就是只判「9 和 10 出现了」；必须逐号比对 want 与 got。
GOT_LINE=$(echo "$OUT" | grep 'CLEANER_GOT' | head -1)
if echo "$GOT_LINE" | grep -q 'fd=5 want=5'; then ok 1 'fd placed on the EXACT requested number (5==5)'
else ok 0 "fd placed on requested number ($GOT_LINE)"; fi

# 5) 断言：装好之后 fcntl(F_GETFD) 有效（CLOEXEC 已清）
case "$OUT" in *'SOCKPROBE_FDVALID rc=0'*) ok 1 'fd valid after exec (CLOEXEC cleared)';; *) ok 0 'fd valid after exec';; esac

# 6) 断言：它真的是个监听 socket，不是碰巧有效的别的 fd
case "$OUT" in *'acceptconn=1'*) ok 1 'fd is a listening socket';; *) ok 0 'fd is a listening socket';; esac
case "$OUT" in *'SOCKPROBE_TYPE type=1'*) ok 1 'fd type is SOCK_STREAM';; *) ok 0 'fd type is SOCK_STREAM';; esac
case "$OUT" in *'SOCKPROBE_RESULT ok'*) ok 1 'probe final result ok';; *) ok 0 'probe final result ok';; esac

# 7) 负对照：环境里那条别人的 ANDROID_SOCKET_adbd 必须是无效的（fdc=-1）
#    如果它显示有效，说明我们扫到了不属于自己的 fd，映射逻辑有问题。
case "$OUT" in *'ANDROID_SOCKET_adbd'*)
  if echo "$OUT" | grep 'ANDROID_SOCKET_adbd' | grep -q 'fdc=-1'; then
    ok 1 'foreign ANDROID_SOCKET_adbd correctly ignored'
  else
    ok 0 'foreign ANDROID_SOCKET_adbd correctly ignored'
  fi
  ;;
*'SOCKPROBE_FDS_BEGIN'*) ok 1 'no foreign ANDROID_SOCKET_* in env';;
*) ok 0 'foreign-fd check inconclusive';;
esac

# ===== 第二段：三 fd 场景（多 fd 映射）=====
# 单 fd 通过对「映射逻辑」的覆盖太少；三个 fd 才能暴露顺序错位与互相覆盖。
# initsock3 建 3 个 socket 装到 5/6/7 并 setenv 三个 ANDROID_SOCKET_*，再 exec 目标。
OUT3=$(timeout 20 "$LOADER" -m /system:/system "$R/rootfs/alpine" /lib/ld-musl-x86_64.so.1 /tmp/initsock3 /tmp/sp2 2>&1)
case "$OUT3" in *'CLEANER_SEND_FDS n=3'*) ok 1 '3 fds sent via SCM_RIGHTS';; *) ok 0 '3 fds sent via SCM_RIGHTS';; esac

# 逐号比对三个映射（不是「出现了 5/6/7」这种弱断言）
for pair in '5 5' '6 6' '7 7'; do
  W=${pair%% *}; G=${pair##* }
  if echo "$OUT3" | grep -q "CLEANER_GOT fd=$G want=$W"; then
    ok 1 "3-fd mapping $G -> $W exact"
  else
    ok 0 "3-fd mapping $G -> $W exact"
  fi
done

# 三个都装成功（而不是只装了第一个）
case "$OUT3" in *'CLEANER_FDS got=3 placed=3'*) ok 1 'all 3 fds placed';; *) ok 0 'all 3 fds placed';; esac

# 三个 fd 在 exec 前都有效（CLOEXEC 都清了）
NAFTER=$(echo "$OUT3" | grep -c 'CLEANER_AFTER fd=' )
NOK=$(echo "$OUT3" | grep 'CLEANER_AFTER fd=' | grep -c 'getfd=0')
ok "$( [ "$NOK" = '3' ] && echo 1 || echo 0 )" "all 3 fds valid before exec (got $NOK/$NAFTER)"

echo '===== SUMMARY ====='
T=$((PASS+FAIL))
echo "R8_GATE PASS=$PASS FAIL=$FAIL TOTAL=$T"
if [ "$FAIL" = "0" ] && [ "$T" -ge 8 ]; then
  echo 'DELIVERABLE_FDPASS=PASS'
  exit 0
fi
echo 'DELIVERABLE_FDPASS=FAIL'
exit 1