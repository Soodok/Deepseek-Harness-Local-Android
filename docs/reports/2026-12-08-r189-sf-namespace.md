# R189：SurfaceFlinger 第 3 轮 —— 卡在 linker 命名空间，与 R146–R148 同类

日期：2026-12-08　设备：emulator-5570　判据：推进 / 定性

## 一、决定性输出

用 `linker64 --list` 直接对 `surfaceflinger` 跑（同一套挂载）：

```
a_rc=1
linker: library "libselinux.so" (…) needed or dlopened by "/system/lib64/libvintf.so…"
  is not accessible for the namespace: [name="(default)",
    ld_library_paths="",
    default_library_paths="/system/lib64",
    permitted_paths="/system/lib64/drm:/system/lib64/extractors:/system/lib64/hw
      :/system_ext/lib64:/system/framework:/system/app:/system/priv-app
      :… /apex/com.android.runtime/lib64/bionic:/system/lib64/bootstrap"]
CANNOT LINK EXECUTABLE "/system/bin/linker64":
  library "libselinux.so" … is not accessible for the namespace "(default)"
```

## 二、这条错误说明什么

`libselinux.so` **就在 `/system/lib64/libselinux.so`**（R188 已 `ls` 确认过），
而 `permitted_paths` 里**明确包含** `/system/lib64`。

但 linker 仍然说「not accessible」。

关键在 `needed or dlopened by` 后面那个库：`libvintf.so` 及其依赖链。
它属于 **VNDK / vendor 命名空间**，而 `libselinux.so` **不在那个命名空间的 permitted_paths 里**。

**这不是文件缺失，也不是路径缺失，而是命名空间的可见性边界。**

## 三、和 R146–R148 是同一类问题

| 轮次 | 现象 | 层级 |
|---|---|---|
| R146–R148 | `libdl_android.so is not accessible for the namespace "clns-1"` | ART nativeloader |
| R189 | `libselinux.so is not accessible for the namespace "(default)"` | **普通 linker**（surfaceflinger）|

两者机制同类：**命名空间配置规定了「谁能看见谁」，跨命名空间的 DT_NEEDED 解析被拒。**

差别只在触发者：一个是 ART 的 `System.loadLibrary`，一个是普通二进制的 DT_NEEDED。

## 四、为什么加挂载全无效（现在解释得通了）

R188 的五组对照（+vendor、+apex、+system_ext、+linkerconfig）**缺失数恒为 43**。

因为问题不在「文件在不在容器里」，而在「linker 的命名空间声明允许不允许」。
**挂载改变的是文件系统视图，改变不了已经编译进 `ld.config.txt` 的命名空间规则。**

## 五、这条墙的性质与可解性

| 维度 | 判断 |
|---|---|
| 文件存在 | ✅ |
| 挂载充分 | ✅（无关）|
| linker 能在容器工作 | ✅（`--list` 对 toybox 成功）|
| linkerconfig 被读 | ✅（警告消失）|
| **命名空间可见性** | ❌ **不可解（非 root）** |

要改命名空间规则，只能：

1. 改 `/linkerconfig/ld.config.txt`（系统分区只读，需 root）；
2. 或让 surfaceflinger 用**非隔离**的命名空间启动（需要改 linker 行为）。

两者都超出「普通 App 免 root」。

## 六、对 M6 的意义

M6 整条线（R187–R214：SurfaceFlinger、gralloc、EGL、InputFlinger、窗口上屏）
**依赖 SurfaceFlinger 能启动**，而 SurfaceFlinger 依赖命名空间配置。

所以 **M6 在非 root 下不可达**，与 R186 的决策一致（M6 标 deferred）。

## 七、可替代路径（不是放弃，是换实现层）

R187 文档里记过一条实测数据（来自更早的轮次）：

| 渲染方式 | 每帧耗时 |
|---|---|
| musl 侧 llvmpipe 软渲染 | 30.5 ms |
| bionic 侧 Adreno 840 | 1.76 ms（17.4×）|

**musl 侧软渲染能跑**，只是慢。若不追求帧率，纯软件路径**可以出图**——
这属于 R193/R194 的范围，且不需要 SurfaceFlinger。

## 八、本轮结论

```
R189：SurfaceFlinger 卡在 linker 命名空间可见性（非 root 不可解）
M6 整线因此 deferred（与 R186 一致）
可替代：musl 侧软渲染（30.5ms/帧），走 R193/R194
```

## 九、设备状态

```
sys.boot_completed = 1
service check activity = found
```