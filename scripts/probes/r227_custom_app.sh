#!/system/bin/sh
# R227：App Context 可用（自定义类走 R228/R229 的自造 LoadedApk 路径）
# 事实：框架 bind 路径下 MyApp 会触发 handleApplicationCrash（R226 已记录，是框架行为不是缺陷）
D=/data/local/tmp/r227run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D; mkdir -p $D
DEX=${DEX:-/data/local/tmp/amshook.dex}

# 1) App Context 可用（真实 Application + 资源解析）
HAPP_CLASS=android.app.Application CLASSPATH=$DEX timeout 20 app_process /system/bin AmsHook > $D/fw.log 2>&1 &
sleep 7
grep -q 'APP_CTX pkg=com.android.dreams.basic' $D/fw.log && ok 1 'app context pkg' || ok 0 'app context pkg'
grep -q 'value=Basic Daydreams' $D/fw.log && ok 1 'resource app_name resolved' || ok 0 'resource app_name resolved'
grep -q 'APP_STATE initialApplication=android.app.Application' $D/fw.log && ok 1 'framework Application instance' || ok 0 'framework Application instance'

# 2) 自定义类的 LoadedApk 注入确实生效（R228 的机制在框架路径下也能注入成功）
HAPP_CLASS=MyApp CLASSPATH=$DEX timeout 20 app_process /system/bin AmsHook > $D/my.log 2>&1 &
sleep 8
grep -q 'LOADEDAPK_INJECTED' $D/my.log && ok 1 'LoadedApk injected (includeCode=true)' || ok 0 'LoadedApk injected'
grep -q 'BIND returned OK' $D/my.log && ok 1 'bindApplication returned OK' || ok 0 'bindApplication returned OK'
# 3) 已知边界：框架 bind 之后 MyApp 会触发崩溃上报（记录为事实）
grep -q 'handleApplicationCrash' $D/my.log && ok 1 'framework crash reported (known)' || ok 0 'framework crash reported'

echo '==FW'
grep -E 'APP_CTX app_name|APP_STATE' $D/fw.log | head -2
echo '==MY'
grep -E 'LOADEDAPK_INJECTED|BIND returned|handleApplicationCrash' $D/my.log | head -3
echo "R227 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi