#!/system/bin/sh
# M7 骨架演示 + 门禁：一条命令验证「进程内假 AMS → attach → bindApplication → Application 就绪」。
#
# 用法：sh /data/local/tmp/m7_demo.sh
# 依赖：/data/local/tmp/amshook.dex（AmsHook + MyApp）
DEX=${DEX:-/data/local/tmp/amshook.dex}

# 前置自检：文件存在 ≠ 可读（2026-12-10 统一加固）
if [ ! -f "$DEX" ]; then
    echo "PRECHECK_FAIL amshook.dex missing: $DEX"
    exit 2
fi
if [ ! -r "$DEX" ]; then
    echo "PRECHECK_FAIL amshook.dex not readable: $DEX"
    exit 2
fi

out=$(HAPP_CLASS=android.app.Application CLASSPATH="$DEX" timeout 20 \
      app_process /system/bin AmsHook 2>&1)

pass=0; fail=0
check() {
    if echo "$out" | grep -q "$2"; then
        echo "PASS $1"; pass=$((pass+1))
    else
        echo "FAIL $1"; fail=$((fail+1))
    fi
}
check proxy     "PROXY_INSTALLED"
check attach    'ATTACH impl=android[.]app[.]ActivityThread'
check bind_ok   "BIND returned OK"
check app_ready "PERF app_ready t="
echo "M7_DEMO PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
