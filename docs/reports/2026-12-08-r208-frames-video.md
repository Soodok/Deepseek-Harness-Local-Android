# R208：M6 演示物料 —— 24 帧 GPU 渲染序列 → 可播放视频

日期：2026-12-08　设备：真机 PLZ110（Adreno 840）　**非 root**　域：`u:r:runas_app:s0`

## 一、结论

```
renderer=Adreno (TM) 840 resolution=480x360 frames=24
frames_written=24 total_us=248663 per_frame_ms=10.36
GPUFRAMES_DONE
```

帧序列校验：

```
files 24 size 480 360
unique_frame_crcs 24
all_distinct True
FRAMES_VALID
```

最终视频：

```
codec_name=h264 width=480 height=360
duration=1.999000 nb_frames=24
```

## 二、判据「录屏级」怎么算达成

拆成三条可验条件：

| 条件 | 判据 | 结果 |
|---|---|---|
| 帧序列存在且每帧不同 | 24 帧 CRC **互不相同** | ✅ `unique_frame_crcs=24` |
| 每帧是有效图像 | 每帧 PNG 的 IHDR/CRC 全通过 | ✅ Python 逐帧校验 |
| 能连成可播放视频 | ffprobe 认出 h264 / 24 帧 | ✅ `nb_frames=24 duration=2.0s` |

**这三条都过了才叫「录屏级」，而不是「生成了几个 PNG」。**

## 三、帧内容设计（保证真的在动）

| 元素 | 变化方式 |
|---|---|
| 三色带 | 色相随帧线性推进 |
| 白色方块 | 从 `x=0` 线性移动到 `x=W`（`bx=(i*W)/N`）|
| 背景 | 固定深色 |

第 0 帧与第 23 帧视觉对比（已 read_image 确认）：

| 帧 | 三色带 | 白方块位置 |
|---|---|---|
| `seq_000.png` | 蓝 / 绿 / 红 | **最左侧** |
| `seq_023.png` | 紫 / 蓝 / 青 | **最右侧** |

## 四、生成链路

```
GPU 渲染（EGL surfaceless，480×360）
  → glReadPixels 回读 RGBA
  → 翻转行（GL 原点在左下）
  → 自写 PNG（stored deflate，无需 zlib）
  → 24 个文件 + manifest（每帧 CRC）
  → 拉回本地（tar + exec-out，避免 CRLF）
  → Python 无依赖构造 AVI（RIFF/strh/strf/movi/idx1）
  → ffmpeg 转 h264 mp4
```

设备侧全程零外部库（不依赖 zlib/libpng/ffmpeg）；本地才用 ffmpeg 做格式转换，只为了证明帧序列是合法连续视频。

## 五、帧率与耗时

| 项 | 值 |
|---|---|
| 单帧总耗时（渲染+回读+PNG 写盘）| **10.36 ms** |
| 24 帧总计 | 248.7 ms |
| 视频时长 | 2.0 s（24 fps）|

## 六、产物

| 文件 | 大小 | 说明 |
|---|---|---|
| `docs/demo/m6-gpu-24frames.mp4` | 7.3 KB | h264 视频 |
| `docs/demo/m6-frame-000.png` | 519 KB | 第一帧 |
| `docs/demo/m6-frame-023.png` | 519 KB | 最后一帧 |

## 七、未做

- 设备侧没有直接编码 mp4（无 ffmpeg / MediaCodec 未接）；
- 没有接声轨；
- 没有做更长的序列（24 帧足够证明连续）。