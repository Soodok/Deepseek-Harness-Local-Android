#!/system/bin/sh
# R247: 假 AMS 在真机非 root App 域完整跑通（Application 生命周期）
PKG=app.dsh.runtime
D=/data/user/0/$PKG/files
DEX=$D/amshook.dex
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

# 前置：dex 必须无写位（ART 硬性要求）
MODE=$(run-as $PKG stat -c %a $DEX 2>/dev/null)
echo "dex_mode=$MODE size=$(run-as $PKG stat -c %s $DEX 2>/dev/null)"
case "$MODE" in 400|440|444) ok 1 "1 dex has no write bit ($MODE)";; *) ok 0 "1 dex mode=$MODE";; esac

run-as $PKG rm -rf $D/dalvik-cache; run-as $PKG mkdir -p $D/dalvik-cache
logcat -c 2>/dev/null
run-as $PKG sh -c "ANDROID_DATA=$D HAPP_CLASS=android.app.Application CLASSPATH=$DEX timeout 30 app_process /system/bin AmsHook > $D/m7gate.log 2>&1"
OUT=$(run-as $PKG cat $D/m7gate.log 2>/dev/null)

# 2. 单例字段找到并装上代理
case "$OUT" in *SINGLETON_FIELD*) ok 1 "2 singleton field found";; *) ok 0 "2 singleton field";; esac
case "$OUT" in *PROXY_INSTALLED*) ok 1 "3 proxy installed";; *) ok 0 "3 proxy installed";; esac

# 4. attach 被调用且实现类正确
case "$OUT" in *'AMS_CALL attachApplication'*) ok 1 "4 attachApplication called";; *) ok 0 "4 attachApplication";; esac
case "$OUT" in *'ATTACH impl=android.app.ActivityThread'*) ok 1 "5 attach impl is ActivityThread";; *) ok 0 "5 attach impl";; esac

# 6. LoadedApk 注入成功（includeCode=true）
case "$OUT" in *'LOADEDAPK_INJECTED'*'includeCode=true'*) ok 1 "6 LoadedApk injected with code";; *) ok 0 "6 LoadedApk injected";; esac

# 7. bindApplication 走完（无 BIND ERR）
if echo "$OUT" | /system/bin/grep -q 'BIND ERR'; then ok 0 "7 bindApplication clean (BIND ERR present)"; else ok 1 "7 bindApplication clean"; fi

# 8. 应用就绪（app_ready 打点）
case "$OUT" in *'PERF app_ready'*) ok 1 "8 app_ready reached";; *) ok 0 "8 app_ready";; esac

# 9. 框架创建了 Application 实例
case "$OUT" in *'APP_STATE initialApplication=android.app.Application'*) ok 1 "9 framework Application created";; *) ok 0 "9 framework Application";; esac

# 10. 自研 Application 构造 + onCreate
case "$OUT" in *MYAPP_CTOR*) ok 1 "10 own Application ctor";; *) ok 0 "10 own Application ctor";; esac
case "$OUT" in *MYAPP_ONCREATE_CALLED*) ok 1 "11 own Application onCreate";; *) ok 0 "11 own Application onCreate";; esac

# 12. App Context 能解析真实资源名（中文 locale）
case "$OUT" in *'APP_CTX app_name'*) ok 1 "12 app context resolves resources";; *) ok 0 "12 app context";; esac

# 13. 全程无 SIGBUS / SIGABRT
CR=$(logcat -d 2>/dev/null | /system/bin/grep -c 'Fatal signal')
echo "fatal_signals=$CR"
if [ "$CR" -eq 0 ]; then ok 1 "13 no fatal signal"; else ok 0 "13 fatal signals=$CR"; fi

echo "==OUT"
echo "$OUT" | /system/bin/grep -E 'PERF|APP_STATE|MYAPP|APP_CTX|BIND' | head -8
echo "R247 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi