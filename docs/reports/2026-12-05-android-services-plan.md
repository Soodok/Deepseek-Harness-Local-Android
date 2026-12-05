# 用户态 Android 系统服务启动 —— 计划与当前状态（2026-12-05）

> 目标：不 root、不改内核，在普通 App 进程里把 Android 的服务模型（servicemanager → 服务 → 客户端）
> 跑起来。依据 `docs/reports/2026-12-05-android-in-android-reverse.md` 的逆向结论：
> 商业产品（光速 / VMOS）都不需要 PID 1、不需要 namespace，第一块基石是 **syscall 服务器**，
> 其中 binder 必须自己实现。

## 阶段划分与验收判据

| 阶段 | 内容 | 验收判据 | 状态 |
|---|---|---|---|
| P0 | broker + 服务注册表 + shim（LD_PRELOAD 接管 open/ioctl/mmap） | 自有两进程跑通「注册→查询→事务→回包」 | **完成**（032d0f6 / 859f7e3） |
| P0.5 | 独立测试 App（lab-usbinder） | 普通应用 UID 下界面打出 `reply=echo:hello-from-app` | **完成**（0dda3243） |
| P1 | 真实 libbinder 客户端接入（`/system/bin/service`） | `service list` 能列出我们注册的服务 | **进行中**（见下行） |
| P2 | servicemanager 完整 AIDL（getService/listServices/INTERFACE/death 通知） | `service check <name>` 成功 | 未开始 |
| P3 | 属性服务（`/dev/__properties__` + `__system_property_get`） | `getprop` 读到我们伪造的属性 | 未开始 |
| P4 | sensor/audio 之类的原生服务 | 服务进程能注册并被客户端发现 | 未开始 |
| P5 | init/zygote/system_server（需要系统级 syscall 服务器） | `system_server` 起来并注册 activity 等服务 | 远期（VMOS 级工程量） |

## P1 现在卡在哪（可复现）

已解决：
- libbinder 打开 `/dev/binder` 走的是 **`__open_2`（fortify 形态）**，只拦 `open/openat` 会全部漏掉；
- 事务里的 `data.ptr.buffer` 是**本进程用户态指针**，转发前必须把 parcel 拷进帧、把指针改成帧内偏移；
  回复方向要反过来，把偏移还原成真实指针（否则 libbinder 直接解引用野指针）；
- 只回 0 字节会让 libbinder 认为"还没回"而原地重试，必须回合法 `BR_REPLY`；
- 无待回复命令（BC_FREE_BUFFER/BC_ACQUIRE）也要回空读，否则客户端永久阻塞。

仍未解决：`service list` 对 handle 0 先发 `PING_TRANSACTION`（code `0x5f504e47`，**无 parcel**），
我们按内核形态回 `BR_SPAWN_LOOPER + BR_TRANSACTION_COMPLETE + BR_REPLY`（并试过 data_size=0/4、
指针为偏移/真实指针），客户端仍然 1 秒一次重试、直到超时打印 `Found 0 services:`。
现象：broker 侧只看到连续 PING，永远等不到后续的 `listServices`（真机上该调用 code=6，dsize=76）。

下一步排查方向（按成本排序）：
1. 用 `UB_PASS=1` 对比真机内核回复的完整字节序列（已抓到：`0c 72 / 06 72 / 03 72 40 80 + struct`），
   逐字段比对 `sender_pid/sender_euid/flags`；
2. 确认 `service` 是否把 PING 的返回值当作"服务管理器存活"的判据（看 `pingBinder` 的返回值消费）；
3. 退而验证其它真实客户端（`cmd`、`dumpsys`）走同一条链路，排除 `service` 自身特殊逻辑。

## 已知工程约束

- targetSdk 必须是 28（sideload 下豁免 W^X，否则不能从应用数据目录 exec）；
- bionic 只对 debuggable 进程认 `LD_PRELOAD`（lab-app 是 debug 包）；
- App 进程不能写 `/data/local/tmp`，套接字必须用 `USBINDER_SOCK` 指到 filesDir；
- 桥只跑在 arm64 真机上（模拟器 x86_64 需要另编一份）。
