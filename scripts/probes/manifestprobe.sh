#!/system/bin/sh
# manifestprobe.sh —— 解析 APK 的 AndroidManifest（无 root）
APK=${1:?apk}
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process -Djava.class.path=/data/local/tmp/guest/mp.dex \
  /system/bin ManifestProbe "$APK" 2>&1 | tail -20
