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
case "$E" in *'GL_RENDERER=Adreno'*) ok 1 'GPU renderer = Adreno';; *) ok 0 "GPU renderer ($(echo "$E" | grep GL_RENDERER))";; esac

# 3) surfaceless 扩展存在
case "$E" in *'HAS_surfaceless=1'*) ok 1 'surfaceless available';; *) ok 0 'surfaceless';; esac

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