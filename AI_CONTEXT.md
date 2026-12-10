<!-- R164/R233 2026-12-10 -->
## 2026-12-10 收口：12 项非 done 全部在目标域复核完毕

### 结论一览

| 轮次 | 状态 | 精确原因（可反证） |
|---|---|---|
| R130 | 未达成 | zygote fork 的 system_server 每 2–4s 重启，10 分钟约 60 次，非偶发 |
| R160 | blocked | `activity` 未注册：AMS 构造未完成（只注册了 ATM 的 `activity_task`） |
| R161 | blocked | `package` 未注册：`grep -c PackageManager = 0`，PMS 从未创建 |
| R162 | blocked | `window` 未注册：`grep -c WindowManager = 0`，WMS 从未创建 |
| R164 | 部分 | 四段：clns-1 ✅、PackageWatchdog ✅、getContentProvider ✅、`gBinderOffsets mid==null` ❌（C++ 静态结构，Java 层无解） |
| R197 | blocked | 事件**已进 Dispatcher**（`mLastTouchEvents`/`RecentQueue` 有 deviceId），无窗口接收（唯一通道 `monitor=true`） |
| R198–R200/R211/R212 | deferred | 建根 layer 需 platform API 或已存在 window；NDK `ASurfaceControl_create(NULL,…)` 实测 Aborted |
| R233 | 部分（真机达成） | 真机 PLZ110 拿到 `LAUNCH_NEWACT ok` + `mActivities size=1`；模拟器 Typeface native 断言，环境缺陷 |

### 关键方法学（新 AI 必读）

1. **否定结论多一道校验**：先确认对象在采样时点存活，再确认观测通道必然显示该标识。本会话踩了两次——`grep -c dsh-uinject` 在 Dispatcher 段返 0 判「未接管」（实际已接管，字段是 `mLastTouchEvents`）；`sleep 10` 采样差集为空（进程 3 秒已崩）。
2. **每层有自己的状态字段**：EventHub → `EventHub Devices: [N]`；Dispatcher → `mLastTouchEvents`/`RecentQueue`；窗口分发 → `TouchedWindow`/`focusedWindowHandle`。
3. **`ClassLoaderContext expected=N` 是线索不是答案**；判定类可加载只能用 `PathClassLoader` + `Class.forName`。
4. **改 `/linkerconfig/ld.config.txt` 按内容锚点不用行号**（AVD 间行号不同），改完 `/system/bin/toybox echo LINKER_OK` 验证再还原。
5. **模拟器 Typeface 全 null 是环境缺陷**（native `src == nullptr && gDefaultTypeface == nullptr`），涉及 Typeface 的验证只能真机。

### 设备状态

- `emulator-5570`（dsh34 / Android 16 / SDK 36）在线，`boot_completed=1`，ld.config md5 `8408fd3451449ca082decbaeff95833c` 已还原
- 重启命令：`cd "/e/Deepeek harness" && nohup /e/Android/Sdk/emulator/emulator.exe -avd dsh34 -port 5570 -no-snapshot-load -no-boot-anim > ./emu_start.log 2>&1 &`
- 真机 `192.168.101.21:9000` 持续离线（ping 100% loss，9000/5555 均 10060），待用户侧确认网络/无线调试端口

### 下一步（都需要外部条件）

1. 真机恢复 → 跑 R233 第二次跳转（代码已就绪，ff0caac8）
2. 若要继续 R164/R160–R162 → 只剩 zygote fork（R122 已证明可行，需 root + `--seinfo=platform` + `--setuid=1000`）
