# M7 第八步：捕获 attachApplication 协议 + 回复成功（ActivityThread 进入 epoll 循环）

日期：2026-12-07　身份：root

## 本轮修的一个真 bug

上一轮进程虽然活着，但 broker 从没收到 `attachApplication`。原因在 broker 的处理顺序：

```c
int si = find_by_handle(tr.target.handle);
int ni = si < 0 ? find_node(...) : -1;
if (si < 0 && ni < 0) { reply_read(fd, NULL, 0); return 1; }   // ← 未知句柄直接回空包
if (tr.target.handle == UB_FAKE_ACTIVITY_HANDLE) { ... }        // ← 永远走不到
```

伪服务的 handle 900 既不是注册服务也不是回调节点，所以第一次就被「未知句柄」吞掉了。
把伪服务分支**提到这个 early-return 之前**，立刻收到 attach。

## 抓到的协议（Android 14 x86_64）

```
aidl getService activity -> 900
REPLY 108 bytes
conn 0 cmds wsize=8    → BC_ENTER_LOOPER 系列
txn target=900 code=25 size=112 osz=8 flags=0x12
FAKE activity code=25 size=112 osz=8 nobj=1 oneway=0
REPLY 76 bytes
```

| 字段 | 值 | 含义 |
|---|---|---|
| code | **25** | `IActivityManager.attachApplication` |
| data_size | 112 | parcel 长度 |
| offsets_size | 8 | 1 个 binder 对象（即 `IApplicationThread` 回调）|
| flags | 0x12 | 非 oneway（需要回复）|

## 回复之后的状态

```
=== pid=12214 还活着?
alive
State:	S (sleeping)
wchan=do_epoll_wait        ← 从「读 socket」变成「epoll 等消息」
线程数=Threads:	13
```

`do_epoll_wait` 是 Java 主线程 `Looper` 的正常等待态——说明 `ActivityThread` 已经完成 attach，
进入了消息循环，在等我们给它发 ClientTransaction。

## 下一步

1. 从 attach 的 binder 对象里取出 `IApplicationThread` 节点（broker 已经在 rewrite 时登记过）；
2. 向它发一条 `scheduleTransaction`（code 与 parcel 需要抓真实的）；
3. 先做最简单的 `ClientTransaction`（例如 `TransactionExecutor` 的空操作）验证回调通路。
