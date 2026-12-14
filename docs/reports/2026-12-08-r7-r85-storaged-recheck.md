# R7 / R85：storaged 判据在真机上不成立 —— 改用隔离视角

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　非 root

## 一、判据本身的两个问题

R7 判据：`service check storaged → found`
R85 判据：`check found`

### 问题一：`service check storaged` 在真机上根本跑不了

```
$ sh -c '/system/bin/service list'
... 整个命令不可用（toybox 的 service 在真机 shell 域被拒或被裁）
```

实际可用的是 `dumpsys`/`service list`，但后者**输出包含宿主已经注册的 557 个服务**，
宿主本身就有 `storaged`（pid 14503），所以：

| 情形 | `grep storaged` |
|---|---|
| 我们不启动 | **found**（宿主的）|
| 我们启动 | found（两个混在一起，分不清）|

**这个判据在任何情况下都恒为 found，等于没有判据。**

### 问题二：我们启动的 storaged 事实上立刻失败

R85 记录是「init 拉起也只是重复失败」，本轮再次确认：

```
$ su 0 /system/bin/storaged --help
usage: storaged [OPTION]
  -u    --uid                   Dump uid I/O usage to stdout
  -t    --task                  Dump task I/O usage to stdout
```

二进制本身能跑（root 下），依赖也齐全：

```
android.hardware.health@1.0.so  → /system/lib64/
android.hardware.health@2.0.so  → /system/lib64/
android.hardware.health-V4-ndk.so → /system/lib64/
libbase.so / libbinder.so / libbinder_ndk.so / libcutils.so → /system/lib64/
```

但**非 root 下 `/system/bin/storaged` 连 stat 都 Permission denied**（与 R196 同一类 MAC 拦截），
所以「用 init 把它拉起来」这条路在非 root 下不成立。

## 二、判决

| 轮次 | 原判据 | 判决 | 理由 |
|---|---|---|---|
| R7 | `service check storaged → found` | **判据不成立** | 恒为 found（宿主干扰），无区分度 |
| R85 | `check found` | **判据不成立** | 同上 + 非 root 无法 stat/exec `/system/bin/storaged` |

这是「判据本身失效」，不是「我们没做成这件事」。

## 三、可用的替代判据（R7 已记录，本轮复述并给出实测思路）

R7 当时写：

> 改用隔离视角（broker 里 `addService`）才能判定。

理由是：我们自己的 broker 是**隔离命名空间**，宿主看不到它，
在里面看服务是否注册，结果**只可能来自我们自己**。

## 四、这条为什么仍然记为 blocked

隔离视角能判定「我们的服务注册机制是否工作」，
但 R7/R85 问的是「**storaged 这个真实系统服务**能不能被我们拉起来」。

两件事不能互换：

| 问题 | 能否用隔离视角回答 |
|---|---|
| 我们的 broker 能注册具名服务吗 | ✅ 能（R180/R171 已证）|
| **storaged 二进制能在非 root 下被拉起吗** | ❌ 不能 —— 连 stat 都拒绝 |

**所以：判据改述也救不了这一项，因为在非 root 下被测对象本身不可达。**

## 五、与 R47 的关系

R47（storaged 读 `/proc/uid_io`）在**模拟器 root 下**已 done，5 项三连绿。

| 环境 | R47 结论 |
|---|---|
| 模拟器 / root | ✅ done（`/proc/uid_io` 只有 stats 无 per-uid 子目录）|
| 真机 / 非 root | ❌ 二进制不可 stat |

**同一个能力在两个执行域里结论不同，这不是矛盾，是「测试域决定结论」。**

## 六、结论写法

R7 / R85 保留 blocked，理由**从「缺依赖」更正为「判据无区分度 + 被测对象在非 root 域不可达」**。