# 私人反馈库 · 2026-11-30 批次记录

> 来源：`soodok.online/bug/report.php` 的 `reports.db`（服务器实际路径
> `/var/www/html/.bugdata/reports.db`；`DATA = dirname(__DIR__) . '/.bugdata'`）。
> 核查时间 2026-11-30 21:45 +8，DB 共 12 条 reports、3 个 uploads（最后附件停在 11-21）。
> 本文件记录这一轮新到的三条，以及各自处置状态。

## 一、无法拉起引擎（`8d4ebc518fc4`）— 已修

| 项 | 值 |
|---|---|
| 提交时间 | 2026-11-30 11:51:10（+8） |
| 设备 | Xiaomi 2410DPN6CC / Android 16 (API 36) / arm64-v8a |
| 版本 | 1.6.0-beta.36，versionCode 412，模式 container:alpine/base |
| 标题 | 无法拉起引擎 |
| 正文 | 拉起引擎后反复进程异常退出，与是否给足权限，是否以 root 模式启动似乎无关 |
| 联系人 | 2983730808@qq.con（原文如此） |
| 附件 | 无 |

自带日志里的硬证据（self-check 段，连续两次一致）：

```
[FAIL ] runtime.entry: missing .../files/engine/lib/node_modules/@deepseek-ai/dsh/lib/bin.js
[FAIL ] runtime.node:  missing .../files/engine/bin/node
[FAIL ] runtime.libs:  missing: libreadline.so.8, libz.so.1, libssl.so
[WARN ] runtime.arch:  .../files/engine/bin/node open failed: ENOENT
[WARN ] install.residue: runtime.zip cache 23MB - cleaned on next engine start
[OK   ] space: Free 83468MB
```

engine.log 被截断（只有 webview 预热 + self-check），没有 node 启动报错。

### 定位到的三个缺陷（都已改）

1. **截断的 runtime.zip 被误判成「架构不符」**。
   assertAssetArch 原先只有两态：got != want 就抛 EngineArchMismatchException，
   而 elfMachine 在「读不出来」时同样返回 -1 —— 一个拷到一半的 23MB zip
   会被报成「APK 自带架构错误，请换正确安装包」。用户照做也修不好，监督器还会因为
   「确定性故障」停止重试。现在拆成三态（RuntimeZipArch.Verdict）：
   OK / MISMATCH（真不符，换包）/ UNREADABLE（读不出，可重装）。
2. **拷贝不是原子的**。旧实现直接往 cacheDir/runtime.zip 写；解压阶段恰好是最容易被
   低内存杀的窗口，被杀后就留下一个「看起来就是资产」的截断文件。现在先写
   .part、校验字节数后再改名，并且字节数不符时抛 RuntimeAssetUnreadableException
   而不是把残骸当资产用。
3. **界面只给「重启引擎」，不给「重装运行时」**。事实驱动的 runtime_missing 分支有这一项，
   自检驱动的分支（EngineTriage.kt:489-525）没有 —— 而重启只是重新读同一个坏运行时。
   现在 runtime.* FAIL 时一并给出 REINSTALL_RUNTIME（带确认）。

附带的可观测性补强：反馈包现在收 boot.log（安装阶段时间线只在这里），
logcat 过滤补上 RuntimeInstaller / BootTrace / EngineSupervisor 三个 TAG
（旧过滤只留 app.dsh / engine，把安装阶段的日志整段丢掉了）。

### 验证

- 红测先写并确认失败；实现后全绿；负向对照（把三态改回两态）实测
  unreadableZipIsNotAnArchMismatch 与 truncatedElfHeaderIsUnreadableNotMismatch
  双双转红，其余仍绿。
- RuntimeZipCopyTest（3 例）：23MB/146MB 判不完整、等长判完整、拿不到总字节时不阻塞安装。
- SelfCheckTriageFixTest（2 例）：自检报 runtime.* FAIL 时必须出现 REINSTALL_RUNTIME
  且 needsConfirm=true；只有磁盘/插件问题时不出现（避免把用户拖去下 100MB+）。
