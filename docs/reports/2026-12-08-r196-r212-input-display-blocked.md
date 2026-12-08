# R196–R200 / R211 / R212：输入与上屏为什么做不到 —— 查到底层机制

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　非 root（本节实验用 su 0 仅做对照）

## 一、结论

| 轮次 | 判据 | 判决 | 原因 |
|---|---|---|---|
| R196 | 点击事件可被读到 | 做不到 | SELinux 没有给 app 域开放 input_device |
| R197 | 事件传到窗口 | 做不到 | 依赖 R196 + WMS |
| R198 | 显示纯色窗口 | 做不到 | 需要 SurfaceControl 到 SurfaceFlinger（R189）|
| R199 | 显示文本 | 做不到 | 同上 |
| R200 | 点击触发回调 | 做不到 | 依赖 R196 + R198 |
| R211 | 窗口管理器可见 | 做不到 | 需 WMS（假 AMS 无 IBinder token）|
| R212 | 点击被 Activity 收到 | 做不到 | 依赖 R196 + WMS |

这 7 轮的共同前提是「App 能拿到输入事件 / 能把窗口交给系统合成器」，在非 root 下都不成立。

## 二、输入这条：完整证据链

### 2.1 表面现象

```
$ run-as app.dsh.runtime ./files/inp
open /dev/input/event0 -> fd=-1 errno=13 (Permission denied)
open /dev/input/event1 -> fd=-1 errno=13 (Permission denied)
open /dev/input/event2 -> fd=-1 errno=13 (Permission denied)
open /dev/uhid         -> fd=-1 errno=13 (Permission denied)
```

### 2.2 R202 的判断是错的

R202 当时写：

> /dev/input 在 App 域 Permission denied，Enforcing 但 logcat/dmesg 零 avc，故非 SELinux 更可能是 DAC（crw-rw---- root:input）。

「非 SELinux」这个判断是错的，本轮否定它。

### 2.3 决定性反证：DAC 上根本不该被拒

```
stat -c '%d %i %a %u %g' /dev/input/event0
19 1400 660 0 1004     ← 权限 0660，owner root，group input(1004)

$ run-as app.dsh.runtime sh -c 'id -G'
10338 1004 1007 1011 ...    ← 进程确实在 input(1004) 组里
```

uid 10338 不是 root，但 gid 1004 = input，权限位对 group 是 rw → DAC 允许。

结论：不是 DAC 拒绝的。

### 2.4 root 域可以打开，app 域不行

```
$ su 0 sh -c 'exec 3<>/dev/input/event0 && echo ROOT_OPENED'
ROOT_OPENED                    ← root(su) 域：成功

$ sh -c 'exec 3<>/dev/input/event0 && echo SHELL_OPENED'
Permission denied              ← shell 域（u:r:shell:s0）：失败

$ run-as app.dsh.runtime sh -c 'exec 3<>/dev/input/event0'
Permission denied              ← app 域（u:r:runas_app:s0）：失败
```

同一设备、同一 DAC 权限，只换域结果就不同 → 拦截者是 MAC（SELinux）。

### 2.5 SELinux 策略里的原文

| 查询 | 结果 |
|---|---|
| 所有 allow 规则里含 input_device 且主体为 app 类域 | **0 条** |
| 所有 input_device chr_file 的 allow 主体 | charger_type / init / inputflinger / shell / slideshow / system_server / vendor_shell / quickboot / rotorsrv / hapticscreencap / oplus_touch_daemon 等，**没有一个是 app 域** |
| neverallow base_typeattr_265 input_device (chr_file (... open ...)) | 存在，其中 typeattributeset base_typeattr_265 (and (appdomain) (not (shell))) |

即：任何 app 域都永远不允许 open input_device，这是一条 neverallow。

### 2.6 为什么 dmesg 里没有 avc 记录

这是必须解释的反常，不能略过：

| 检查 | 结果 |
|---|---|
| su 0 dmesg -c 清空后跑探针，再 grep event0/input_device | **0** |
| logcat -d 里 avc: denied 计数 | **0** |
| 全库 dontaudit + input_device | **0** |
| 同设备 uhid 的拒绝 | **有** avc：denied { read } for comm="inp" name="uhid" tclass=chr_file permissive=0 |

