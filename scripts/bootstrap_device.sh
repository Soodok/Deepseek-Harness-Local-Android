#!/usr/bin/env bash
# bootstrap_device.sh —— 从源码重建并推送全部门禁产物到真机（可重复、可校验）
#
# 解决的问题：门禁跑不起来时，最大的时间浪费是「设备上的二进制是从哪来的？」
# 本脚本把「仓库源码 → 交叉编译 → 推送到 App 私有目录 → sha256 校验」串成一条命令。
#
# 用法：
#   sh scripts/bootstrap_device.sh            # 全量重建 + 推送 + 校验
#   sh scripts/bootstrap_device.sh --verify   # 只校验设备上的文件（不重建）
#   ADB=/path/to/adb SERIAL=1.2.3.4:5555 sh scripts/bootstrap_device.sh
set -u

MODE="${1:-build}"
ADB="${ADB:-/d/AndroidWatch_ADB_ToolBox/adb/adb.exe}"
SERIAL="${SERIAL:-192.168.101.21:9000}"
NDK="${NDK:-E:/Android/Sdk/ndk/28.2.13676358}"
SDK_PLATFORM="${SDK_PLATFORM:-E:/Android/Sdk/platforms/android-36/android.jar}"
D8="${D8:-E:/Android/Sdk/build-tools/36.0.0/d8.bat}"
PKG="${PKG:-app.dsh.runtime}"
RT="${RT:-../dsh-linux-runtime}"
OUT="${OUT:-E:/tmp/dsh-bootstrap}"   # 必须是 Windows 形式（d8/javac 用）

# ★ ABI 可切换（真机 arm64 / 模拟器 x86_64）。交叉编译器是 Windows 程序，
#   路径必须是 E:/... 形式；编译器名随 ABI 变。
ABI="${ABI:-arm64}"
case "$ABI" in
  arm64)  CC_ABI="$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin/aarch64-linux-android30-clang.cmd" ;;
  x86_64) CC_ABI="$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin/x86_64-linux-android30-clang.cmd" ;;
  *) echo "BOOTSTRAP_FAIL: unknown ABI $ABI"; exit 2 ;;
esac
[ -x "$CC_ABI" ] || [ -f "$CC_ABI" ] || { echo "BOOTSTRAP_FAIL: compiler not found: $CC_ABI"; exit 2; }

fail() { echo "BOOTSTRAP_FAIL: $*"; exit 1; }
step() { echo; echo "== $*"; }

[ -x "$ADB" ] || fail "adb not found: $ADB"
[ -f "$SDK_PLATFORM" ] || fail "android.jar not found: $SDK_PLATFORM"

A() { "$ADB" -s "$SERIAL" "$@"; }

# ★TARGET_CHECK：把「到底推给了哪台设备」变成硬校验。
#   踩过的坑（2026-12-10）：SERIAL 默认值是真机 serial，在模拟器上不加 SERIAL=emulator-5570
#   就静默推到了真机，脚本照样打印 BOOTSTRAP_RESULT=PASS —— 于是「PASS」其实覆盖的是另一台设备。
#   这里加两道：① 打印目标设备的 serial/model/abi（让日志自己能回答「推给了谁」）
#            ② 编译架构与设备架构不符直接失败（这是上面那个坑的判定条件）
step '0/5 校验目标设备'
DEV_STATE=$("$ADB" -s "$SERIAL" get-state 2>&1 | tr -d '\r')
[ "$DEV_STATE" = "device" ] || fail "device not ready: $SERIAL ($DEV_STATE)"
DEV_MODEL=$(A shell getprop ro.product.model 2>/dev/null | tr -d '\r')
DEV_ABI=$(A shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')
echo "  TARGET serial=$SERIAL model=$DEV_MODEL abi=$DEV_ABI  build_abi=$ABI"
case "$ABI:$DEV_ABI" in
  arm64:arm64-v8a|arm64:arm64) ;;
  x86_64:x86_64|x86_64:x86) ;;
  *) fail "ABI 不匹配：编译的是 $ABI，设备 $SERIAL 是 $DEV_ABI（推过去的二进制跑不起来）" ;;
esac

# 设备上的目标清单：名字 -> 仓库里的来源
# 校验方式是 sha256 对比，不用 mtime（推送会改 mtime）
declare_manifest() {
  MANIFEST="$OUT/manifest.sha256"
  : > "$MANIFEST"
  add() { printf '%s  %s\n' "$1" "$2" >> "$MANIFEST"; }
  add dsh_br      "$1/dsh_br"
  add dsh_srv     "$1/dsh_srv"
  add dsh_cli     "$1/dsh_cli"
  add dsh_shim.so "$1/dsh_shim.so"
  add egl         "$1/egl"
  add gpur        "$1/gpur"
  add shmf        "$1/shmf"
  add rl          "$1/rl"
  add swr         "$1/swr"
  add miniinit    "$1/miniinit"
  add crash.sh    "$1/crash.sh"
  add r165.rc     "$1/r165.rc"
  add amshook.dex "$1/amshook.dex"
  # ★loader 也要推：之前漏了它，门禁一直跑设备上的旧 libld.so（协议 v1），
  #   症状是「fd 装错号」，被误判成能力退化（本轮踩过）。
  add libld5.so   "$1/libld5.so"
}