- :app:testDebugUnitTest -Ppackage=noruntime：136 tests / 0 failures（含上述 10 例）。
- 待真机验证：本轮改动未装包。

## 二、原生对话滑动会话记录卡死（`b190411f9de6` / `7aac539881bc`）— 仅记录，未修

**同一条反馈重复提交了两次**（同一 install_id、同一 ip_hash，正文只差开头一个「动画」字），
去重后按一条处理。

| 项 | 值 |
|---|---|
| 提交时间 | 2026-11-29 01:05:08 与 01:12:51（+8） |
| 设备 | HONOR BKQ-AN90 / Android 17 / MagicOS 11.0.0.117 |
| 版本 | **1.6.0-beta.172（versionCode 547）** |
| 症状 | 原生对话界面上下滑动会话记录后整个应用卡死，只能重启应用恢复 |
| 证据 | 无崩溃堆栈、无系统日志、无复现次数（正文自述如此） |
| 附件 | 无 |

处置：**只记录不修**（本轮用户指示）。理由：

1. 版本号不对应本仓库 —— 本仓 versionName 是 1.6.0-beta.36，container:alpine 分支
   没有 vC547 这一代；这是另一条构建线。
2. 没有堆栈/日志，任何「根因」都只是猜测；按团队准则不把未证实的缺陷计入根因。
3. 需要的下一步信息（按优先级）：
   - 卡死时的 adb bugreport 或至少 logcat -d（看是否 ANR：Application Not Responding in ...）；
   - 复现步骤细化（是「滑动消息列表」还是「切换会话」；是否只在会话很长时出现）；
   - 该构建线的源码位置（当前仓库无法定位 vC547 的对应提交）。

可参考的排查方向（**推测，未验证**）：原生对话消息列表是懒加载，滑动触发大量 item 构建；
若滚动中同时有动画状态回调（滚动容器 + 动画生命周期），主线程阻塞可能表现为「整个应用卡死」。
但这只是方向，不是结论。

## 三、`engine/bin/curl` 兼容层缺陷（`657df09de6bf`）— 已修

原始反馈（beta.31 / vC407，HONOR BKQ-AN90）列了两个**静默**缺陷：

1. -w / --write-out 被冒号分支吞掉 → -w '%{http_code}' 输出空串，
   任何 if [ "$code" = "200" ] 永远不成立。
2. --data-binary @- 把字面量 @- 当请求体发出去（服务端只收到两个字符）。

根因不只是这两个开关，而是**同一份垫片存在两份内联副本**：
patch-curl-wrapper.py 里的 CURL_SRC 与 collect-termux-runtime.sh 里的 heredoc。
那次修复只改了前者，而 CI 只跑后者 —— 修好的垫片一版都没发出去。

改法：抽出唯一真源 scripts/shims/curl，
collect-termux-runtime.sh 从它 cp 安装、patch-curl-wrapper.py 从它读内容写进 zip；
build-runtime.sh 的产物校验增加 cmp 逐字节比对（只查关键字挡不住漂移）。

垫片本身按「标准 curl 的可观测子集」重写：实现了的与 curl 同义（-w 各变量、
@file/@-、默认 Content-Type、超时退 28、-I/-i、--json），
没实现的不再静默 —— 不认识的选项直接报错退出 2。

验证：scripts/probes/_test_curl_shim.py 27 项全过，且改前实测 22 项红；
在真实 runtime.zip 副本上跑补丁器，写入的 bin/curl 与规范文件逐字节一致（11375 字节）。

## 四、本轮核查的边界

- 未能读到反馈用户设备的现场：以上「运行时装不出来」属**基于日志与源码的推断**，
  不是在该机上的实测结论。
- 8d4ebc518fc4 的 engine.log 被截断在 self-check，看不到 node 的真实死因；
  仅能确定「安装后的运行时文件不在盘上、zip 缓存只有 23MB」。
- 本轮所有代码改动**均未装包**，真机验证待下一轮。
