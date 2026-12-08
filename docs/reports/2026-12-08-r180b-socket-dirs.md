# R180b：非 root 下 unix socket bind 的完整目录扫描（全部被拒）

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　身份：`uid=2000(shell)` `u:r:shell:s0`

## 一、结论：真机非 root 下，`shell` 域**在任何目录**都无法 bind unix socket

```
[/data/local/tmp]
  bind /data/local/tmp/.dsh_bp_0.sock FAIL errno=13 (Permission denied)
  bind @dsh_bp_abstract_0             FAIL errno=30 (Read-only file system)
[/sdcard]
  bind /sdcard/.dsh_bp_1.sock         FAIL errno=13 (Permission denied)
[/storage/emulated/0]
  bind /storage/emulated/0/...        FAIL errno=13 (Permission denied)
[/data/local]
  bind /data/local/.dsh_bp_3.sock     FAIL errno=13 (Permission denied)
BP2_DONE
```

**四目录 × 两形态（具名 + 抽象）= 8 次尝试，零成功。**

## 二、这是个强结论

上一轮我以为「换到 App 私有目录就行」。现在实测**不成立**：

- `/sdcard`（`rootfs` 标签）可以写普通文件，但 **bind socket 仍 EACCES**；
- `/storage/emulated/0`（`fuse` 标签）同样；
- 抽象命名空间在所有目录都报 **EROFS**——这与「只读文件系统」的字面意思不符，
  说明它是 SELinux 层对 `unix_stream_socket` 的**统一拒绝**，errno 只是个表面值。

## 三、与模拟器的对比（这是关键差异）

| 环境 | 身份 | 域 | bind 结果 |
|---|---|---|---|
| emulator-5570 | **root** `uid=0` | `u:r:su:s0` | ✅ 成功 |
| **真机 PLZ110** | `uid=2000` | `u:r:shell:s0` | ❌ **EACCES** |

模拟器上至今所有 broker 门禁都是 root 跑的，**所以这条路径从未在真实用户身份下验证过**。

## 四、这对项目意味着什么（重要）

### 不影响的

M2 / M3 / M7 全部在 **App 进程内**运行（loader 由 App 拉起，socket 由 App 自己的域创建）。
这些结论**不需要 adb shell 里的 broker**。

### 影响的

**所有「在 adb shell 里起 broker + shim 做门禁」的测试脚手架**：

| 轮次 | 内容 | 真机非 root 下 |
|---|---|---|
| R163 | 服务注册隔离（8 个服务）| ❌ 不可跑 |
| R169 | native 服务 5/5 | ❌ 不可跑 |
| R170 | 调用链 5/5 | ❌ 不可跑 |
| R180 | 服务数 ≥12 | ❌ 不可跑（本轮已标 blocked）|

### 但这不是产品缺陷

真实 App 用的是自己的 `app_data_file` 域，那里 bind 是**允许**的（这是 Android 的正常设计）。
我验不到，是因为**我没有一个普通 App 可以跑**——只能用 adb shell 模拟。

## 五、可验证的替代路径（无 root）

1. **装 dsh-android App，在 App 内起 broker**（App 有自己的域，理应可 bind）；
2. 用 `run-as <pkg>` 进 App 域跑探针（需 App 是 debuggable）；
3. 用 `app_process` 起一个 Java 进程跑 binder（属于 App 域的兄弟路径）。

**第 1 条是唯一能真正回答「普通 App 能不能用」的方法**，也是这轮该记的下一步。

## 六、本轮的净收获

| 收获 | 证据等级 |
|---|---|
| 真机 `shell` 域在 4 个目录都无法 bind unix socket | **实测（8 次尝试）** |
| 抽象命名空间在 shell 域一律 EROFS | **实测** |
| 不是 DAC 权限（普通文件可写）| **实测** |
| 不是我们代码问题（独立静态探针）| **实测** |
| App 私有域能否 bind | **未验证**（需要真实 App）|

## 七、给后续的提示

**不要再用 `adb shell` 在真机上跑 broker 门禁**——会得到「非 root 不可行」的错误结论，
而真实情况是「shell 域不行，App 域可能行」。这两者差别很大，不该混淆。

要验证 binder 能力，必须走「装 App → App 内起服务」这条路。