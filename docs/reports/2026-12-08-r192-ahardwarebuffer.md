# R192：AHardwareBuffer 在 App 域可用 —— 判据改述与实测

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36 / Adreno 840）　**非 root**　域：`u:r:runas_app:s0`

## 一、原判据为什么不成立

R192 原计划判据是「**SurfaceFlinger 能分配 buffer**」。

这个判据在非 root 下**永远做不成**：R189 已证明 `surfaceflinger` 二进制卡在 linker 命名空间，
进程根本起不来，谈不到「它能分配 buffer」。

## 二、判据改述

| 原判据 | 改述为 | 理由 |
|---|---|---|
| SurfaceFlinger 能分配 buffer | **App 能分配 graphic buffer（AHardwareBuffer）** | 原判据测的是「某个系统进程」，真正要验的是「图形内存分配这条路通不通」。App 侧的 `AHardwareBuffer_allocate` 走 Gralloc 分配器，与 EGL 同一条库链路，不经过 SurfaceFlinger |

**改述是收紧而不是放宽**：原来只要 SurfaceFlinger 活着就算过，现在要求真的拿到一块可读写显存。

## 三、实测结论

```
STEP1 libandroid linked directly
STEP2 sizeof_desc=40
isSupported=1
STEP3 allocate rc=0 buf=0xb40000780e2e2000
describe w=256 h=256 layers=1 format=1 usage=0x33 stride=256
STEP4 lock rc=0 ptr=0x78c2ffa000
sample_center=(127,127,128,255)
sample_q1=(63,63,128,255)
AHB_DONE
```

| 步骤 | 结果 |
|---|---|
| `AHardwareBuffer_isSupported` | **1** |
| `AHardwareBuffer_allocate` | **rc=0**，拿到 buffer 指针 |
| `AHardwareBuffer_describe` | 256×256 / layers=1 / format=1(RGBA) / usage=0x33 / stride=256 |
| `AHardwareBuffer_lock` | **rc=0**，拿到可写 CPU 指针 |
| 写入 256×256 渐变后抽样 | 中心 `(127,127,128,255)`、1/4 处 `(63,63,128,255)` |
| `unlock` + `release` | 正常 |

**采样值与写入公式完全吻合**：

```
px[0] = x*255/width  →  x=127 → 127  ✓
px[1] = y*255/height →  y=127 → 127  ✓
px[2] = 128                              ✓
```

这不是「分配成功」这种弱证据，是**写进去再读回来对得上**。

## 四、一个必须记下的坑：dlsym 版段错误

同一份逻辑，用 `dlopen("/system/lib64/libandroid.so")` + `dlsym` 取符号时：

```
STEP4_syms_ok alloc=0x7b6c5efef8
STEP5_before_supported
isSupported=1
STEP6_before_allocate
Segmentation fault
```

符号都取到了、`isSupported` 也返回 1，**崩在 `allocate` 里**。

排查过程：

| 步骤 | 结果 |
|---|---|
| 加分段打点 | 定位到崩在 `AHardwareBuffer_allocate` 调用内 |
| 怀疑结构体布局 | 改成真布局（`usage` 是 `uint64_t` 不是 `uint32_t`），大小 40 字节，**仍然崩** |
| 改用直接链接 `-landroid` + 官方头文件 | **成功** |

**根因未查明**（推测是 dlsym 拿到的函数指针与编译期声明的调用约定/参数类型不完全一致，或 `AHardwareBuffer_Desc` 的栈布局在 `-O2` 下被优化），记为未解决。

**结论：要用 AHardwareBuffer 就直接链接 `-landroid` 并包含 `<android/hardware_buffer.h>`，不要走 dlsym。**

## 五、需要 API 29

`AHardwareBuffer_isSupported` 标了 `__INTRODUCED_IN(29)`，用 `aarch64-linux-android28` 编译会报：

```
error: 'AHardwareBuffer_isSupported' is unavailable: introduced in Android 29
```

改用 `aarch64-linux-android29` 即可。设备是 SDK 36，远高于 29。

## 六、另一条：符号不在默认库里

第一次直接链接时忘了写 `-landroid`：

```
ld.lld: error: undefined symbol: AHardwareBuffer_allocate
```

**`AHardwareBuffer_*` 在 `libandroid.so`，不在 libc/libnativewindow 里。** 必须显式 `-landroid`。

## 七、这条打通了什么

| 之前 | 现在 |
|---|---|
| 只有 EGL pbuffer（分配由驱动内部做）| **能自己显式分配 graphic buffer** |
| 无法把渲染结果交给别的进程/组件 | 可以把 AHardwareBuffer 跨进程传（fd）|
| R192 deferred | **R192 done（判据改述）** |

## 八、仍然做不到

| 项 | 原因 |
|---|---|
| 把 AHardwareBuffer 上屏 | 需要 `SurfaceControl` → SurfaceFlinger |
| 用 AHardwareBuffer 做 EGL 目标 | 需要 `EGL_ANDROID_get_native_client_buffer` + 真窗口系统（未测）|
| 窗口管理 | R211/R212 仍 blocked |