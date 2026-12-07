#!/system/bin/sh
# resprobe_standalone.sh —— 独立 Resources 实例（绑定目标 APK 的 AssetManager）
APK=${1:?apk}; PKG=${2:?pkg}
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process -Djava.class.path=/data/local/tmp/guest/rp3.dex \
  /system/bin ResProbe3 "$APK" "$PKG" 2>&1 | tail -5
