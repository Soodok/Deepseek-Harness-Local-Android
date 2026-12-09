# R8 第四步：三 fd 场景暴露 `char` 符号扩展 bug（协议 v2 的长度头部读错）

日期：2026-12-09　设备：模拟器 emulator-5570（x86_64 / SDK 34 / uid 2000）

## 一、症状

上一轮单 fd 场景全绿，这轮加了**三 fd 场景**后立刻红：

```
CLEANER_SEND_FDS n=3
BIONIC: cleaner_exec FAILexecv: No such file or directory
```

同一个 loader、同一个桩风格，**只把 1 个 socket 变成 3 个**，就完全不通了。

## 二、逐层定位

加了三处打点后拿到这条链：

```
CLEANER_SEND_FDS n=3          ← fd 发出去了
CLEANER_SENDLEN n=2190 npass=3 ← 文本也发了 2190 字节
CLOOP_RECV n=0 ngot=3          ← cleaner 收到 3 个 fd，但文本 0 字节
CLEANER_ACK_EOF npass=3        ← cleaner 直接关连接，没回状态字节
```

**「收到 fd 但收到 0 字节文本」是最迷惑的现象。** 一度怀疑是 `SCM_RIGHTS` 的语义陷阱
（控制数据与数据载荷分开发送）。继续加打点后才看到真相。

## 三、真因：`char` 是有符号的

协议 v2 的头部第 5 个字节（`m[4]`）是 `payload_len` 的低字节。
读的时候写的是：

```c
return (long)m[4] | ((long)m[5] << 8) | ((long)m[6] << 16) | ((long)m[7] << 24);
```

**`char` 在 x86_64 上是有符号的。** 当 `m[4] >= 0x80` 时，`(long)m[4]` 会做**符号扩展**，
把 0x86 变成 -122，把整个长度算成负数 → `cp_hdr_payload_len` 返回 -1 → 接收侧判定「头部非法」→
按空请求处理 → 关连接 → 发送侧读到 EOF → `cleaner_exec FAIL`。

实测打点：

```
CLOOP_HDR b0=44  b1=41  b2=2  b3=0      ← magic 与版本都正确
CLOOP_HDR b4=-7a                        ← ★ 0x86 被判成 -122
CLOOP_HDR b5=8  b6=0  b7=0
CLOOP_HDR pl=-122                       ← 本该是 2182
```

## 四、为什么单 fd 一直没暴露

| 场景 | 消息总长 | payload_len | 低字节 | 符号扩展？ |
|---|---|---|---|---|
| 单 fd | 2104 | 2096 (0x830) | **0x30 = 48** | 否（正数） |
| 三 fd | 2190 | 2182 (0x886) | **0x86 = 134** | **是（负数）** |

**单 fd 的消息低字节恰好小于 0x80，蒙对了。**
这就是为什么这个问题能藏一整轮：判据（三连绿）本身没错，
只是**被测用例的覆盖面不够**——只测了一个 fd，恰好落进「不触发」的区间。

## 五、修法

```c
static long cp_hdr_payload_len(const char *m) {
    if (m[0] != 0x44 || m[1] != 0x41 || m[2] != 2) return -1;
    // ★必须强转 unsigned char 再移位
    unsigned char b4 = (unsigned char)m[4];
    unsigned char b5 = (unsigned char)m[5];
    unsigned char b6 = (unsigned char)m[6];
    unsigned char b7 = (unsigned char)m[7];
    return (long)b4 | ((long)b5 << 8) | ((long)b6 << 16) | ((long)b7 << 24);
}
```

## 六、修复后

```
CLEANER_SEND_FDS n=3
CLEANER_SENDLEN n=2190 npass=3
CLEANER_MSG n=2182 msgwant=3        ← 2182 读对了
CLEANER_GOT fd=5 want=5
CLEANER_GOT fd=6 want=6
CLEANER_GOT fd=7 want=7             ← ★ 三个都装到正确号
CLEANER_AFTER fd=5 getfd=0
CLEANER_AFTER fd=6 getfd=0
CLEANER_AFTER fd=7 getfd=0
CLEANER_FDS got=3 placed=3
```

单 fd 回归：`CLEANER_GOT fd=5 want=5` + `SOCKPROBE_RESULT ok`。

## 七、门禁扩到 16 项

