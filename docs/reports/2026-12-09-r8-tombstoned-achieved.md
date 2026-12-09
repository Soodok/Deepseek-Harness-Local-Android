# R8 达成：tombstoned 真的跑起来了（端到端 12 项三连绿）

日期：2026-12-09　设备：模拟器 emulator-5570（x86_64 / SDK 34 / **root 域**）

## 一、这条链终于走完了

```
桩建 4 个 socket（/dev/socket/tombstoned{,_crash,_intercept,_java_trace}）
  → loader 把 fd 经 SCM_RIGHTS 传给 cleaner（协议 v2）
    → cleaner 把它们 dup2 到请求方指定的号（5/6/7/8）
      → exec /system/bin/tombstoned
        → ★ logcat: tombstoned successfully initialized
          → State=S / wchan=do_sys_poll（持续存活）
```

**这是 R8 从「协议级不可解」到「端到端真跑起来」的完整跨越。**

## 二、最后两块拼图

### 2.1 socket 路径必须严格等于 `/dev/socket/<name>`

用对照组实验（`harness/m7/pathprobe.c`）确定：

| socket 位置 | `android_get_control_socket` |
|---|---|
| `/dev/socket/tpath` | ✅ **ret=4** |
| `/tmp/tpath2` | ❌ ret=-1，errno=0 |

**libcutils 会校验 fd 对应的 socket 路径。** 建在 `/tmp` 时返回 -1 且 `errno=0`（不收 errno），
所以报错文字是 `failed to get socket from init: Success` —— **那个 `Success` 是 errno=0，不是真成功**。

### 2.2 路径**不能带 `.sock` 后缀**

第一版桩写的是 `/dev/socket/tombstoned.sock`（带后缀），仍失败。
改成 `/dev/socket/tombstoned`（**严格等于 `name`**）才通过。

### 2.3 需要 **4 个** socket，不是 3 个

R87 当年只测出 3 个（`tombstoned` / `_crash` / `_intercept`），本轮实跑发现还有第 4 个：

```
F tombstoned: failed to get socket from init: No such file or directory   ← 少一个就 ENOENT
```

补上 `tombstoned_java_trace` 后：

```
I tombstoned: tombstoned successfully initialized
```

## 三、判据链（12 项，3 轮 × 4 项）

每轮四件事，缺一条就不算成：

| # | 断言 | 为什么不能省 |
|---|---|---|
| 1 | `tombstoned successfully initialized` | 初始化成功 |
| 2 | 4 个 socket 都建出来了 | 它自己要 listen |
| 3 | 进程存活且 `wchan` 非空 | **初始化成功也可能马上退出** |
| 4 | 无 `received fatal signal` | **负对照：只看 initialized 会假绿** |

```
TB_GATE PASS=12 FAIL=0 TOTAL=12
DELIVERABLE_TOMBSTONED=PASS        ×3
```

## 四、一个我自己造成的设备污染（重要教训）

第一版桩写了 `unlink(path)` —— **它把真系统的 `/dev/socket/tombstoned*` 删掉了**。
那些是 init 交给宿主 tombstoned（pid 236）的 socket。

发现后立刻：

1. 删掉我建的 6 个假 socket（含带 `.sock` 后缀的残留）；
2. 确认宿主 `tombstoned` 仍存活、`sys.boot_completed=1`；
3. **给桩加保护**：目标路径已存在就直接报错退出，绝不 `unlink`。

```c
if (access(path, F_OK) == 0) {
    fprintf(stderr, "STUB_REFUSE %s already exists\n", path);
    return -1;
}
```

**这类污染在真实用户设备上就是破坏系统服务。桩必须默认保守。**
## 五、root 域这个前提

整个端到端**必须在 root 域**：

| 需求 | 非 root 结果 |
|---|---|
| 写 `/dev/socket/` | EACCES |
| 读 `/system/bin/tombstoned` | **Permission denied**（R85 同类 MAC 拦截）|

所以这个门禁在 `PRECHECK` 里直接检查 `id -u == 0`，非 root 报 `PRECHECK_NEED_ROOT`。

**这不改变交付边界**：R186 已定的路线 B（无 root 单应用虚拟化）不变。
tombstoned 端到端属于「有 root 时的上限探索」，与 M7 的交付面互不影响。

## 六、R8 最终定性

| 层 | 状态 | 证据 |
|---|---|---|
| fd 跨 cleaner 边界送达 | ✅ | `CLEANER_GOT fd=5/6/7/8` |
| fd 装到指定号 | ✅ | 逐号 `want=N` 全对 |
| exec 后 fd 可用（CLOEXEC 已清）| ✅ | `getfd=0` ×4 |
| 服务内部 socket 校验通过 | ✅ | `android_get_control_socket` ret=5 |
| **tombstoned 端到端起来** | ✅ **本轮达成** | `successfully initialized` + 存活 + 无 fatal |
| 判据原文 `service check tombstoned → found` | ❌ 不成立 | R87 已证它不注册 servicemanager |

**R8 的实质目标（让真实系统服务在容器里起来）达成了，只是当初写的判据形式是错的。**
## 七、方法学

| # | 收获 |
|---|---|
| 1 | **`errno=0` 而返回 -1 是「失败但不收 errno」的典型**。别看到 `Success` 就当成功 |
| 2 | **路径校验类问题要用对照实验定位**（同一个函数，换路径位置，看结果差异），比读源码快 |
| 3 | **socket 路径必须与 `ANDROID_SOCKET_<name>` 严格对应**，多一个 `.sock` 后缀都不行 |
| 4 | **桩程序绝不能 unlink 已存在的系统文件**。这个疏忽直接破坏了宿主服务 |
| 5 | **「初始化成功」不等于「服务可用」**。判据要加「进程存活 + 无 fatal」两层 |