if [ "$MODE" != "--verify" ]; then
  step '1/5 重建 usbinder（broker / server / client / shim）'
  [ -f "$RT/src/usbinder/build.sh" ] || fail "runtime repo not found: $RT"
  ( cd "$RT/src/usbinder" && NDK="$NDK" sh build.sh "$ABI" ) || fail 'usbinder build failed'
  mkdir -p "$OUT"
  cp "$RT/src/usbinder/broker-$ABI"        "$OUT/dsh_br"
  cp "$RT/src/usbinder/server-$ABI"        "$OUT/dsh_srv"
  cp "$RT/src/usbinder/client_aidl-$ABI"   "$OUT/dsh_cli"
  cp "$RT/src/usbinder/libbinder_shim-$ABI.so" "$OUT/dsh_shim.so"
  # miniinit 不在 build.sh 里，单独编
  "$CC_ABI" -O2 -Wall -Wextra -o "$OUT/miniinit" "$RT/src/usbinder/miniinit.c" \
    || fail 'miniinit build failed'
  chmod +x "$OUT/dsh_br" "$OUT/dsh_srv" "$OUT/dsh_cli" "$OUT/miniinit"

  step '1b/5 复制 loader（协议 v2）'
  # loader 由 dsh-linux-runtime 构建，这里只搬运 + 记录哈希
  RT_LD="$RT/build/libdsh_alpine-$ABI.so"
  if [ -f "$RT_LD" ]; then
    cp "$RT_LD" "$OUT/libld5.so" && echo "  OK   libld5.so ($(stat -c %s "$OUT/libld5.so" 2>/dev/null || echo ?) 字节)"
  else
    fail "loader 未构建：$RT_LD（先在 dsh-linux-runtime 跑 build/build.sh $ABI）"
  fi

  step '2/5 交叉编译渲染探针（静态链接 shmf/rl/swr，动态 egl/gpur）'
  # ★ clang.cmd 是 Windows 程序，不认 /e/... 的 MSYS 路径，必须转成 E:/... 形式
  SW="$(cygpath -m "$(pwd)/harness/swrender")"
  "$CC_ABI" -O2 -static -o "$OUT/shmf" "$SW/shmframe.c"   || fail 'shmframe build failed'
  "$CC_ABI" -O2 -static -o "$OUT/rl"   "$SW/renderloop.c" || fail 'renderloop build failed'
  "$CC_ABI" -O2 -static -o "$OUT/swr"  "$SW/swrender.c"   || fail 'swrender build failed'
  "$CC_ABI" -O2 -o "$OUT/egl"  "$SW/eglprobe.c" -ldl      || fail 'eglprobe build failed'
  "$CC_ABI" -O2 -o "$OUT/gpur" "$SW/gpurender.c" -ldl     || fail 'gpurender build failed'
  chmod +x "$OUT/shmf" "$OUT/rl" "$OUT/swr" "$OUT/egl" "$OUT/gpur"

  step '3/5 重建 amshook.dex（javac + d8）'
  AM="$(cygpath -m "$(pwd)/harness/amshook")"
  ( cd "$AM" && rm -rf "$OUT/dexcls" && mkdir -p "$OUT/dexcls" \
    && javac -encoding UTF-8 -source 8 -target 8 -bootclasspath "$SDK_PLATFORM" \
           -d "$OUT/dexcls" AmsHook.java MyApp.java Reflect.java ProbeActivity.java ) || fail 'javac failed'
  ( cd "$AM" && ls "$OUT"/dexcls/*.class > "$OUT/cls.txt" ) || fail 'class list failed'
  ( cd "$AM" && "$D8" --min-api 29 --output "$OUT" $(cat "$OUT/cls.txt") ) || fail 'd8 failed'
  cp "$OUT/classes.dex" "$OUT/amshook.dex"

  step '4/5 生成 init 配置（crash.sh / r165.rc）'
  cat > "$OUT/crash.sh" <<EOF
#!/system/bin/sh
/system/bin/date +%s%3N >> /data/user/0/$PKG/files/stamps.txt
exit 7
EOF
  cat > "$OUT/r165.rc" <<EOF
service crasher /system/bin/sh /data/user/0/$PKG/files/crash.sh
    class core
EOF
  chmod +x "$OUT/crash.sh"

  declare_manifest "$OUT"
fi

if [ "$MODE" = "--verify" ]; then
  [ -f "$OUT/manifest.sha256" ] || fail "no manifest at $OUT/manifest.sha256 (run without --verify first)"
  MANIFEST="$OUT/manifest.sha256"
fi

step '5/5 推送 + 校验'
A shell "run-as $PKG mkdir -p files" 2>/dev/null
# dex 必须先 rm 再写，否则 chmod 444 之后 cat > 会静默失败（R112b 踩过）
A shell "run-as $PKG rm -f files/amshook.dex" 2>/dev/null
BAD=0
while read -r NAME SRC; do
  [ -n "$SRC" ] || continue
  # 先算宿主侧期望值（推送不改内容，chmod 也不改内容）
  WANT=$(sha256sum "$SRC" | cut -c1-64)
  # run-as 读不了 /data/local/tmp，所以 push 到公共目录再用 run-as cat 搬进私有目录
  # ★ adb 会读 stdin，把 while 循环从 $MANIFEST 读的行吃掉（只处理第一行的根因）
  # ★ adb.exe 是 Windows 程序，不认 /e/... 的 MSYS 路径（会报 cannot stat），必须转 Windows 形式
  WSRC="$(cygpath -m "$SRC")"
  A push "$WSRC" "/data/local/tmp/$NAME" >/dev/null 2>&1 < /dev/null || { echo "  BAD  $NAME (push)"; BAD=1; continue; }
  # ★ 必须先 rm：chmod 444 之后 cat > 会静默写不进去（R112b 踩过）
  # ★ 重定向必须在设备侧：写进 adb shell 的双引号里，由设备 shell(uid 2000) 读 /data/local/tmp 再喂给 run-as 的 stdin。
  #   写在宿主侧（引号外）宿主打不开 /data/local/tmp → "No such file or directory"；
  #   改读宿主文件又会因 adb shell 的 stdin 分帧而截断（实测 29512 字节只过去 928）。
  A shell "run-as $PKG sh -c 'rm -f files/$NAME; cat > files/$NAME' < /data/local/tmp/$NAME" >/dev/null 2>&1 < /dev/null
  if [ "$NAME" = "amshook.dex" ]; then
    A shell "run-as $PKG chmod 444 files/$NAME" >/dev/null 2>&1 < /dev/null
  else
    A shell "run-as $PKG chmod 755 files/$NAME" >/dev/null 2>&1 < /dev/null
  fi
  GOT=$(A shell "run-as $PKG sha256sum files/$NAME 2>/dev/null" < /dev/null | cut -d' ' -f1 | tr -d '\r')
  if [ "$GOT" = "$WANT" ]; then
    echo "  OK   $NAME"
  else
    echo "  BAD  $NAME (want $WANT got ${GOT:-EMPTY})"
    BAD=1
  fi
done < "$MANIFEST"

step '门禁脚本'
for s in r171_m5_matrix.sh r203_m6_matrix.sh deliverable_gate.sh ss_diag.sh r8_fdpass_gate.sh r247_m7_nk.sh r233_two_acts.sh m2_matrix.sh m3_matrix.sh m7_matrix.sh; do
  SRC="$(pwd)/scripts/probes/$s"
  [ -f "$SRC" ] || { echo "  MISS $s"; continue; }
  WSRC="$(cygpath -m "$SRC")"
  A push "$WSRC" "/data/local/tmp/$s" >/dev/null 2>&1 < /dev/null && echo "  OK   $s" || echo "  BAD  $s"
done
A push "$(cygpath -m "$(pwd)")/scripts/probes/r171_m5_matrix.sh" /data/local/tmp/r171.sh >/dev/null 2>&1 < /dev/null
A push "$(cygpath -m "$(pwd)")/scripts/probes/r203_m6_matrix.sh" /data/local/tmp/r203.sh >/dev/null 2>&1 < /dev/null
A push "$(cygpath -m "$(pwd)")/scripts/probes/r8_fdpass_gate.sh" /data/local/tmp/r8gate.sh >/dev/null 2>&1 < /dev/null

# ★adb push 保留源文件权限：仓库里的脚本多为 644，落到 /data/local/tmp 后不可执行，
#   门禁会在 PRECHECK 阶段报 "INIT not executable"。这里统一补执行位（真机第一次踩到）。
step '设备侧补执行位'
A shell "chmod 755 /data/local/tmp/r171.sh /data/local/tmp/r203.sh /data/local/tmp/r8gate.sh /data/local/tmp/miniinit /data/local/tmp/*.sh 2>/dev/null; true" >/dev/null 2>&1 < /dev/null

if [ "$BAD" = "1" ]; then
  echo 'BOOTSTRAP_RESULT=FAIL'
  echo '注意：文件推上了但内容不一致，通常是「源码改了没重建」或「设备上被别的实验覆盖了」。'
  exit 1
fi
echo 'BOOTSTRAP_RESULT=PASS'
echo '下一步：adb shell "sh /data/local/tmp/deliverable_gate.sh"'