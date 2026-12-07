# M7 第九步：AMS→应用 的回调通道打通（PING 成功）

日期：2026-12-07　身份：root

## 关键点：attach 里那个 binder 对象就是 IApplicationThread

`attachApplication` 的 parcel 里 `osz=8`，恰好是一个 binder 对象（客户端本地 binder，type=BINDER）。
broker 在伪 activity 分支里把它登记成节点，然后**主动**发一条 `PING`（oneway）给它。

## broker 日志（实测）

```
txn target=900 code=25 size=112 osz=8 flags=0x12
FAKE activity code=25 size=112 osz=8 nobj=1 oneway=0
app thread node=1 ptr=769d480c8760
PING -> app thread queued (dest=1)
REPLY 76 bytes fds=0
...
REPLY 68 bytes fds=0
conn 1 cmds wsize=12 first=036308404400000000000000
```

解读：

1. `app thread node=1` —— 应用的 `IApplicationThread` 被登记成节点 1；
2. `PING -> app thread queued` —— 我们把 PING 投进了应用进程的读线程队列；
3. **`conn 1`** 出现了 —— 应用侧起了第二个 binder 连接（线程池线程来读）；
4. `REPLY 68 bytes` —— 应用侧的 pong/响应回来了。

## 进程状态

```
alive / State: S / wchan=do_epoll_wait / Threads: 13
```

仍然安稳地待在 Looper 里。

## 意义

这是**第一条从「我们的 AMS」发往「应用进程」的 binder 事务**，而且应用真的处理了。
也就是说 M7 的通信骨架是完整的：

| 方向 | 机制 | 状态 |
|---|---|---|
| 应用 → AMS | broker 伪服务（handle 900）| ✅ |
| AMS → 应用 | 节点登记 + pick_reader + BR_TRANSACTION | ✅ 本轮 |

## 下一步

1. 把 PING 换成真正的 `scheduleTransaction`（需要构造 ClientTransaction parcel，code 与 body 要抓真实的）；
2. 或者先发一条 `INTERFACE_TRANSACTION` 拿应用 binder 的接口描述符，验证描述符路径；
3. 之后才有 `bindApplication`（真正的 Application 创建）。
