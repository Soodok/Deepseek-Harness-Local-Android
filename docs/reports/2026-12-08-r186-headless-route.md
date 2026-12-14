# R186：headless 路线决策记录

日期：2026-09-08　设备：emulator-5570　决策依据：R174/R175/R176/R178/R179 实测

## 一、决策

**放弃「无 root 跑完整 system_server」，交付主线维持单应用虚拟化（M7）。**

system_server 整段转为**上限探索**，只在有明确 UI/AMS 需求且能接受 root 时重启。

## 二、三条被否路线与理由

### 路线 A：改 sepolicy 保留服务隔离

需要 `magiskpolicy` 或编译 policy 写入 `/system/etc/selinux/`。
代价：root + 维护一份 policy + 与系统升级冲突。
**否决理由**：与「普通 App 免 root」的产品前提**直接冲突**（R179 实证：两处 socket 位置均被拒）。

### 路线 B：permissive

`setenforce 0` 后 R137/R138 验证过 broker 确实被使用（system_server 的 binder 落到我们 broker，
`addService system_server_dumper -> handle 1..9`）。
**否决理由**：需要 root，且**降低全机安全性**——不能作为产品路径。**留作上限实验台的已知可行点。**

### 路线 C：不隔离、直接用宿主 servicemanager

**本轮实测：可行，且污染可恢复。**

```
baseline_svc=265 activity=found
during_svc=276  delta=+11     ← 我们的 system_server 注册了 11 个服务
after_svc=265   activity=found package=found   ← 进程杀掉后完全恢复
```

**结论**：服务命名空间污染**不是永久性的**——杀掉进程后 servicemanager 会回收（这是 binder 的死亡通知机制）。

但仍有代价：

1. 污染期间宿主的 `platform_compat` 被我们的实例顶替（R176 实测 `registered again`）；
2. 我们的 system_server 依旧会 `ClassCastException`（因为拿到的是代理），**所以路线 C 本身也不通**。

**精确表述**：路线 C「不污染硬件/数据」是成立的，但它**不能解决 AMS 构造失败**——
所以它既不是失败路线，也不是可行路线，而是**「无害但无用」**。

## 三、为什么最终选单应用虚拟化（M7）

| 维度 | system_server 路线 | 单应用虚拟化（M7） |
|---|---|---|
| 需要 root | ✅ 是 | ❌ 否 |
| 需要 permissive | ✅ 是（隔离时）| ❌ 否 |
| 能跑 Application | ✅ | ✅ **已验（10 分钟稳定）** |
| 能跑 Activity（有 UI）| ✅（理论上）| ❌（R233 blocked）|
| 能跑多进程 | ✅ | ✅ **已验（R235 7 项）** |
| 能捕获崩溃 | ✅ | ✅ **已验（R236 7 项）** |
| 交付给普通用户 | ❌ | ✅ |

## 四、headless 的含义（这条最容易误解）

题目里「headless」不是「无头服务器」，而是**「没有 WindowManager 参与」**：

- 我们不需要 SurfaceFlinger / gralloc / EGL（M6 已 deferred）；
- 应用可以在 `Application` + `Service` 层面工作，不产生窗口；
- 这条路线**已经交付**（M7 骨架 + 10 分钟稳定 + 30 分钟压测）。

## 五、被否路线留档价值

| 路线 | 留档内容 | 何时可重启 |
|---|---|---|
| A（sepolicy）| R179 avc 原文、两处位置、所需 allow 规则 | 真有 UI 需求且接受 root |
| B（permissive）| R137/R138 broker 被使用证据 | 上限实验 |
| C（共享 servicemanager）| 本轮 265→276→265 数据 | 不需要（本身不通 AMS）|
| M6（图形）| R190–R214 deferred 记录 | 有 UI 需求 |

## 六、这条决策的可逆性

**完全可逆**。理由：

1. 所有被否路线都在实验台（`miniinit` + `zy4.rc` + `zfork`）上，不改变交付代码；
2. 唤醒方式写在本文档第五节的表里；
3. 交付主线（M7）不依赖任何被否路线的产物。

## 七、下一步（基于本决策）

- M5 剩余轮次（R180/R181/R182/R183/R184）按**上限探索**定位做，不阻塞交付；
- M6 保持 deferred；
- 主线继续 M7 与容器能力（M2/M3）。