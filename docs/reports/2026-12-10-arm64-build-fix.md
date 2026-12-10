# arm64 从来没编译过：SYS_* 未声明，修好后真机 R247 13/13 全绿

日期：2026-12-10　设备：192.168.101.21:9000（PLZ110 / arm64-v8a / SDK 36 / uid 2000 非 root）

## 缘起

真机今天恢复在线（此前记录为持续离线），准备给它跑 R247 门禁时发现 `build/` 里**根本没有 arm64 产物**：

```
BOOTSTRAP_FAIL: loader 未构建：../dsh-linux-runtime/build/libdsh_alpine-arm64.so
```

手动编译，8 个错误：

```
src/dsh_alpine.c:636:  error: use of undeclared identifier 'SYS_dup2'
src/dsh_alpine.c:2877: error: use of undeclared identifier 'SYS_unlink'
src/dsh_alpine.c:2877: error: use of undeclared identifier 'SYS_rename'
src/dsh_alpine.c:2878: error: use of undeclared identifier 'SYS_mkdir'
src/dsh_alpine.c:2879: error: use of undeclared identifier 'SYS_rmdir'
src/dsh_alpine.c:2879: error: use of undeclared identifier 'SYS_link'
src/dsh_alpine.c:2880: error: use of undeclared identifier 'SYS_symlink'
src/dsh_alpine.c:2880: error: use of undeclared identifier 'SYS_mknod'
```

## 原因：aarch64 通用 ABI 没有这批老式系统调用

x86_64 为了兼容保留了 `unlink/rename/mkdir/rmdir/link/symlink/mknod/dup2` 这些老编号；
aarch64 从诞生起就只有 `*at` 形态与 `dup3`。代码里已有先例（`SYS_dup2`/`SYS_pipe` 的翻译分支都套了 `#if defined(DSH_ARCH_X86_64)`），但两处漏了。

## 两处修法

### 1) `cp_place_fds()`：dup2 → dup3

```c
#ifdef SYS_dup2
    long r = raw6(SYS_dup2 /*dup2*/, got[i], target, 0, 0, 0, 0);
#else
    /* aarch64 没有 dup2；此处保证 got[i] != target，
       dup3(old,new,0) 与 dup2 等价（不设 O_CLOEXEC）。 */
    long r = raw6(SYS_dup3, got[i], target, 0, 0, 0, 0);
#endif
```

### 2) `cache_drop()` 判据：老式编号只在 x86_64 参与比较

```c
if (nr == SYS_unlinkat || nr == SYS_renameat || nr == SYS_renameat2 || nr == SYS_mkdirat ||
    nr == SYS_linkat || nr == SYS_symlinkat || nr == SYS_mknodat
#if defined(DSH_ARCH_X86_64)
    || nr == SYS_unlink || nr == SYS_rename || nr == SYS_mkdir || nr == SYS_rmdir ||
    nr == SYS_link || nr == SYS_symlink || nr == SYS_mknod
#endif
   ) { cache_drop(); }
```

## 双架构产物

| 架构 | 大小 | Entry |
|---|---|---|
| x86_64 | 69920 | `0x2000029EC0` |
| aarch64 | **52864** | `0x20000270AC` |

（arm64 小 17KB，合理：少了 x86_64 那批翻译分支。）

## 验证

### x86_64 未退化

```
R230    PASS=5 FAIL=0 TOTAL=5
M2_DEMO PASS=5 FAIL=0
```

### 真机（arm64 / 非 root / uid 2000）

```sh
SERIAL=192.168.101.21:9000 ABI=arm64 bash scripts/bootstrap_device.sh   # BOOTSTRAP_RESULT=PASS
adb -s 192.168.101.21:9000 shell "sh /data/local/tmp/r247_m7_nk.sh"
```

```
R247 PASS=13 FAIL=0 TOTAL=13
PERF attach     t=29ms  rss=169720KB
BIND returned OK t=271ms rss=183156KB
PERF app_ready  t=431ms rss=224112KB
APP_STATE initialApplication=android.app.Application@2ffd4f
MYAPP_CTOR → MYAPP_ON_CREATE pkg=com.android.dreams.basic
fatal_signals=0
```

## 意义

1. **arm64 是真机的唯一架构**。在此之前「今天修的 loader 缺陷」在真机上根本无法生效——不是没修好，是编译不出来。
2. R247 的 13 项（含自造 Application 的 ctor/onCreate、App Context 资源解析）在新 loader 上依然是全绿，**说明改动没有破坏 M7 路径**。
3. 这也解释了此前 `build/` 只有 x86_64 产物的原因：不是「没编」，是「编不过」。

## 遗留（已在同一轮解决）

`scripts/bootstrap_device.sh` 的「门禁脚本」段原来只推 5 个脚本，不含 `r247_m7_nk.sh`，真机上要手动 push。

已把它加进清单：

```sh
for s in r171_m5_matrix.sh r203_m6_matrix.sh deliverable_gate.sh ss_diag.sh r8_fdpass_gate.sh r247_m7_nk.sh; do
```

真机重跑 bootstrap 后输出 `OK r247_m7_nk.sh`，内容一致：

```
本地 77e43385cc88acaaa722fbab51b8fdd7
真机 77e43385cc88acaaa722fbab51b8fdd7
```

注意：`adb push` 会保留源文件 mtime，所以设备上显示 12-09 不代表没更新 —— **判新鲜度要看哈希，不看时间**。
