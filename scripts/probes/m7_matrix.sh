#!/system/bin/sh
# M7 回归组（R237）：10 项断言，全部来自 harness 的真实输出。
# 注意：sed 里连续两条 s/// 会叠加（0→1→0），判定必须用 if 分支，不能靠 sed 反转。
PASS=0; FAIL=0; TOTAL=0
# 输出日志路径可配：App 域（run-as）里不可写 /data/local/tmp，需指到私有目录
OUT=${OUT:-/data/local/tmp/m7_matrix.log}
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

ok() {
    TOTAL=$((TOTAL+1))
    if [ "$1" = "1" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL: $2"; fi
}
want() {
    if grep -q "$2" "$OUT"; then ok 1 "$1"; else ok 0 "$1"; fi
}

rm -f "$OUT"
HAPP_CLASS=android.app.Application CLASSPATH=$DEX timeout 25 app_process /system/bin AmsHook > "$OUT" 2>&1 &
PID=$!
sleep 10
if kill -0 $PID 2>/dev/null; then ALIVE=1; else ALIVE=0; fi
wait $PID 2>/dev/null

want 'singleton field'      'SINGLETON_FIELD=IActivityManagerSingleton'
want 'proxy installed'      'PROXY_INSTALLED'
want 'attach called'        'AMS_CALL attachApplication'
want 'attach impl'          'ATTACH impl=android.app.ActivityThread'
want 'bind ok'              'BIND returned OK'
want 'app_ready timing'     'PERF app_ready t='
# ★不能断言本地化后的字符串：中文 ROM 上同一个 app_name 解析成「基本互动屏保」，
#   英文设备才是 Basic Daydreams。断言资源 ID（aapt 固定）而非文案。
want 'resource app_name'    'app_name id=0x7f050000'
want 'framework Application' 'APP_STATE initialApplication=android.app.Application'
ok $ALIVE 'alive after 10s'
RSS=$(grep 'PERF app_ready' "$OUT" | /system/bin/toybox sed 's/.*rss=\([0-9]*\)KB.*/\1/')
if [ -n "$RSS" ] && [ "$RSS" -lt 262144 ]; then ok 1 'rss under 256MB'; else ok 0 'rss under 256MB'; fi

echo "M7_MATRIX PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ] && [ "$TOTAL" -ge 8 ]; then exit 0; else exit 1; fi
