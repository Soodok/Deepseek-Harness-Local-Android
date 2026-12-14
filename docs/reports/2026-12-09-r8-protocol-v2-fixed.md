# R8 第三步：协议 v2 让 fd 装到正确号上（映射打通）

日期：2026-12-09　设备：模拟器 emulator-5570（x86_64 / SDK 34 / uid 2000）

## 一、这轮把「装错号」修掉了

上一轮的诊断是：

```
CLEANER_GOT fd=5 want=23     ← 收到 5，却要装到 23
```

这轮改成**显式长度头部 + WANTFD 段**之后：

```
CLEANER_MSG n=2104 msgwant=1
CLEANER_GOT fd=5 want=5      ← ★ 目标号对了
CLEANER_AFTER fd=5 getfd=0   ← fd 有效
CLEANER_FDS got=1 placed=1

SOCKPROBE_ENVLINE ANDROID_SOCKET_adbd=23 fdc=-1      ← 环境里别人的，正确忽略
SOCKPROBE_ENVLINE ANDROID_SOCKET_dshprobe=5 fdc=0    ← 我们的，有效
SOCKPROBE_PROCFDS . .. 0 1 2 3 4 5 14
SOCKPROBE_FDVALID rc=0
SOCKPROBE_LISTEN acceptconn=1     ← ★ 真的是监听 socket
SOCKPROBE_TYPE type=1             ← SOCK_STREAM
SOCKPROBE_RESULT ok
```

## 二、协议 v2 长什么样

```
字节 0..1 : magic 'D','A'
字节 2    : version = 2
字节 3    : flags（保留 0）
字节 4..7 : payload_len（小端）
payload   : path\0argv[1..]\0\0ENV[1..]\0\0WANTFD=<n>[,<n>..]\0\0
```

### 2.1 为什么旧协议不行

旧协议靠「末尾连续两个 NUL」判断消息完整。这个自描述方式有 2 个死穴：

| 死穴 | 后果 |
|---|---|
| 无法安全追加新段 | 追加的段落在第二个 NUL 之后，接收侧认为已完整就不再读，剩下的字节留在 socket → 下次 `recvmsg` 拿空 → **卡死** |
| 容量边界不可判 | 消息恰好截断在 NUL 上时，无法区分「完整」与「缺了后半」 |

头部给了确定长度，接收侧先读 8 字节就知道要读多少，一次读满即可。

### 2.2 WANTFD 段解决什么

发送侧扫**请求方** env 得到目标号，把它写进 `WANTFD=5`；接收侧照抄。
**不再让两侧各自扫 env** —— cleaner 看到的是它自己的 env（含 `ANDROID_SOCKET_adbd=23` 这种别人的条目），
让它推断必然出错。

## 三、实测（三连）

```
--- run 1 ---                     --- run 2 ---                     --- run 3 ---
CLEANER_GOT fd=5 want=5           CLEANER_GOT fd=5 want=5           CLEANER_GOT fd=5 want=5
SOCKPROBE_FDVALID rc=0            SOCKPROBE_FDVALID rc=0            SOCKPROBE_FDVALID rc=0
SOCKPROBE_LISTEN acceptconn=1     SOCKPROBE_LISTEN acceptconn=1     SOCKPROBE_LISTEN acceptconn=1
SOCKPROBE_TYPE type=1             SOCKPROBE_TYPE type=1             SOCKPROBE_TYPE type=1
SOCKPROBE_RESULT ok               SOCKPROBE_RESULT ok               SOCKPROBE_RESULT ok
```

**三连全绿。**

## 四、回归：普通 bionic 程序仍然正常

```
$ libld5.so ... /tmp/initsock4 /bin/busybox echo BIONIC_V2_OK
RC=0
STUB ANDROID_SOCKET_dshprobe=5 path=/tmp/dshprobe.sock
BIONIC_V2_OK
```

musl 路径：`MUSL_OK`。

## 五、还没到的最后一步

三 socket 桩（`initsock3`，fd 5/6/7）跑 tombstoned 时报：

```
CLEANER_SEND_FDS n=3
BIONIC: cleaner_exec FAILexecv: No such file or directory
```

即 **fd 传递这一段过了**（`SEND_FDS n=3`），失败在 cleaner 之后 exec `/system/bin/tombstoned` 那一步。
而 `run-as ... ls /system/bin/tombstoned` 本身就是 `Permission denied` —— **R85 同类 MAC 拦截**，与本轮改动无关。

## 六、这轮的方法学

| # | 收获 |
|---|---|
| 1 | **上一轮的假绿是因为判据只看了「某个号出现」**。这轮改成断「`GOT fd=X want=Y` 里 X==Y」，一次就抓到 |
| 2 | **协议要留显式的长度字段**。自描述（靠 NUL 分割）看起来优雅，但没法安全扩展；改成固定头部后追加段变成零风险 |
| 3 | **设备上有旧进程占着二进制时会 `Text file busy`**，`cp` 静默失败、后续跑的还是旧版本 —— 差点又判成「改了没用」。用**新文件名**（`libld5.so`）绕开，比反复 `pkill` 可靠 |
| 4 | **git 在本仓库反复报 `.git/objects/...: Permission denied`**，但目录可写、`touch` 成功。试过 chmod、gc、重试多次都不稳定；最后**单文件提交**（一次只提交一个路径）反而成功了。记录在此 |

## 七、R8 的当前状态

| 判据 | 状态 |
|---|---|
| fd 跨 cleaner 边界送达 | ✅ |
| fd 装到调用方指定号 | ✅ **本轮修复** |
| fd 在 exec 后仍可用（CLOEXEC 已清）| ✅ `fdc=0` 且 `acceptconn=1` |
| tombstoned 端到端 | ❌ 受阻于 R85 同类 MAC 拦截（`/system/bin/tombstoned` 读不到）|

**协议层的能力已经全部打通，剩下的纯粹是执行域权限问题。**
## 八、产物

| 项 | 提交 |
|---|---|
| 源码（协议 v2）| runtime `2957a90` |
| x86_64 产物 | runtime `0921200` |
| 探针 `sockprobe.c`（带环境与 fd 诊断）| 本轮新增 |