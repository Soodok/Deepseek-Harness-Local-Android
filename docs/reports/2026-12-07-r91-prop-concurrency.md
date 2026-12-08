# R91：属性区并发读写（无死锁、无丢写）

日期：2026-12-07　设备：emulator-5570　判据：并发读写不丢写、不卡死

## 测试做了什么

属性存储在 miniinit 里就是一个 `name=value` 文本文件（`UB_PROP_FILE` 指定）。
所以「属性区并发」实际考的是**多进程同时追加 + 同时整表读 + miniinit 同时查属性**。

### 一、8 写者 × 50 条（400 条）

```
LINES=400
UNIQ=400
EXPECT=400
```

### 二、8 写者 × 40 条，同时 4 读者反复整表读（320 条）

```
WRITES=320
UNIQ=320
MALFORMED=0
reader0 last=320
reader1 last=320
reader2 last=320
reader3 last=320
```

`MALFORMED=0` 是用正则 `^w[0-7]\.[0-9]+=value[0-7]-[0-9]+$` 反查的——
即**没有任何一行被写坏**（半行覆盖、粘行都会被这条抓住）。

### 三、三方并发：8 写者 + miniinit 同时读属性并执行 boot 触发器

```
LINES=240
UNIQ=240
ELAPSED=5s
BOOT_MARKER=/data/local/tmp/r91dev/boot_marker
DEADLOCK=0
start s1 pid=14590
miniinit: summary
  s1: restarts=0 done=0
```

关键点：miniinit 在**写者还在写的时候**读属性表、执行 `on boot` 的 mkdir（目录建出来了），
并且按 `--run-seconds 5` 准时返回 —— 5 秒到点就退，没有卡死。

## 为什么现在不丢写（说清楚机制，别当成保证）

`>>` 打开时带 `O_APPEND`，每次 `write` 是**单次系统调用追加**；
内核保证追加时偏移更新是原子的，且单次 write 小于文件系统块时不会被别的进程插入。

**但这不是锁**：

- 只对「单次 write 一条短行」成立；
- 若将来改成「读-改-写」或写入超过一页，仍需要自己的锁；
- 真要上多实例共享属性，得换成带文件锁或 binder 服务的实现。

本轮只验证了当前实现的并发行为，没引入新的锁机制。
