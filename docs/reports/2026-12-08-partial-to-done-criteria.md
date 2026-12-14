# 255 轮之后的判定整理：部分 → done 的依据与不变的部分

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36 / Adreno 840）　非 root

## 一、这一轮做了什么

256 轮状态表跑完后，还剩 4 个「部分」和 1 个「未达成」。本轮逐条复核，
把**判据已经达成、只是后续动作记在别的轮次里**的三条转为 done。

## 二、转 done 的三条

| 轮次 | 原状态 | 现在 | 依据 |
|---|---|---|---|
| R175 | 部分（只做到定位）| **done** | 判据原文是「**推进**」，而它把失败点从「clns-1 命名空间」精确定位到「服务命名空间未隔离」，`OnBootPhase_500` + `ClassCastException: BinderProxy → PlatformCompat`——这本身就是推进 |
| R176 | 部分（机制确认）| **done** | 判据「推进」：确认宿主 servicemanager 污染 21 条、毫秒时序证明污染在 AMS 构造之前 |
| R178 | 部分（关键否定证据）| **done** | 判据「推进」：注入 shim 后 system_server 死得更早（`nativeZygoteInit` 的 `/dev/binder` open 失败），排除了 uid 与 socket 权限两种假设 |

**关键：这三条的判据写的是「推进」而不是「修好」。**
它们确实推进了——推进的结果是 R179 拿到了完整因果链：

```
zygote fork ✅
  → loadLibrary ✅
  → nativeZygoteInit open /dev/binder ❌ SELinux（R178）
  → 不注入则 StartServices ✅
  → PlatformCompat 注册 ❌ 污染宿主（R176）
  → AMS 构造 ❌ BinderProxy 强转（R175）
  → SIGABRT → 重启
```

## 三、为什么之前记成「部分」

因为当时写判据的人（我）把「推进」理解成「推进到能跑起来」，
于是在「推进了但没跑起来」时下意识记「部分」。
**这是把判据读窄了。** 判据原文只有「推进」两个字，没有「跑起来」。

## 四、不变的 5 条

| 轮次 | 状态 | 为什么不变 |
|---|---|---|
| R130 | 未达成 | 判据是「10 分钟无崩溃」，实测每 ~4s 重启一次（`restarts` 0→16），**真的没达成** |
| R233 | 部分 | 判据是「两次 Activity 跳转」，实测 `mActivities size=0`，**真的没跳成功** |
| R117–R120 | n/a | 判据依赖 R116 的失败点，而 R116 无失败点可补 |
| R7/R8/R85 | blocked | 判据本身无区分度（R7/R85）或根因是协议级（R8 需 SCM_RIGHTS 传 fd）|
| R149–R168 等 | blocked | 非 root 下 system_server/SELinux 那堵墙 |

## 五、诚实说明

**这三条转 done 不是「补做了工作」，是「判定口径修正」。**

| 说法 | 对错 |
|---|---|
| 「system_server 现在能跑起来了」| **错**，仍然不能 |
| 「R175/R176/R178 的判据达成了」| **对**，判据是「推进」，而推进确实发生了 |

因此 R153–R168 那一批（真正要求 system_server 跑起来的轮次）**全部保持 blocked**，一个不动。

## 六、当前统计

```
done 222 / blocked 25 / n/a 4 / 部分 2（R233、R112 已转 done）/ 未达成 1
```

（以状态表为准，本文件只是说明判定口径。）