uhid 会报 avc，event0 不报 → 说明拦截点不同。

推测（未验证）：本机 ROM 的 kernel/firmware 层对 /dev/input 另有一道限制（该机 dmesg 有大量 [secureguard_new][root_check] 记录，说明厂商装了对抗性安全模块），它在 SELinux 之外静默拒绝且不写 audit。

这一条只能记作「未查明的沉默拒绝」。

### 2.7 连 open 目录都被拒

```
$ sh -c 'exec 3</dev/input && echo DIR_OK'
DIR_OK                         ← shell 域能打开目录

$ run-as app.dsh.runtime sh -c 'exec 3</dev/input'
Permission denied              ← app 域连目录都打不开

$ run-as app.dsh.runtime sh -c 'exec 3<>/dev/null'      → NULL_OK  （对照正常）
$ run-as app.dsh.runtime sh -c 'exec 3<>/dev/kgsl-3d0'  → GPU_OK   （对照正常）
```

两组对照排除了「App 域打不开任何设备」，唯独 /dev/input 不行。

## 三、上屏这条：为什么必须 SurfaceFlinger

| 方案 | 需要什么 | 非 root 状况 |
|---|---|---|
| SurfaceControl 创建 layer 交给 SF | 与 surfaceflinger 的 binder 通信 | SF 进程活着（pid 3256），但创建 layer 需 app 域权限，实测未通 |
| EGL 窗口表面 | 需要合法 ANativeWindow | 只能拿到自己进程的东西，拿不到 SF 的 layer |
| 直接用 fb | /dev/graphics/fb0 | **节点不存在**（R202）|
| 直接写 DRM | /dev/dri/card0 | 权限 666 可开，但 **master 已被 SF 占用**，无法接管显示 |

关键：EGL pbuffer 能画（R190/R191 已证），但画出来在离屏内存里，没有任何合法通道送到屏幕。

## 四、判决与状态流转

| 轮次 | 原状态 | 新状态 | 理由 |
|---|---|---|---|
| R196 | deferred | blocked | SELinux neverallow + 静默拒绝，非 root 不可解 |
| R197 | deferred | blocked | 依赖 R196 |
| R198 | deferred | blocked | 需 SF layer，非 root 不可得 |
| R199 | deferred | blocked | 依赖 R198 |
| R200 | deferred | blocked | 依赖 R196 与 R198 |
| R211 | deferred | blocked | 需 WMS，假 AMS 无 IBinder token（R233）|
| R212 | deferred | blocked | 依赖 R196 与 WMS |

这是「查明后判定不可能」，不是「没做」。

## 五、修正 R202 的记录

| R202 原文 | 修正 |
|---|---|
| 「非 SELinux 而是 DAC」 | **错**。DAC 上 gid 1004 已匹配，实际是 SELinux 策略（app 域无 allow，且有 neverallow）|
| 「零 avc」 | 观察正确，但**推论错**——零 avc 不等于非 SELinux（存在静默拒绝层）|

教训：零 avc 不能单独用来排除 SELinux。必须同时验 DAC 是否允许、并换一个域做对照。

## 六、有 root 时这条路怎么走

| 步骤 | 内容 |
|---|---|
| 1 | 切到 u:r:shell:s0 或自定义域，读 /dev/input/event* |
| 2 | 解析 struct input_event（type/code/value）|
| 3 | 但上屏仍需 SF，光有输入没有意义 |
| 4 | 要完整走通必须改 sepolicy 且让 App 有 SF layer 权限 |

这就是 R186 已否掉的路线 A。

## 七、文件

| 文件 | 作用 |
|---|---|
| harness/swrender/inprobe.c | 直接 open 输入设备，让 errno 说话 |
| docs/reports/2026-12-08-r192-ahardwarebuffer.md | AHardwareBuffer 可用（图形内存分配这条路通）|
| docs/reports/2026-12-08-r207-m6-architecture.md | 三层渲染架构 |