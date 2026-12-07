#!/system/bin/sh
# resprobe.sh —— 验证「无 root 加载真实 APK 的资源」
# 用法：sh resprobe.sh <apk> <package> [资源名]
APK=${1:?apk}; PKG=${2:?pkg}; NAME=${3:-app_name}
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process -Djava.class.path=/data/local/tmp/guest/resprobe.dex \
  /system/bin ResProbe "$APK" "$PKG" "$NAME" 2>&1 | grep -E '^A' | tail -3
