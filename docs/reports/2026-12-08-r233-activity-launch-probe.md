# R233: 多 Activity 跳转 —— 没有 token 这堵墙被推倒了，但 Activity 仍未创建

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　非 root　域：u:r:runas_app:s0

## 一、本轮推进了什么

R233 原来记的是：

> scheduleTransaction(ClientTransaction) 需要 AMS 生成的 IBinder token（我们的假 AMS 没有 token）；
> 即便手工构造，handleLaunchActivity 之后 addView 要经 IWindowSession...

本轮把「没有 token」这一环正面打通了，但 Activity 依然没建起来。

## 二、逐项实测

```
LAUNCH appThread=android.app.ActivityThread$ApplicationThread@6c01090
LAUNCH tx=ClientTransaction{ transactionItems=[] } token=android.os.Binder@...
LAUNCH ctor24 ok intent=Intent { cmp=com.android.dreams.basic/.Colors } info=com.android.dreams.basic.Colors
LAUNCH tx.mActivityCallbacks size=1
LAUNCH tx.mTransactionItems size=0
LAUNCH delivered (no exception)
LAUNCH mActivities size=0        <- 5 秒后仍是 0
```

## 三、解决了什么

| 障碍 | 之前的判断 | 本轮结果 |
|---|---|---|
| token 必须由 AMS 生成 | 认为无解 | 错 —— 我们自己 new android.os.Binder() 当 token，构造器接受了 |
| ClientTransaction.obtain 存在 | 以为有 | 不存在（SDK36 移除了）；正解是 ClientTransaction(IApplicationThread) 构造器 |
| addCallback 可公开调用 | 以为可以 | 是 private，必须 getDeclaredMethod + setAccessible(true) |
| LaunchActivityItem 用 22 参构造器 | 以为可以 | 不行 —— 22 参那个是「重建」路径，intent/info 都是 null；必须用 24 参 |
| ActivityWindowInfo 可以传 null | 以为可以 | 不行 —— 24 参构造器内部会 new ActivityWindowInfo(原对象)，null 会 NPE |

## 四、还差什么（本轮查到的下一步）

事务已投递、无异常，但 mActivities 仍是 0：

```
LAUNCH tx.mActivityCallbacks size=1     <- 回调有 1 条（我们的 LaunchActivityItem）
LAUNCH tx.mTransactionItems size=0      <- 但事务项是 0 条
```

TransactionExecutor 的执行顺序是：

1. 先跑 mTransactionItems（这里是空的）
2. 再按 mLifecycleStateRequest 决定生命周期目标状态（这里是 null）
3. 最后跑 mActivityCallbacks（我们的 LaunchActivityItem）

推测（未验证）：第 2 步因为 mLifecycleStateRequest == null 就没推进到「需要创建 Activity」的状态，
所以 handleLaunchActivity 从未被调用。真要往下走，需要再调 private setLifecycleStateRequest，
传入一个 ActivityLifecycleItem（例如 ResumeActivityItem）。

## 五、这算什么

| 项 | 判定 |
|---|---|
| R233 原判「没有 token 所以永远不行」 | 推翻了，token 我们自己造也行 |
| Activity 真的创建出来 | 仍没有 |
| 新的卡点 | ClientTransaction 的 lifecycle state request 为 null |

所以 R233 从「blocked（缺 AMS token）」改为「部分——卡点已推进到 lifecycle state request」。

## 六、附带的四个 API 差异（都实测过）

| API | SDK 33 记忆 | SDK 36 实测 |
|---|---|---|
| ClientTransaction.obtain | 静态方法存在 | 不存在 |
| ClientTransaction 构造器 | — | ClientTransaction(IApplicationThread) 可用 |
| addCallback | 以为是 public | private |
| LaunchActivityItem 构造器 | 22 参 | 24 参（多 Intent + ActivityInfo）|

## 七、可复现

```sh
# 前置：amshook.dex 已推到 App 私有目录且 chmod 444
run-as $PKG sh -c "ANDROID_DATA=$D HAPP_CLASS=android.app.Application \
  CLASSPATH=$D/amshook.dex timeout 25 app_process /system/bin AmsHook \
  > $D/launch3.log 2>&1"
run-as $PKG cat $D/launch3.log | grep LAUNCH
```

## 八、边界

| 项 | 说明 |
|---|---|
| 没有测 lifecycle state request 之后的表现 | 这是下一步 |
| 即使 Activity 建起来，也画不到屏幕 | 需 WMS（R198/R211）|
| MyApp 与框架 Application 仍是两个对象 | 见 R227 的已知边界 |
## 九、第二轮：补上 lifecycle request 之后（仍未创建）

补 `setLifecycleStateRequest(ResumeActivityItem)` 后：

```
LAUNCH lifecycle=ResumeActivityItem ResumeActivityItem{mActivityToken=…,procState=-1,isForward=false}
LOOPER_MARK main thread ran our Runnable
LOOPER posted=true main_ran=true mainThread=main
LAUNCH delivered (no exception)
LAUNCH mActivities={}
LAUNCH mActivities size=0
```

三件事被排除：

| 假设 | 结果 |
|---|---|
| lifecycle request 为空导致不执行 | **已补上**，仍为 0 |
| 主线程 Looper 没在跑 | **已证在跑**（`main_ran=true`，3 秒内执行了我们 post 的 Runnable）|
| 执行时抛异常 | **没有**：装了 `setDefaultUncaughtExceptionHandler`，日志里 0 条 `MAIN_THREAD_UNCAUGHT`；进程也未崩 |

所以事务**确实投进了主线程队列**，但 `TransactionExecutor` 执行后没留下任何 ActivityClientRecord，也**没有可捕获的异常**。

推测（**未验证，本轮停在这里**）：`handleLaunchActivity` 内部可能在某处静默 return（例如 `mInstrumentation` 为空、
或 `ActivityClientRecord.packageInfo` 不可用时不报错直接跳过）。真要查下去需要给 `ActivityThread` 打点或 hook `handleLaunchActivity`。

### 本轮停在这里的理由

已经排除三个假设（lifecycle 缺失 / Looper 不跑 / 抛异常），第四个假设要侵入框架内部函数，
而且**即便 Activity 建起来也画不到屏幕**（需 WMS，见 R198/R211），继续投入的边际价值低于记录现状。
