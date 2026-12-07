# M4 起步：app_process 与 ART 实测（R105）

日期：2026-12-07　设备：Android 14 模拟器（x86_64）

## 一、成功：纯 ART 跑我们自己的 Java 类

```sh
adb root
cd /data/local/tmp/guest
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process \
  -Djava.class.path=/data/local/tmp/guest/hello/classes.dex \
  /system/bin Hello
```

输出：

```
rc=0
HELLO_FROM_APP_PROCESS
java.vm.name=Dalvik
os.arch=x86_64
```

**关键坑 1：classpath 必须是 dex 文件，不能是目录。**
传目录时 ART 在 `ClassLinker::FindClass` 里 `AssertNoPendingException` 直接 abort（rc=134，无任何错误文本，只有 "Aborted"）。这是最费时间的一个坑——表面看像"ART 起不来"，实际只是 classpath 形态不对。

**关键坑 2：`app_process --help` 会同时打印 usage 和一条 error**（`no class name or --zygote supplied`），两者都属正常。

## 二、ART 与 binder shim 的真实关系（三条路径，已复测更正）

| 条件 | 现象 | 原因 |
|---|---|---|
| shim + 路径重写（旧默认） | 立刻 abort | /apex、/system 被重写到 guest 树里不含 ART 库的路径 |
| shim（无重写）+ broker 未起 | abort，报 `Binder driver '/dev/binder' could not be opened … Connection refused` | ART 启动即初始化 ProcessState，shim 转发失败后退回真实路径 |
| shim（无重写）+ broker 在线 | **程序跑通**（打印三行）但进程**不退出**，25s 后被 timeout 杀掉（rc=124） | main 返回后 ART 收尾时阻塞在 binder 侧（broker 未完成它的某个事务/线程回收） |

**这条更正很重要**：早先记的「挂住不返回」是错的——实际是「程序已经跑完、输出已经打出来，只是进程不肯退」。对 zygote 影响不大（zygote 本来就不退），但对我们自己的 Hello 类进程是个真缺陷。

据此本轮做了一个设计修改：**路径重写改为显式开关 `UB_PATHMAP=1`**。理由是「guest 文件视图」本身是可选能力，而 ART/zygote 这类进程必须看到真实的系统库；默认开启会让任何带 shim 的进程都可能崩在库加载上。

## 三、对 M4 的直接影响

1. zygote 不能简单套 shim —— 需要么实现足够的 binder 时序（至少 VERSION + 服务管理 + 一次完整事务往返），要么让 zygote 走真实 binder 且由我们提供 servicemanager 语义。
2. `app_process` 本身可用，说明 ART 运行时、dex 加载、JNI 都没有环境缺失问题；剩下的全是 binder。
3. 下一步（R106/R107）优先做「zygote 参数 + socket」，同时做一次 **ART 阻塞点定位**：用 `UB_TRACE=1` 看它到底卡在哪个 ioctl/事务上。

## 四、复现命令（含清理）

```sh
adb root
pkill -9 -x app_process; pkill -9 -x broker
# 纯 ART（可用）
ANDROID_ROOT=/system ANDROID_DATA=/data/local/tmp/guest/data \
  /system/bin/app_process -Djava.class.path=/data/local/tmp/guest/hello/classes.dex /system/bin Hello
```
