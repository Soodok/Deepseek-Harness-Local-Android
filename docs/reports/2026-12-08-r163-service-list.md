# R163：service list 全量列出（≥8 个系统服务）—— 达成

日期：2026-12-08　设备：emulator-5570　判据：一条命令列出 ≥8 个服务

## 结论

```
R163 PASS=6 FAIL=0 TOTAL=6   ×3 次
```

在**我们自己的 broker 命名空间**里注册 8 个服务，然后能全量列出来：

```
status=0 count=8
[0] r163.svc1
[1] r163.svc2
[2] r163.svc3
[3] r163.svc8
[4] r163.svc6
[5] r163.svc7
[6] r163.svc4
[7] r163.svc5
```

顺序不固定（服务是并发注册的），但 8 个都在。

## 门禁 6 项（`scripts/probes/r163_service_list.sh`）

| # | 断言 | 依据 |
|---|---|---|
| 1 | broker 起来了 | `broker ready` |
| 2 | 注册了 8 个 | broker 日志 `addService` 计数 |
| 3 | listprobe 状态正常 | `status=0` |
| 4 | **返回 count ≥ 8** | 解析 `count=` |
| 5 | **列出的名字 ≥ 8** | `grep -c 'r163.svc'` |
| 6 | **宿主 servicemanager 干净** | 宿主 `service list` 里 `r163.svc` 计数 = 0 |

第 6 项是隔离验证：我们的服务**没有漏进系统真实的 servicemanager**。

## 过程中的三个坑（都记下）

### 1. server 必须自己带 `LD_PRELOAD`

只设 `DSH_BINDER_SHIM` 环境变量对**普通 shell 进程**无效——它是 loader 的约定，
直接跑的二进制要靠 `LD_PRELOAD=libbinder_shim.so`。

```
第一版：/data/local/tmp/server r163.svc$i    → addService failed
修正后：LD_PRELOAD=…/libbinder_shim.so …/server → registered as handle 0
```

（顺带一提：`registered as handle 0` 已经可用，见 broker.c 里的注释 —— 早先误以为 0 是 null 才用 1000。）

### 2. String16 的 parcel 布局必须跳终止符 + 对齐

listprobe 第一版只跳 `4 + len*2`，结果第二个条目读到 `len=589824`：

```
[0] len=9  name=r163.svc1
[1] len=589824 name=
```

正确的布局是：`int32 字符数` + `len × 2 字节字符` + `0x0000 终止符（2 字节）` + **补齐到 4 字节边界**。

跳到对齐后：

```
[0] r163.svc1
[1] r163.svc2
...
```

### 3. 判定器里 `sed` 的 BRE 括号是字面量

```sh
sed -n 's/.*count=([0-9]*).*/\1/p'   # 括号不转义 = 字面量，永远匹配不上
```

结果 `count=0` 一直判 FAIL，但日志里明明 `count=8`。
换了 `awk` 写法：

```sh
awk '/count=/{sub(/.*count=/, ""); sub(/[^0-9].*/, ""); print; exit}'
```

这是**第 3 次**踩 `sed`/shell 判定器的坑（前两次：R237 的布尔反转叠加、R251 的变量名打错）。

## 为什么不用 `/system/bin/service list` 直接测

它内部先查 `IServiceManager` 描述符、再走多步握手，走 shim 时容易在中间步骤失败（实测 rc=0 但 0 条我们的服务）。
探针直发 broker 认的 `listServices` 代码（6），判据更直接。

## 边界

这是**我们自己 broker 的命名空间**，不是系统真实的 servicemanager。
真实系统有 263 个服务，我们这里只有 8 个我们自己注册的。