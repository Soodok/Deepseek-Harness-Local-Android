# R207：M6 文档 —— 三层渲染架构

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36 / Adreno 840）　**全程非 root**

## 一、架构总览

```
┌──────────────────────────────────────────────────────────────┐
│                      应用层（App 域）                        │
│  u:r:runas_app:s0 · uid 10338 · 无 root · 无特权            │
└──────────────────────────────────────────────────────────────┘
                            │
        ┌───────────────────┼───────────────────┐
        ↓                   ↓                   ↓
┌───────────────┐   ┌───────────────┐   ┌───────────────┐
│  路径 A：GPU  │   │  路径 B：CPU  │   │  路径 C：回传 │
│  EGL surfacel │   │  自算光栅     │   │  memfd 共享   │
└───────────────┘   └───────────────┘   └───────────────┘
        │                   │                   │
        ↓                   ↓                   ↓
  Adreno 840           /dev/null(内存)     跨进程可见内存
  389 fps @ 1216×2640  14–23 fps @ 1216×2640   414 采样点 0 bad
  2.57 ms/帧           43–63 ms/帧            57616 字节
```

## 二、三条路径各自解决什么问题

| 路径 | 解决 | 不需要 | 代价 |
|---|---|---|---|
| **A. GPU** | 「要快」 | SurfaceFlinger / gralloc / WMS | 依赖 `libEGL.so` 可 dlopen |
| **B. CPU** | 「没 GPU 也要能出图」 | 任何图形库、zlib | 慢 17–25 倍 |
| **C. 回传** | 「渲染进程 → App 主进程」 | 文件系统、磁盘 IO | 需要 fork 继承 fd |

**三条路径互不依赖**——A 挂不影响 B，B 挂不影响 C。

## 三、路径 A：EGL surfaceless + 真 GPU

```
dlopen /system/lib64/libEGL.so          ─┐
dlopen /system/lib64/libGLESv2.so       ─┤
                                         ↓
eglGetDisplay(EGL_DEFAULT_DISPLAY)    ← 不需要 native window
eglInitialize                          → META-EGL 1.5
eglChooseConfig(PBUFFER_BIT, ES2)
eglCreatePbufferSurface(1216×2640)     ← 离屏，不碰 WindowManager
eglCreateContext / eglMakeCurrent      → GL_RENDERER=Adreno (TM) 840
glScissor / glClear / glFinish         ← 真 GPU 执行
glReadPixels(RGBA)                     → CPU 拿到像素
```

**关键**：`pbuffer` 从创建到销毁全程不需要 `SurfaceFlinger` 或 `gralloc`。

## 四、路径 B：CPU 纯软件渲染

```
对角渐变背景（逐像素算术）
  ↓
两个实心三角形（重心坐标判据）
  ↓
圆形（距离场 + 明暗）
  ↓
PNG 编码：stored deflate block（BFINAL/BTYPE=00）
  + 自算 CRC32（查表）
  + 自算 adler32
  ↓
落盘 922 KB（640×480）
```

**零依赖**：不用 zlib、不用 libpng、不用任何图形库。

## 五、路径 C：共享内存回传

```
memfd_create("dsh_frame") → ftruncate(57616)
  ↓
宿主 mmap(MAP_SHARED) 写帧头（16 字节）
  ↓
fork 子进程 → mmap 同一 fd → 渲染 → msync
  ↓
宿主从自己映射读回 → 逐像素比对（414 采样点 0 bad）
  ↓
反向：宿主写 0xAA/0xBB/0xCC → 子进程读回校验
```

## 六、能力矩阵（全部真机非 root 实测）

| 能力 | 结果 | 判据 |
|---|---|---|
| EGL 初始化 | ✅ | `eglInitialize=1` |
| 真 GPU 渲染器 | ✅ | `Adreno (TM) 840` |
| GPU 满分辨率吞吐 | ✅ | **389.2 fps**（2.57 ms/帧）|
| GPU 小分辨率吞吐 | ✅ | **2549.4 fps**（0.392 ms/帧）|
| GPU 像素正确 | ✅ | `(51,115,242)/(51,204,89)/(229,51,64)` |
| CPU 软件渲染 | ✅ | 14.2–23.1 fps @ 1216×2640 |
| PNG 字节级正确 | ✅ | IHDR/CRC 全 True，303 种颜色 |
| 共享内存回传 | ✅ | 414 采样 0 bad + 反向哨兵 |
| 5 分钟稳定 | ✅ | 341747 帧 0 错、RSS 恒定 |

## 七、明确做不到的（不是没做，是做不到）

| 能力 | 为什么 |
|---|---|
| **上屏（显示到真实屏幕）** | 需要 `SurfaceControl` → `SurfaceFlinger`，而后者非 root 起不来（R189）|
| `/dev/input` 读取 | DAC：`crw-rw---- root:input`，runas_app 不在 input 组（R202）|
| `/dev/dma_heap/*` | `cr--r--r-- system:system`，App 域无读权限 |
| framebuffer (`/dev/fb0`) | **节点根本不存在**（本机无 fb 设备）|

## 八、与 R189 判决的修正

R189 当时写「M6 整线 deferred」，本轮证明**这个外推过宽**：

| R189 证明的 | 实际范围 |
|---|---|
| `surfaceflinger` 二进制起不来 | **仅限系统进程** |
| — | App 侧 EGL/GLES **完全可用** |

教训：**「某个二进制跑不起来」不等于「它提供的能力全部不可用」**。

应该问的是：这个能力有没有**别的调用路径**？

## 九、文件索引

| 文件 | 作用 |
|---|---|
| `harness/swrender/eglprobe.c` | 探 EGL surfaceless 可用性 |
| `harness/swrender/gpurender.c` | GPU 渲染 + glReadPixels + PNG |
| `harness/swrender/gpubench.c` | GPU 吞吐基准 |
| `harness/swrender/gpuloop.c` | 长时间 GPU 稳定性 |
| `harness/swrender/swrender.c` | CPU 纯软件渲染 + PNG |
| `harness/swrender/renderloop.c` | CPU 帧率基准 |
| `harness/swrender/shmframe.c` | 共享内存帧回传 |
| `harness/swrender/dprobe.c` | 读系统属性（DPI 等）|
| `harness/swrender/fbview.c` | 探 framebuffer（本机不存在）|
| `scripts/probes/r203_m6_matrix.sh` | M6 回归组 9 项 |