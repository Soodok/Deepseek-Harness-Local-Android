# R187：SurfaceFlinger 最小启动尝试（第 1 轮）—— 首个失败点已定位

日期：2026-12-08　设备：emulator-5570　判据：拿到首个失败点

## 一、结论

**首个失败点是动态库加载失败**，不是崩溃、不是权限、不是 SELinux。

```
Error loading shared library libpng.so: No such file or directory
  (needed by /system/bin/surfaceflinger)
Error loading shared library android.hardware.graphics.composer3-V2-ndk.so ...
总计 43 条缺失库
```

并且——**库缺失可以修**：这不是「非 root 无解」的墙，只是搜索路径问题。

## 二、走的弯路（必须记，否则后来人会重犯）

### 弯路 1：把 linker64 当 interp 传

我一开始这样跑：

```sh
$L -m /system:/system $R /system/bin/linker64 /system/bin/surfaceflinger
```

结果 **rc=139（SIGSEGV）**，日志 0 字节。我一度以为「linker64 路径回归了」
（因为 R54/R230 记录过这条路径可用），还专门重建了一次 loader（65640 → 66744 字节）。

**实际原因**：loader 的正确用法是**让 bionic 二进制直接当 guest**，
interp 仍给 musl 的 ld：

```sh
$L -m /system:/system $R /lib/ld-musl-x86_64.so.1 /system/bin/surfaceflinger
```

`src/dsh_alpine.c:1947` 里的 `guest_is_bionic()` 会读 ELF 的 `PT_INTERP`，
认出 `linker` 字样后**把路径原样交给内核**（`cleaner_exec`），由内核按 PT_INTERP 自己调 linker64。
把 linker64 塞进 interp 位置会让 loader 按普通 guest 去装载它，必然崩。

### 弯路 2：只看 stdout

`rc=139` + `bytes=0` 让我以为是 loader 挂了。改对用法后立刻拿到 805 行日志。

## 三、正确用法下的完整输出（节选）

```
b_rc=127 lines=805
Error loading shared library libpng.so    (needed by surfaceflinger)
Error loading shared library libz.so
Error loading shared library android.hardware.graphics.composer3-V2-ndk.so
... 共 43 条
Error relocating /system/bin/surfaceflinger: _ZNSt3__115recursive_mutex4lockEv: symbol not found
Error relocating /system/bin/surfaceflinger: strcmp16: symbol not found
```

**两类错误**：

| 类型 | 含义 | 能否修 |
|---|---|---|
| `Error loading shared library` | 库文件找不到 | ✅ 补搜索路径 / 挂载 |
| `Error relocating … symbol not found` | 找到库但符号缺 | ⚠ 需正确的库版本 |

## 四、LD_LIBRARY_PATH 无效（重要）

我试过 `export LD_LIBRARY_PATH=/system/lib64:/system_ext/lib64`：

```
a_rc=127  toybox 也应声倒下（libcrypto/libz/liblog 都找不到）
MISSING_COUNT=43  surfaceflinger 一条没少
```

**原因**（R230 已记录过的同类现象）：loader 的 bionic 直通路径下，
环境变量对 bionic 的 linker64 不生效——它走 `cleaner_exec` 由内核直接 exec，
不经过我们的环境注入。这一点与 R230 的「LD_LIBRARY_PATH 会顶掉默认命名空间」是**不同**的坑，
但结论一样：**不能靠这个变量**。

## 五、缺的库在哪（下一步要挂的目录）

| 库 | 实际位置 |
|---|---|
| `libpng.so` / `libz.so` | `/system/lib64`（应该能找到，说明路径未生效）|
| `android.hardware.graphics.composer*.so` | `/vendor/lib64` / `/vendor/lib64/hw` |
| `android.hardware.common-V2-ndk.so` | `/system/lib64` 或 apex |

**待验证**：把 `/vendor`、`/apex` 一并挂上后，这两类错误各减少多少。

## 六、装载器回归验证

换新 loader（66744 字节、Entry 0x2000029710）后跑既有门禁：

```
M2_DEMO PASS=5 FAIL=0
MATRIX PASS=43 FAIL=0 TOTAL=43
```

**没有回退**，可以放心用这个 loader 继续。

## 七、这一轮净收获

| 收获 | 证据等级 |
|---|---|
| surfaceflinger 首个失败点是 43 个库缺失 | **实测** |
| `LD_LIBRARY_PATH` 对 bionic 直通无效 | **实测** |
| 正确用法是 bionic 二进制直接当 guest（不是把 linker64 当 interp）| **实测**（源码 + 现象）|
| 新 loader 不破坏容器功能 | **实测**（M2_DEMO + MATRIX）|

## 八、下一步

1. 挂 `/vendor:/vendor`、`/apex:/apex` 后再跑一次，看缺失数降到多少；
2. 若只剩 `symbol not found`，说明是库版本不匹配（真机 vs 模拟器的 surfaceflinger 二进制可能不配套）；
3. 挂全之后若仍缺库，转 R192（gralloc 桩）。