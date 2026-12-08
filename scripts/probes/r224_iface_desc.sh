#!/system/bin/sh
# R224 门禁：向应用 binder 请求接口描述符
# 判据：从 attach 拿到的 IApplicationThread binder 对象上取到描述符字符串
D=/data/local/tmp/r224run
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }
rm -rf $D; mkdir -p $D
DEX=${DEX:-/data/local/tmp/amshook.dex}

HAPP_CLASS=android.app.Application CLASSPATH=$DEX timeout 20 app_process /system/bin AmsHook > $D/out.log 2>&1 &
sleep 9

# 1) attach 阶段拿到了 binder 对象
grep -q 'CB_ASBINDER' $D/out.log && ok 1 'binder object obtained' || ok 0 'binder object obtained'

# 2) ★描述符取到且内容正确
grep -q 'CB_DESC android.app.IApplicationThread' $D/out.log \
  && ok 1 'descriptor = IApplicationThread' || ok 0 'descriptor = IApplicationThread'

# 3) 描述符不是错误分支
grep -q 'CB_DESC_ERR' $D/out.log && ok 0 'descriptor call succeeded' || ok 1 'descriptor call succeeded'

# 4) queryLocalInterface 反查一致（本地对象确实是 IApplicationThread 的实现）
grep -q 'CB_QLI android.app.ActivityThread' $D/out.log \
  && ok 1 'queryLocalInterface matches' || ok 0 'queryLocalInterface matches'

# 5) 进程完成 lifecycle（没有因探针崩溃）
grep -q 'APP_CTX app_name' $D/out.log && ok 1 'lifecycle completed' || ok 0 'lifecycle completed'

echo '==PROBE'
grep -E 'CB_DESC|CB_QLI' $D/out.log | head -3
echo "R224 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi