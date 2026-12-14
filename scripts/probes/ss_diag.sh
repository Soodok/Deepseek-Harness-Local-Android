#!/system/bin/sh
# ss_diag.sh —— system_server 启动失败矩阵的逐层定位探针
#
# 目的：让后来者一步定位「自己的 system_server 卡在哪一层」，不用重跑 18 轮。
# 用法：adb shell 'sh ss_diag.sh'
#
# 每层输出 LAYER=<n> VERDICT=<ok|fail> 与证据行，最后打印 SUMMARY。

ok() { echo "LAYER=$1 VERDICT=$2 $3"; }

echo '===== system_server 启动失败矩阵诊断 ====='
echo "device=$(getprop ro.product.model) sdk=$(getprop ro.build.version.sdk) selinux=$(getenforce)"
echo "uid=$(id -u) domain=$(cat /proc/self/attr/current 2>/dev/null)"

# LAYER 1: 二进制与框架可用性
if [ -x /system/bin/app_process ] || [ -x /system/bin/app_process64 ]; then
  ok 1 ok "app_process present"
else
  ok 1 fail "app_process missing"; fi
if [ -r /system/framework/services.jar ]; then
  ok 2 ok "services.jar readable ($(ls -l /system/framework/services.jar | awk '{print $5}' 2>/dev/null) bytes)"
else
  ok 2 fail "services.jar unreadable"; fi

# LAYER 2: dalvik-cache 属主（ART 启动第一道墙）
# 判据必须看「实际生效的那个 dalvik-cache」：ANDROID_DATA 会改写它的位置。
# 硬编码 /data/dalvik-cache 会假红（R112b 已证：ANDROID_DATA 指到 App 私有目录后 ART 能跑）。
AD="${ANDROID_DATA:-/data}"
DC="$AD/dalvik-cache"
if [ -n "$ANDROID_DATA" ]; then
  echo "  NOTE: ANDROID_DATA=$ANDROID_DATA -> dalvik-cache at $DC"
fi
# ★ 域感知：shell 域（uid 2000）测 /data/user/0/<pkg> 会假红（DAC 0700），
#   本项目反复踩过（R180：「用 shell 域测只有 App 域才有的权限」）。
#   这里主动识别并改用 run-as。
DOMAIN_MISMATCH=0
case "$DC" in
  /data/user/*|/data/data/*)
    if [ "$(id -u)" = "2000" ]; then
      PKG=$(echo "$DC" | sed -e "s#^/data/user/[0-9]*/##" -e "s#^/data/data/##" | cut -d/ -f1)
      if [ -n "$PKG" ] && run-as "$PKG" true 2>/dev/null; then
        echo "  NOTE: 当前是 shell 域，改用 run-as $PKG 检查（否则会假红）"
        DOMAIN_MISMATCH=1
        if run-as "$PKG" sh -c "mkdir -p $DC 2>/dev/null; [ -w $DC ] && echo OK" 2>/dev/null | grep -q OK; then
          ok 3 ok "dalvik-cache writable ($DC, via run-as $PKG)"
        else
          ok 3 fail "dalvik-cache not writable ($DC, via run-as $PKG)"
        fi
      fi
    fi
    ;;
    *) ;;
    esac
if [ "$DOMAIN_MISMATCH" = "1" ]; then
  : # 已用 run-as 判定，跳过下面的直连检查
elif [ -d "$DC" ] || mkdir -p "$DC" 2>/dev/null; then
  if [ -w "$DC" ]; then
    ok 3 ok "dalvik-cache writable ($DC)"
  else
    ok 3 fail "dalvik-cache exists but not writable ($DC) — set ANDROID_DATA to a writable dir"
  fi
else
  ok 3 fail "dalvik-cache not creatable ($DC) — set ANDROID_DATA to a writable dir"
fi

# LAYER 3: /dev/binder 可达性（SELinux sock_file 那堵墙）
if [ -e /dev/binder ]; then
  if sh -c 'exec 3<>/dev/binder' 2>/dev/null; then
    ok 4 ok "/dev/binder openable"
  else
    ok 4 fail "/dev/binder denied (SELinux sock_file; check dmesg for avc: denied { write })"
  fi
else
  ok 4 fail "/dev/binder missing"; fi

# LAYER 4: 能否连到 servicemanager（真实 vs 我们的 broker）
if [ -x /system/bin/service ]; then
  CNT=$(/system/bin/service list 2>/dev/null | wc -l)
  echo "  service_list_count=$CNT"
  if [ "$CNT" -gt 100 ]; then
    ok 5 ok "servicemanager reachable (host namespace, $CNT services)"
  elif [ "$CNT" -gt 0 ]; then
    ok 5 partial "servicemanager reachable but few services ($CNT) — maybe our broker"
  else
    ok 5 fail "servicemanager unreachable"
  fi
else
  ok 5 skip "service binary missing"; fi

# LAYER 5: zygote 是否在跑
ZY=$(pidof zygote64 2>/dev/null || pidof zygote 2>/dev/null)
if [ -n "$ZY" ]; then
  ok 6 ok "zygote running pid=$ZY"
else
  ok 6 fail "zygote not running"; fi

# LAYER 6: ART 命名空间墙（clns-1）—— 只能在真跑时报，这里做静态提示
echo '  NOTE: if you see "library X not accessible for the namespace clns-1",'
echo '        that is the ART nativeloader wall (R146-R148/R189). Not fixable via LD_LIBRARY_PATH.'

# SUMMARY
echo '===== SUMMARY ====='
echo '若 LAYER=3 fail：卡在 ART 启动前（dalvik-cache 属主）'
echo '若 LAYER=4 fail：卡在 SELinux sock_file（需改 sepolicy 或 permissive）'
echo '若 LAYER=6 ok 但仍崩：查 dmesg 的 avc，再查 clns-1 命名空间'
echo 'SS_DIAG_DONE'