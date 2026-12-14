# R176：服务命名空间污染取证 —— 机制确认（修复仍未完成）

日期：2026-12-08　设备：emulator-5570　判据：推进（未要求修好）

## 一、核心发现：R175 的 `BinderProxy` 强转失败，机制是**宿主 servicemanager 被污染**

### 污染证据（实测）

```
HOST_SVC_BEFORE=286
HOST_SVC_AFTER=272        ← 宿主服务数减少（重启中的服务被顶掉）
registered again count=21
```

样本：

```
servicemanager: Service 'system_server_dumper' originally registered from PID 11745
                but it is being registered again from PID 16776. Bad state?
servicemanager: Service 'platform_compat' originally registered from PID 11745
                but it is being registered again from PID 16776.
servicemanager: Service 'platform_compat_native' originally registered from PID 11745 ...
servicemanager: Service 'file_integrity' originally registered from PID 11745 ...
```

`11745` 是**宿主** system_server，`16776` 是**我们 fork 出来的** system_server。
两者注册了同名服务，宿主 servicemanager 只保留一个——我们把自己的服务覆盖进了宿主的命名空间。

### 时序（毫秒级，同一次运行）

```
06:34:00.131  servicemanager: 'system_server_dumper' registered again from 16776
06:34:00.565  SystemServerTiming: PlatformCompat           ← 我们开始注册
06:34:02.772  servicemanager: 'platform_compat' registered again from 16776  ← 覆盖
06:34:02.797  SystemServerTiming: PlatformCompat took 2232ms  ← 注册完成
06:34:02.883  Starting com.android.server.am.ActivityManagerService$Lifecycle
06:34:03.311  OnBootPhase_100_ActivityManagerService$Lifecycle took 1ms
06:34:03.371  *** FATAL EXCEPTION IN SYSTEM PROCESS: android.display
```

**注册在前、AMS 构造在后**。所以 AMS 拿到的 `PlatformCompat` 是**跨进程代理**
（`BinderProxy`），而不是本地实例，强转必然失败。

### 已排除的其他解释

| 假设 | 是否成立 | 依据 |
|---|---|---|
| clns-1 命名空间不可达 | ❌ 不成立 | Java 层逃过了 `System.loadLibrary`，能进 `StartServices` |
| sepolicy / enforcing | ❌ 不成立 | 全程 enforcing，无 AVC 报错 |
| zygote 参数错误 | ❌ 不成立 | socket 名/seinfo/uid 均正确，zygote 稳定 running |
| **服务命名空间未隔离** | ✅ **成立** | 上述 `registered again` 21 条 |

## 二、shim 验证：**测试设计错了，本轮无有效结论**

我试图用两路验证 `libbinder_shim.so` 是否对普通 bionic 进程生效：

```
A: LD_PRELOAD=... /system/bin/toybox service list     → rc=127（command not found）
B: 同上但不带 shim（对照）                            → rc=127（同样）
```

**两路都 127**，说明 `toybox service list` 这个命令本身不成立——
`service` 不是 toybox applet，它是独立的 `/system/bin/service`。
**所以 A/B 都没有真正跑到 binder，结论无效**。

第二路走 loader：

```
DSH_BINDER_SHIM=1 ... /system/bin/linker64 /system/bin/toybox service list
loader_rc=139（Segmentation fault）
broker lines=1（只有 ready 一行，零流量）
```

段错误说明这条路也不通，但**这个失败是测试方式的问题还是 shim 的问题，本轮没分清**。

## 三、上一轮（R175）关于 shim 的记录要打折扣

R175 我记了「shim 进了内存映射（`SHIM_IN_MAPS=4`）但 broker 零流量」。
**内存映射里有**这一条是实测的，但「所以 shim 不生效」这个推论，
现在看证据不足——可能只是 zygote 当时没有发起需要 shim 拦截的调用，也可能是 shim 对原生 framework 进程无效。
两种都没验。

## 四、这一轮的净收获

| 收获 | 证据等级 |
|---|---|
| 宿主 servicemanager 被我们污染（21 条 `registered again`）| **实测** |
| 污染发生在 AMS 构造**之前**（毫秒级时序）| **实测** |
| `platform_compat` 在宿主上 `found`（因为被我们覆盖了）| **实测** |
| shim 是否生效 | **未确认**（测试设计错误）|

## 五、失败点收敛

现在的判断链是：

```
zygote fork ✅ → loadLibrary ✅ → StartServices ✅ → PlatformCompat 注册 ❌（污染宿主）
→ AMS 构造 ← 拿到 BinderProxy → ClassCastException → 系统进程崩
```

**墙挪到了「服务注册地址」这一层**：只要我们让 system_server 的 binder 落到自己的 broker（而不是宿主
servicemanager），`platform_compat` 就会是本地实例，AMS 就能构造成功。

## 六、下一步（明确、可执行）

1. **先验证 shim 本身是否工作**：用真正会调 binder 的最小探针（`netprobe` 已有 unix socket，但要走 binder），
   而不是 `toybox service list`；
2. 若 shim 对 bionic 有效但 zygote 无效，考虑在 zygote 启动**之前**改 `/dev/binder` 的指向（bind mount 或符号链接），
   让 zygote 的 binder 调用天然落到 broker；
3. 若 shim 完全无效，评估「用 LD_PRELOAD 替换 servicemanager 客户端」是否需要重写 libbinder 的 `getService` 符号表。

## 七、设备状态（本轮结束）

```
sys.boot_completed = 1
service check activity / package / window = found
system_server pid=11745（稳定，未重启）
IN SYSTEM PROCESS 崩溃累计 3 条（本轮之前遗留）
```

本轮**没有**使用 `pkill -f zygote`，只杀脚本自己记录的 pid。设备健康。