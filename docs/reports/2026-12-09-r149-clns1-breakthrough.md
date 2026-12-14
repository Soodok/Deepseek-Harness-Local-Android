# R149–R152：clns-1 墙被「改 linkerconfig」推进（阶段性达成）

日期：2026-12-09　设备：emulator-5570（x86_64 / Android 14 / su 域）

## 判据原文

R149–R152 的判据都不是「system_server 跑起来」，而是 **「启动进度推进」**。
所以本轮断言按「推进到哪一阶段」写，不按「跑通」写。

## 墙的准确形状

`clns-1` **不在 `/linkerconfig/ld.config.txt` 里**。它是 ART 的 `libnativeloader.so` 在运行时创建的类加载器命名空间：

```
strings /apex/com.android.art/lib64/libnativeloader.so | grep -E 'clns|product-clns'
→ product-clns / vendor-clns / clns
```

运行时日志给出它的实际配置：

```
D nativeloader: Configuring clns-1 for other apk . target_sdk_version=0, uses_libraries=ALL,
               library_path=/system/lib64:/system_ext/lib64,
               permitted_path=/data:/mnt/expand
```

**搜索路径只有 `/system/lib64` 与 `/system_ext/lib64`** —— 所有 apex 里的库都不可见。这就是那句 `library "libadb_pairing_server.so" not found: needed by /system/lib64/libandroid_servers.so in namespace clns-1` 的来源。

## 方法：逐层补齐 apex 路径

先扫三个入口库的全部 NEEDED，把**不在 `/system/lib64` 而在 apex 里**的挑出来：

| 入口库 | apex 依赖 |
|---|---|
| `libandroid_servers.so` | adbd: `libadb_pairing_server.so`、`libadb_pairing_connection.so`；art: `libnativehelper.so`；statsd: `libstatspull.so`、`libstatssocket.so` |
| `libandroid_runtime.so` | i18n: `libicu.so` |
| `libsqlite.so` | i18n: `libandroidicu.so` |

对应四个 apex 目录要在 `[system]` 段的 `namespace.default` 里加：

```
namespace.default.search.paths += /apex/com.android.adbd/${LIB}
namespace.default.search.paths += /apex/com.android.os.statsd/${LIB}
namespace.default.search.paths += /apex/com.android.i18n/${LIB}
namespace.default.search.paths += /apex/com.android.runtime/${LIB}/bionic
```

permitted 侧加 adbd / statsd / i18n / art（**permitted 必须给，否则报 `not accessible for the namespace`**——那是「找到了但不许用」，与 `not found` 是两种错误）。

### 两个必须记住的例外

1. **`art` 不能进 search**。加了 `/apex/com.android.art/${LIB}` 到 search 后，`JVM_NativeLoad` 直接 SIGSEGV（`libart.so` 与已加载的冲突）。art 只加 permitted。
2. **`runtime` 必须加 `${LIB}/bionic` 而不是 `${LIB}`**。`libdl_android.so` 在 `/apex/com.android.runtime/lib64/bionic/`，只在 `permitted` 里原本就有这一条、`search` 里没有。

## 结果

改完后 system_server 的进度：

| 指标 | 基线 | 改后 |
|---|---|---|
| `SystemServerTiming` 条数 | 6 | **85** |
| 最深阶段 | 无 | **`OnBootPhase_100`**（DisplayManagerService）|
| `UnsatisfiedLinkError` | 1 | **0** |

仍差一步：`app_process` 的 classpath 必须补 `/apex/com.android.art/javalib/service-art.jar`，否则：

```
NoClassDefFoundError: Failed resolution of: Lcom/android/server/art/ArtModuleServiceInitializer;
```

补上后进入 85 条阶段。下个卡点是 `DisplayManagerService.registerDisplayAdapterLocked`。

## 门禁

`scripts/probes/r149_clns1_gate.sh` 5 项，连续 3 次：

```
R149_GATE PASS=5 FAIL=0 TOTAL=5
DELIVERABLE_CLNS1=PASS
```

1. 基线必须报 UnsatisfiedLinkError（**证明墙存在**，负对照）
2. 改配置后 linker 仍可用（`toybox echo` 能起来）
3. Timing ≥ 40 条
4. 最深阶段 ≥ 100
5. 改后 UnsatisfiedLinkError 归零

脚本末尾自动 `cp` 回备份，配置可逆。

## ★ 我造成的一次系统崩溃

第一版一次性写了 8 条 apex 路径（含 art search）进全局 `/linkerconfig/ld.config.txt`，**模拟器整个挂了**——adb 掉线、qemu 进程消失。

恢复：重启 `dsh34 -port 5570` → 用备份 `cat` 回写 → 验证 `boot_completed=1`、576 服务、288 个注册服务、`md5 8408fd34…` 与基线一致、系统 `tombstoned` pid 236 仍存活。

**新增安全协议（此后每次改 linker 配置都遵守）**：

1. 先备份到 `/data/local/tmp/ld.config.safe.bak`
2. 单条改动（或同组最小集合），不一次写多条
3. 改完**立即**用新进程验证 linker 仍可用（`/system/bin/toybox echo`）
4. 失败立刻 `cp` 回备份

## 边界

- 前提是 **root / su 域可写 `/linkerconfig`**。普通消费者设备不可写 → 这条路仍是「有 root 才能用」的上限探索，**不改变 R186 路线 B 的交付边界**。
- 配置改动是**全局**的：影响设备上所有进程的 linker 行为，不是只影响我们的进程。
- R149–R152 记为**阶段性达成**（判据原文「启动进度推进」确实达成），不等于 system_server 可跑。

## 文件

- 门禁 `scripts/probes/r149_clns1_gate.sh`
- 备份 `/data/local/tmp/ld.config.safe.bak`（设备侧）
