# M7 第十步：向应用 binder 发 INTERFACE 请求（部分成功）

日期：2026-12-07　身份：root

## 做了什么

把上一轮的回调探针从 `PING`（oneway）换成 `B_INTERFACE`（0x5f4e5446，需要回复），
并在 broker 的 `BC_REPLY` 分支加了回复内容的可打印串 dump。

## 结果

```
app thread node=1 ptr=7eba7d37fa60
PING -> app thread queued (dest=1)
reply from conn 1 to client -1 len=4
reply text: ....
```

- **回调确实到达应用**（应用侧 conn 1 回了包）；
- 但回复只有 **4 字节**（`....` 非可打印），**没有拿到 `android.app.IApplicationThread` 描述符**。

## 判读（未定论，标注推测）

推测：应用侧的 `Binder.onTransact` 对 INTERFACE_TRANSACTION 的回复里，
我们这 4 字节可能只是状态头（0），描述符没有写出来；也可能是我们的目标 ptr/cookie 组合
让应用走了异常分支。真实原因待定。

## 与之对比：PING（oneway）那次是成功的

上一轮 oneway PING 之后出现了 `conn 1` 与 68 字节回复，说明：

- 应用**能收到**我们发的事务；
- 应用**会处理**并回包。

所以「通道通」这一条已经成立，剩下的是「怎么构造正确的请求/解析回复」。

## 下一步

1. 直接抓一次真实系统里的 `INTERFACE_TRANSACTION` 往返（用 `UB_PASS=1` 透传模式），对比回复字节；
2. 或者放弃描述符路线，直接构造 `scheduleTransaction`（ClientTransaction 才是真正要发的）；
3. 无论哪条，都要先把「回复 parcel 解析」写成可复用函数（现在是临时 dump）。