新增第二段（三 fd 场景）：

| # | 断言 |
|---|---|
| 11 | 3 个 fd 都进了 SCM_RIGHTS |
| 12 | 映射 5 → 5 精确 |
| 13 | 映射 6 → 6 精确 |
| 14 | 映射 7 → 7 精确 |
| 15 | 三个都装成功（`got=3 placed=3`）|
| 16 | exec 前三个 fd 全部有效（`getfd=0` 三次）|

```
R8_GATE PASS=16 FAIL=0 TOTAL=16
DELIVERABLE_FDPASS=PASS     ×3

DELIVERABLE_GATE=PASS       ×3
```

## 八、R8 的端到端进展

在 **root 域**用容器 loader 跑 `initsock3 → tombstoned`：

```
CLEANER_GOT fd=5 want=5
CLEANER_GOT fd=6 want=6
CLEANER_GOT fd=7 want=7
```

**fd 传递这一段在端到端场景下也通了。** 但 tombstoned 仍退出：

```
F tombstoned: failed to get socket from init: Success
E tombstoned: received fatal signal 6
```

`Success` 即 errno=0，说明 `android_get_control_socket` 拿到的 errno 是 0 但值为 -1——
这条**不是 fd 传递的问题**（fd 已经在正确的号上），而是它内部逻辑的另一种表现。
下一轮从这里继续。

## 九、方法学（这轮最重要的一条）

| # | 收获 |
|---|---|
| 1 | **用例覆盖面决定缺陷能不能暴露**。单 fd 三连绿，三 fd 立刻红——不是判据松，是**用例窄** |
| 2 | **`char` 的符号性在移位/拼接时是定时炸弹**。任何「从字节流拼整数」的地方都要先转 `unsigned char` |
| 3 | **「收到 fd 但收到 0 字节」这种矛盾现象，往往是自己算错了长度**，而不是 `SCM_RIGHTS` 的语义问题。我先怀疑了内核语义，绕了一圈 |
| 4 | **打点要打在「判定点」上**。`CLOOP_HDR_BAD` 打出 b0/b1/b2 是对的但不完整，加上 b4 才一眼看出符号扩展 |
## 十、提交与一处持续的仓库问题

| 项 | 提交 |
|---|---|
| 源码修复 | runtime `d5db29b` |
| x86_64 产物 | ⚠ **未能提交**（见下）|
| 文档 | 本轮 |

### 10.1 二进制产物提交不上

`build/libdsh_alpine-x86_64.so`（70912 字节，sha256 `6b92936b…`）反复提交失败：

```
error: unable to index file 'build/libdsh_alpine-x86_64.so'
fatal: updating files failed

$ git hash-object -w build/libdsh_alpine-x86_64.so
error: unable to write file .git/objects/f1/cdaf9648…: Permission denied
```

试过的办法（都无效）：

| 办法 | 结果 |
|---|---|
| `find .git/objects -type f ! -perm -200 -exec chmod u+w {}` | 300 个只读对象全部解锁，仍然失败 |
| `git gc --prune=now` | 也在 `.tmp-*.idx` 上 Permission denied |
| 重试 3–5 次 | 仍失败 |
| 单文件提交 | 源码提交成功（`d5db29b`），二进制失败 |

**规律**：小的文本文件能提交，大的二进制（70KB）失败。推测与 Windows 上并发进程持有
`.git/objects` 目录句柄有关（**未验证**）。这不影响功能验证——设备上的产物用 sha256 核对过。

### 10.2 设备侧产物核对

```
$ sha256sum files/libld5.so
6b92936b40620c14949a0e7d52ed823001a4562d76c6a924d26c733ca7b79968
```

与宿主 `build/libdsh_alpine-x86_64.so` 同哈希 —— **设备上跑的就是修复版**。

### 10.3 最终验证

```
CLOOP_RECV n=2190 ngot=3
CLOOP_HDR payload_len=2182      ← 长度读对了
CLEANER_GOT fd=5 want=5
CLEANER_GOT fd=6 want=6
CLEANER_GOT fd=7 want=7         ← 三个都正确
```

```
R8_GATE PASS=16 FAIL=0 TOTAL=16
DELIVERABLE_FDPASS=PASS         ×3
DELIVERABLE_GATE=PASS
```
