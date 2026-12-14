# R198–R200 / R211–R212：上屏链路的能力边界（实测后的定论）

日期：2026-12-10　设备：emulator-5554（Android 16 / SDK 36 / Enforcing）

## 一、执行域分界（这是本轮最有价值的事实）

```
su 域   screencap            → rc=0，162767 字节 PNG
su 域   screenrecord 1s      → rc=0，66996 字节 MP4
App 域  screencap (run-as)   → "Failed to take screenshot. Capturing failed."
```

**SurfaceFlinger 的访问权在 SELinux 域上是有边界的**：su 域能读屏幕，App 域不能。

## 二、NDK 的 ASurfaceControl 不能凭空建 layer（实测）

NDK 28.2 自带 `<android/surface_control.h>`，`ASurfaceChild` API 是公开的（API 29+）。
我写了 `harness/winshow/sctest.c`，只用公开 API：

```c
ASurfaceControl* sc = ASurfaceControl_create(NULL, "dsh-winshow");
ASurfaceTransaction* tx = ASurfaceTransaction_create();
ASurfaceTransaction_setVisibility(tx, sc, SHOW);
ASurfaceTransaction_setZOrder(tx, sc, 100000);
ASurfaceTransaction_setGeometry(tx, sc, &src, &dst, 0);
ASurfaceTransaction_setColor(tx, sc, 0.2f, 0.4f, 0.8f, 1.0f, ADATASPACE_UNKNOWN);
ASurfaceTransaction_apply(tx);
```

实测输出：

```
STEP begin
nullptr passed as parent argument
Aborted
```

**`ASurfaceControl_create` 要求 `parent` 非空**（`__attribute__((nonnull))` 语义）。
也就是说它只能**在已有 surface 下面挂子 surface**，不能凭空创建根 layer。

根 layer 只能通过两条路建：

1. `ASurfaceControl_createFromWindow(ANativeWindow* parent, ...)` —— 需要一个已存在的 `ANativeWindow`（即一个 Activity 的 window / SurfaceView），**我们没有**
2. `SurfaceComposerClient::createSurface()` —— platform 私有 API，在 `libgui` 里，**NDK 不提供头文件**

## 三、结论

| 轮次 | 判据 | 结论 |
|---|---|---|
| R198 | 显示一个纯色窗口 | **不成立**——需要根 layer，两条路都缺前置 |
| R199 | 显示文本 | **不成立**——依赖 R198 |
| R200 | 点击触发回调 | **不成立**——依赖窗口 + Dispatcher（R197）|
| R211 | WindowManager 可见 | **不成立**——需要真 WMS |
| R212 | 点击被 Activity 收到 | **不成立**——依赖 R197 + R211 |

## 四、为什么不继续做

`SurfaceComposerClient` 那条路需要：

- AOSP `frameworks/native` 全套头文件（几十 MB，且要匹配本机 SDK 版本）
- 链接 `libgui/libui/libbinder/libutils` 的私有符号（版本 ABI 无保证）
- 结果只能是 **su 域**能建 layer，**App 域仍然不行**（上面已实测 screencap 都失败）

它的价值只在「证明 root 域能做到什么」，与 R186 已定的**路线 B（无 root 单应用虚拟化）**无关。

## 五、与 M6 线（R190–R214）的关系

M6 已经用 **EGL + GLES 离屏渲染**证明过图形能力（真机 Adreno 840 / 模拟器 swiftshader 都能跑，30 帧序列 MP4 也产出过）。

**离屏渲染 ≠ 上屏**。离屏是「画进 buffer」，上屏是「buffer 被合成器显示」。

这两件事的边界在 `SurfaceComposerClient`，而它需要 platform 权限 + 已存在的 window。

## 六、可复用的结论

1. **App 域读屏都不行**（`screencap` 失败），更不可能建 layer
2. **su 域读屏可以**，但建根 layer 仍需 platform 私有 API + 一个已存在的 window
3. **NDK 公开的 `ASurfaceControl` 只能在已有 surface 下挂子 surface**，不是建根 layer 的手段
4. 上屏判据（R198/R199/R200/R211/R212）在**路线 B 下永不可达**，应一次性标 deferred 并在交付文档里写清

## 文件

- `harness/winshow/sctest.c`（ASurfaceControl 公开 API 探针，实测 `nullptr passed as parent argument`）
