#!/system/bin/sh
# R112b: App 域里 ART 加载并执行自研 dex（补齐 R112 卡住的那一半）
# 判据：DexClassLoader 加载自研类 + 反射调用其方法拿到返回值
PKG=app.dsh.runtime
D=/data/user/0/$PKG/files
DEX=$D/dexprobe.dex
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

# 1. dex 存在且无任何写位（ART 硬性要求）
MODE=$(run-as $PKG stat -c %a $DEX 2>/dev/null)
echo "dex_mode=$MODE"
case "$MODE" in 400|440|444) ok 1 "1 dex has no write bit ($MODE)";; *) ok 0 "1 dex mode=$MODE (write bit present)";; esac

run-as $PKG mkdir -p $D/dalvik-cache
# ★ 先清 logcat：第 8 项只看本次运行，不沾历史残留
logcat -c 2>/dev/null
run-as $PKG sh -c "ANDROID_DATA=$D CLASSPATH=$DEX app_process /system/bin DexProbe $DEX > $D/dexgate.log 2>&1"
OUT=$(run-as $PKG cat $D/dexgate.log 2>/dev/null)

# 2. ART 起来了（打出 DEXPROBE_START）
case "$OUT" in *DEXPROBE_START*) ok 1 "2 ART started";; *) ok 0 "2 ART started";; esac

# 3. DexClassLoader 构造成功
case "$OUT" in *DEX_LOADER_OK*) ok 1 "3 DexClassLoader ok";; *) ok 0 "3 DexClassLoader";; esac

# 4. 自研类被加载
case "$OUT" in *"CLASS_LOADED DexPayload"*) ok 1 "4 payload class loaded";; *) ok 0 "4 payload class loaded";; esac

# 5. 实例化成功
case "$OUT" in *INSTANCE*) ok 1 "5 instance created";; *) ok 0 "5 instance created";; esac

# 6. 反射调用方法拿到返回值（真执行了代码）
case "$OUT" in *PAYLOAD_HELLO_FROM_DEX*) ok 1 "6 method invoked, got return value";; *) ok 0 "6 method invoked";; esac

# 7. 正常结束（非 abort）
case "$OUT" in *DEXPROBE_DONE*) ok 1 "7 clean finish";; *) ok 0 "7 clean finish";; esac

# 8. 没有 Writable dex 错误
WR=$(logcat -d 2>/dev/null | /system/bin/grep -c "Writable dex file")
if [ "$WR" -eq 0 ]; then ok 1 "8 no writable-dex error"; else ok 0 "8 writable-dex errors=$WR"; fi

echo "==OUT"
echo "$OUT" | head -8
echo "R112B PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi