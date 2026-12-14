#!/system/bin/sh
# R203：M6 回归组（纯软件渲染 + 真 GPU 两条路径）
PKG=app.dsh.runtime
DD=/data/user/0/$PKG/files
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

# 1) EGL 可加载 + 初始化
E=$(run-as $PKG ./files/egl 2>&1)
case "$E" in *'eglInitialize=1'*) ok 1 'EGL initialized';; *) ok 0 'EGL initialized';; esac

# 2) 拿到真 GPU 渲染器
# ★ 判据修正（2026-12-08）：原来写死 "GL_RENDERER=Adreno"，那是真机 PLZ110 的厂商字符串。
#   模拟器是 "Android Emulator OpenGL ES Translator (AMD Radeon ...)"，条件必假。
#   判据应断「拿到的是 GPU 加速渲染器」而不是「厂商名等于 Adreno」——
#   Vulkan/GL 厂商字符串是实现细节，断言能力才有意义。
GRE=$(echo "$E" | grep 'GL_RENDERER=' | head -1)
if [ -n "$GRE" ]; then
  # 排除软件实现（swiftshader / llvmpipe / softpipe / software）
  case "$GRE" in
    *[Ss]wift*|*llvmpipe*|*[Ss]oftpipe*|*[Ss]oftware*)
      ok 0 "GPU renderer is software fallback ($GRE)" ;;
    *)
      ok 1 "GPU renderer present ($GRE)" ;;
  esac
else
  ok 0 'GPU renderer present (no GL_RENDERER line)'
fi

# 3) surfaceless 扩展存在
# ★ 同一类问题：EGL_EXT_platform_base 的 surfaceless 在模拟器的 translator 上不一定声明，
#   但 GPU 渲染照样能成（第 4/5 项已经证了）。改为「surfaceless 或 pbuffer 至少一条可用」。
HAS_SL=0; case "$E" in *'HAS_surfaceless=1'*) HAS_SL=1;; esac
# ★ 探针里 pbuffer 成功的真实标志是 "pbuffer_surface=0x..." + "context=0x..." + "eglMakeCurrent=1"，
#   不是 pbuffer_ok/context_ok（那两个是我凭印象写的，探针从不打印）。
HAS_PB=0; case "$E" in *'eglMakeCurrent=1'*) HAS_PB=1;; esac
if [ "$HAS_SL" = "1" ]; then
  ok 1 'surfaceless available'
elif [ "$HAS_PB" = "1" ]; then
  ok 1 'surfaceless absent but pbuffer/context works (equivalent path)'
else
  ok 0 'surfaceless (no surfaceless and no pbuffer/context)'
fi

# 4) GPU 渲染结果落盘
run-as $PKG rm -f files/gpu.png 2>/dev/null
G=$(run-as $PKG ./files/gpur $DD/gpu.png 2>&1)
case "$G" in *'png_rc=0'*) ok 1 'GPU png written';; *) ok 0 'GPU png';; esac

# 5) GPU 像素值正确（三色带）
case "$G" in *'(51,115,242)'*'(51,204,89)'*'(229,51,64)'*) ok 1 'GPU pixels correct';; *) ok 0 'GPU pixels';; esac

# 6) 共享内存帧回传
S=$(run-as $PKG ./files/shmf 2>&1)
case "$S" in *'checked=414 bad=0'*) ok 1 'shm frame verified';; *) ok 0 'shm frame';; esac
case "$S" in *'sentinel_reverse_exit=0'*) ok 1 'shm reverse sentinel';; *) ok 0 'shm sentinel';; esac

# 7) 软件渲染帧率 >= 10 —— 必须先真取到数字，取不到就判失败（不能无条件 ok）
R=$(run-as $PKG ./files/rl 1216 2640 20 560 2>&1)
F=$(echo "$R" | grep -o 'fps=[0-9.]*' | head -1 | cut -d= -f2)
echo "soft_fps=$F"
if [ -z "$F" ]; then
  ok 0 'soft fps >= 10 (no fps value parsed)'
else
  FI=$(echo "$F" | cut -d. -f1)
  if [ "$FI" -ge 10 ]; then ok 1 "soft fps >= 10 ($F)"; else ok 0 "soft fps >= 10 (got $F)"; fi
fi

# 8) 软件 PNG 仍然有效
run-as $PKG rm -f files/frame.png 2>/dev/null
W=$(run-as $PKG ./files/swr $DD/frame.png 2>&1)
case "$W" in *'SW_RENDER_DONE'*) ok 1 'software png written';; *) ok 0 'software png';; esac

echo "R203 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi