# R110：补齐属性后 zygote 能起（无 fork）—— 达成

日期：2026-12-08　设备：emulator-5570　判据：不给 fork，zygote 能启动到接受连接

## 结论

```
R110 PASS=4 FAIL=0 TOTAL=4   ×3
```

```
PASS zygote running
PASS zygote socket
PASS zygote accepting (pid 22953)
PASS zygote init timing (ZygoteInit took to complete: 1362ms)
```

## 补了哪些属性

```
ro.build.version.sdk=34
ro.product.cpu.abi=x86_64
ro.product.cpu.abilist=x86_64
ro.zygote=zygote64
ro.debuggable=1
ro.secure=0
ro.hardware=ranchu
ro.build.fingerprint=google/sdk_gphone64_x86_64/…
dalvik.vm.heapsize=512m
dalvik.vm.heapstartsize=8m
dalvik.vm.heapgrowthlimit=256m
dalvik.vm.isa.x86_64.variant=x86_64
dalvik.vm.isa.x86_64.features=default
```

## 启动链路（logcat 实录）

```
V Zygote64Timing: PostZygoteInitGC took to complete: 75ms
V Zygote64Timing: ZygoteInit took to complete: 1032ms
I Zygote  : Accepting command socket connections
```

即：ART 初始化 → GC 预跑 → zygote init 完成 → 开始接受命令连接。**全程没有 fork**。

## 与 R109 的关系

R109 发现容器内一个 bionic 程序查 23 个属性（16 个是 libc 探测）。
R110 则证明：**给对属性后 zygote 本体能起来** —— 属性不是 zygote 启动的阻塞项。

## 三个判据踩坑（都是查日志的地方错了 / 工具猜错了）

### 1. zygote 日志不在 `UB_SVC_LOGDIR` 的文件里

`$D/log/zyg110.log` 是 **0 字节**。zygote 用 `ALOG` 写日志 → **logcat**。

### 2. 用 `sed -n 's/.*pid=([0-9]*).*/\1/p'` 取 pid —— 永远拿不到

**BRE 里括号是字面量**，要 `\(...\)` 才是分组。这是第 3 次踩同一个坑（R163、R251、这里）。

### 3. 改用 `awk` —— 本机 toybox 没有 awk

```
toybox: Unknown command awk
```

最终用 `grep -o 'pid=[0-9]*' | cut -d= -f2`，一次就对。

## 关于「无 fork」

本项只验证 zygote **本体启动**，不触发任何 fork。
fork 能力由 M4 那套（R142/R143，8 断言 5 连绿）单独覆盖。