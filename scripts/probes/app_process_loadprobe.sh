#!/system/bin/sh
# app_process_loadprobe.sh —— 验证「在容器里加载真实 APK 的类」（无需 root）
# 用法：sh app_process_loadprobe.sh [apk 路径] [类名]
# 判据：输出 LOADED <类名> super=<父类>
DEX=/data/local/tmp/guest/harness.dex
APK=${1:-/system/app/BasicDreams/BasicDreams.apk}
CLS=${2:-com.android.dreams.basic.Colors}

[ -f "$DEX" ] || { echo "FAIL: 缺 $DEX（LoadProbe 的 dex）"; exit 1; }
[ -f "$APK" ] || { echo "FAIL: 找不到 APK $APK"; exit 1; }

ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process -Djava.class.path=$DEX:$APK \
  /system/bin LoadProbe "$CLS" 2>&1 | tail -2
