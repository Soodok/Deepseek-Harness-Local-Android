#!/system/bin/sh
# minicontext.sh —— 最小 Context 桩 + APK PathClassLoader（无 root）
APK=${1:-/system/app/BasicDreams/BasicDreams.apk}
CLS=${2:-com.android.dreams.basic.Colors}
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process -Djava.class.path=/data/local/tmp/guest/mc.dex \
  /system/bin MiniContextProbe "$APK" "$CLS" 2>&1 | tail -8
