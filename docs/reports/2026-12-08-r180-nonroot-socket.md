# R180：真机非 root 下 broker socket 不可 bind —— 阻塞与定性

日期：2026-12-08　设备：**真机 192.168.101.21:9000**（PLZ110 / arm64 / SDK 36）
　身份：`uid=2000(shell)`　域：`u:r:shell:s0`　`ro.debuggable=0`　root 已撤销

## 一、这一轮的结论：R180 在真机非 root 下**不可达**

判据「自己 broker 里注册 ≥12 个服务」需要先能 **bind 一个 unix socket**。
实测在真机、非 root、`shell` 域下，**bind 被拒**。

## 二、证据链

### 2.1 broker 自己报的错

```
$ USBINDER_SOCK=/data/local/tmp/r180x/b.sock /data/local/tmp/broker
bind: Permission denied
```

### 2.2 用静态 C 探针排除「我们代码的问题」

`harness/bindprobe/bp.c`（NDK arm64 静态编译，不依赖 rootfs、不依赖 shim）：

```
bind /data/local/tmp/bpx/a.sock rc=-1 errno=13 (Permission denied)
bind /data/local/tmp/bpx/b.sock rc=-1 errno=13 (Permission denied)
bind abstract rc=-1 errno=30 (Read-only file system)
BINDPROBE_DONE
```

**三条路径全失败**：两处具名 socket 都是 EACCES，连抽象命名空间也返回 EROFS。

### 2.3 排除文件系统权限

```
$ echo hi > /data/local/tmp/r180w/w.txt   → WRITE_OK
$ ls -ld /data/local/tmp/bpx               → drwxrwxrwx 2 shell shell
```

**普通文件能写、目录 777**，所以不是 DAC 权限问题。

### 2.4 SELinux 侧

```
getenforce → Enforcing
cat /proc/self/attr/current → u:r:shell:s0
ls -Zd /data/local/tmp → u:object_r:shell_data_file:s0
```

`dmesg` 在 shell 域下**读不了**（`avc: denied { syslog_read }`），所以拿不到 bind 那次的确切 AVC 记录——
这正是 R179 记录过的「必须用 dmesg，但非 root 时 dmesg 本身被拒」的困境。

## 三、为什么模拟器能过、真机不能

| 环境 | 身份 | 结果 |
|---|---|---|
| 模拟器 emulator-5570 | **root**（`uid=0`）| bind 成功，broker 正常 |
| 真机 PLZ110 | **shell**（`uid=2000`）| bind **EACCES** |

模拟器上我一直是 root 跑的，所以这条路径**从未在非 root 下被验证过**。
root 撤销后立刻暴露。

## 四、这条阻塞的性质（重要区分）

**不是**「Android 不允许非 root 建 unix socket」——普通 App 在自己的私有目录里是允许的。
真正的原因是：

```
/data/local/tmp 的标签是 shell_data_file
shell 域对 shell_data_file 的 sock_file 没有 write 权限
```

也就是说，**问题出在「把 socket 放在 /data/local/tmp」这个位置选择上**，不是「非 root 就跑不了」。

## 五、下一步（不需要 root 的方向）

1. **换位置**：把 broker socket 放到 App 自己的私有目录（`/data/data/<pkg>/files/`）——
   那里的标签是 `app_data_file`，本 App 域可写。这需要把测试搬进一个真实的 App 进程里跑，
   而不是 `adb shell`。
2. **验证方式**：用 `run-as` 或直接在已安装的 dsh App 内起 broker，看 bind 是否成功；
3. 若 App 私有目录也失败，再考虑抽象命名空间（本轮显示 EROFS，需复核是真限制还是探针写错）。

## 六、本轮的净收获

| 收获 | 证据等级 |
|---|---|
| 真机非 root + `/data/local/tmp` 下 unix socket bind = EACCES | **实测（3 条路径）** |
| 不是文件系统权限（普通文件可写、目录 777）| **实测** |
| 不是我们的 broker 代码问题（独立 C 探针同样失败）| **实测** |
| 抽象命名空间返回 EROFS | **实测**（但语义待复核）|
| 确切 AVC 记录 | **未取得**（shell 域无 `syslog_read`）|
| App 私有目录是否可行 | **未验证** |

## 七、对既有结论的影响

这件事**不影响**已交付的 M2/M3/M7 结论——那些全部在 App 进程内运行（loader 由 App 拉起），
不需要在 `/data/local/tmp` 建 socket。

受影响的只有**测试脚手架**：R163/R169/R170/R180 这些「在 shell 里起 broker」的门禁，
在真机非 root 下跑不了；模拟器（root）上仍可跑。

## 八、设备状态

```
uid=2000(shell)  u:r:shell:s0  Enforcing  ro.debuggable=0  BOOT=1
```

本轮全程未使用 root，也未尝试提权。