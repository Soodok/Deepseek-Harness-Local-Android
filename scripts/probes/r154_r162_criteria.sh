#!/system/bin/sh
# r154_r162_criteria.sh - 判据区分度实验
# 问题：R154-R162 的判据（service check X / cmd X 有返回）在没有我们的 system_server 时是否也成立？
PASS=0; FAIL=0
ok() { if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

echo "===== A. 负对照：我们的 system_server 完全不存在时，判据是否成立 ====="
OURS=0
for p in /proc/[0-9]*; do
  C=$(cat $p/cmdline 2>/dev/null | tr '\0' ' ')
  case "$C" in *"com.android.server.SystemServer"*) OURS=$((OURS+1));; esac
done
echo "our_system_server_procs=$OURS"
for n in activity package window power display input; do
  R=$(service check $n 2>/dev/null | tr -d '\r')
  echo "  check_$n=$R"
  case "$R" in *found*) ok 1 "literal: check $n found";; *) ok 0 "literal: check $n found ($R)";; esac
done
AM=$(cmd activity get-config 2>&1 | head -2 | tr -d '\r' | tr '\n' '|')
echo "  am_get_config=${AM:0:60}"
case "$AM" in *""*) ok 0 "am get-config" ;; *Config*|*config*|*density*) ok 1 "literal: cmd activity get-config returns";; *) ok 0 "literal: cmd activity get-config returns" ;; esac
PM=$(pm list packages 2>/dev/null | wc -l)
echo "  pm_packages=$PM"
[ "${PM:-0}" -ge 10 ] && ok 1 "literal: pm list packages >=10" || ok 0 "literal: pm list packages (${PM:-0})"
WM=$(dumpsys window 2>/dev/null | wc -l)
echo "  dumpsys_window_lines=$WM"
[ "${WM:-0}" -ge 10 ] && ok 1 "literal: dumpsys window >=10 lines" || ok 0 "literal: dumpsys window (${WM:-0})"

echo "===== B. 域内归因：这些服务属于谁 ====="
for n in activity package window input; do
  B=$(service check $n 2>/dev/null | grep -o 'pid [0-9]*' | head -1 | cut -d' ' -f2)
  echo "  owner_$n=${B:-none}"
done
HOSTPID=$(ps -A 2>/dev/null | grep -w system_server | head -1 | tr -s ' ' | cut -d' ' -f2)
echo "host_system_server_pid=$HOSTPID"

echo "===== C. 我们的 system_server 是否注册过任何服务 ====="
REG=0
if [ -f /data/local/tmp/c1.log ]; then
  REG=$(grep -c 'registered again' /data/local/tmp/c1.log 2>/dev/null)
fi
echo "registered_again_in_last_run=$REG"
[ "${REG:-1}" -eq 0 ] && ok 1 "our process registered nothing" || ok 0 "our process registered nothing ($REG)"

echo "===== SUMMARY ====="
T=$((PASS+FAIL))
echo "R154_R162_CRITERIA PASS=$PASS FAIL=$FAIL TOTAL=$T"
echo "说明：A 段全过 => 判据在无我们的进程时也成立，即零区分度；B/C 段说明服务属宿主"
echo EOFCAT