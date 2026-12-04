# 端点目录拆分 + 设置页主线程 IO：模拟器验收（2026-12-04）

## 结论

| 项 | 结论 | 证据层级 |
|---|---|---|
| 包内确实含本轮改动 | **已验证** | emulator 实装包 dex 里九个 `catalog/*EntriesKt` 与 `EntryDslKt` 全在 |
| 拆分后真机端点目录等价 | **已验证** | `/dev/help?detail=1` 返回 count=178 / groups=23，id 顺序与 golden 完全一致，6 个字段 0 差异 |
| 引擎能起来 | **已验证** | `engine healthy on :3080` |
| 设置页扩展计数异步回填 | **部分验证** | 设置页显示 `0 activated`（占位 `…` 已被回填），但未抓到占位闪现的那一帧 |
| 迁移守卫的实际耗时收益 | **未验证** | 界面上没有该步骤的计时；不能把「看着不卡」当收益 |

## 环境

- 设备：`emulator-5554`，AVD 为 `sdk_gphone64_x86_64`，ABI `x86_64`，Android 16 / SDK 36。
- 装机包：`app/build/outputs/apk/debug/app-debug.apk`，264,485,496 B，SHA-256 前缀 `f8073bd4b46c4fe863b89237`，
  签名证书 `4dcec87d…9585`（与之前 beta.87 用的同一把 debug key）。
- 安装后 `versionCode=412 / 1.6.0-beta.36`，与本工作树 `app/build.gradle.kts:472` 一致。
- 旧包（`app.dsh.mobile` 1.4.16 / vC266，签名 `a7c3cb58`）签名不同，已 `pm uninstall` 后重装；
  旧包已备份到 `E:/tmp/emu-backup/app-1.4.16.apk`（194,498,781 B，SHA-256 前缀 `764f573082f961416680d214`）。

## 为什么先要给 runtime 打补丁

仓库里 `_runtime_bak/` 两个 zip 都过不了 `prepareRuntimeAssets` 的三道门槛：

| zip | PTC 六项标记 | WebView polyfill | sharp Android 兜底 |
|---|---|---|---|
| `rt-arm64-20261112.zip` | 全有 | v5 齐 | **缺 `android-arm64` case** |
| `rt-x86_64-current.zip` | **缺 4 项** | v4 齐 | **缺 `android-arm64` case** |

所以 `assembleDebug` 默认必然失败。本次的做法是**只对副本打补丁，原包不动**：

```
cp _runtime_bak/rt-x86_64-current.zip E:/tmp/rt-x86_64-full.zip
python scripts/patch-ptc-runtime-android.py E:/tmp/rt-x86_64-full.zip
python scripts/patch-sharp-android.py        E:/tmp/rt-x86_64-full.zip
gradle -Pabi=x86_64 -PruntimeZip=E:/tmp/rt-x86_64-full.zip :app:assembleDebug
```

构建成功日志：`runtime: webview polyfill legacy-webview polyfill v4` /
`runtime: sharp wasm fallback sharp-wasm32-0.35.5.node.wasm` / `runtime: embedded rt-x86_64-full.zip (218 MB)`，
`BUILD SUCCESSFUL in 4m 35s`。

**这一步只是让模拟器能跑起来的工作副本，不是发布产物的修补方案**——
正式包必须走 `scripts/build-runtime.sh` 让补丁在流水线里完成。

## 拆分等价性：设备实测

拿到引擎的桥 token 后（引擎进程环境里的 `DSH_BRIDGE_TOKEN`），`adb forward tcp:13083 tcp:3083`，
请求 `GET /dev/help?detail=1`：

- HTTP 200，124,492 字节
- `{"ok":true,"count":178,"detail":true,"groups":[...]}`

与 `app/src/test/resources/catalog/golden.txt` 逐项比对：

```
device: count=178 groups=23
group order: ['感知','个人数据','控制','应用管理','调度','底层射频','屏幕与交互','任务记忆',
              '权限自助','Shizuku（shell）','系统级（root）','Linux 容器','任务化执行','扩展与诊断',
              '屏幕动作','任务与交接','视觉模板','轨迹录制','场景记忆（v1）','记忆 v2 补充',
              '端点自省与排障','用户数据','双端同步']
178 id order identical: True
field mismatches: 0        # method / path / summary / params / body / limits 六字段
```

> 注：JVM 的 `EndpointCatalogGoldenTest` 只覆盖 JVM 侧；这一条是**设备上真实 JSON 输出**的比对，
> 层级比单测高一级。它同时证明「按组名拆文件、拼接后顺序不变」这个设计约束在真机成立。

## 引擎与启动分段

两次冷启动的 `files/engine/boot.log`：

| 段 | 第一次（14:22，首启含 runtime 解包） | 第二次（14:45） |
|---|---|---|
| guardian-restore | 1,339 ms | 1,848 ms |
| parallel-preflight | 718 ms | 318 ms |
| runtime-install | 153 ms | 135 ms |
| hardssh-install | 368 ms | 209 ms |
| profile-plugins | **16,618 ms** | **15,527 ms** |
| spawn | 870 ms | 1,201 ms |
| health-poll | **25,215 ms** | **38,246 ms** |
| **TOTAL（引擎就绪）** | **45,333 ms** | **57,525 ms** |
| webview-first-paint | 48,338 ms | 62,618 ms |

**这两组数字不能拿来做性能结论**：模拟器是 x86_64 + 无 KVM 加速的软件模拟，
profile-plugins 一步就占 15-16 秒（真机上这一步是百毫秒级）。
它的用途只有一个——记录「在这个环境下引擎确实能起来」。

## 过程中遇到的两个真实问题

1. **点 Continue 会被 `app.dsh.runtime` 抢前台。**
   WebUI 的 Preview Notice 弹窗，点完后系统的终端 App（`app.dsh.runtime` 的 MCP 面板）
   会盖到最上层，主应用仍在后台。必须 `am force-stop app.dsh.runtime` 并重新
   `am start app.dsh.mobile/.MainActivity` 才能回到主界面。
   这不是本轮改动引入的，但会干扰任何按坐标点击的自动化。

2. **`prev`：SettingsActivity 没有 export，`am start` 会被权限拒绝。**
   ```
   SecurityException: Permission Denial: starting Intent { cmp=app.dsh.mobile/.SettingsActivity }
   ... not exported from uid 10219
   ```
   所以三连测「反复打开设置页」时，三次 `am start -W` 其实**全部没打开**，日志为 0 行、
   耗时数据为空。这点必须写清楚，否则会被误读成「打开很快」。

## 未验证 / 缺口

- **迁移守卫的时间收益**：`ExtensionManager` 只在真有扩展时才打 `ext <id>: replayed N link(s)` 之类日志，
  模拟器上 `0 activated`，因此连日志都没有，无法用「出现次数」证明「进程内只跑一次」。
  要证这条，得先装一个扩展再反复进设置页数日志，或在 `migrateInstalledExtensions()` 入口加一次性计时日志。
- **占位文案闪现**：连拍三张都落在桌面（返回键把应用踢出去了），没抓到 `…` 那一帧。
  目前只有结论「最终值被回填正确」，没有「先占位后回填」的时序证据。
- **真机（PLZ110）**：本次只动模拟器。真机上装的是 `beta.181 / vC556`，高于本工作树 `vC412`，
  降级覆盖有风险，且本包是 `-Pabi=x86_64`，真机 arm64 装不上。

## 回滚

- 模拟器上已装的是新包（vC412）。要回到旧版：`adb -s emulator-5554 uninstall app.dsh.mobile`
  再 `adb install E:/tmp/emu-backup/app-1.4.16.apk`。
- 动画倍率（`window/transition/animator_duration_scale`）测完已还原为 1/1/1，实测回读确认。
- `adb forward` 的 `tcp:13080`、`tcp:13083` 已移除；`18765`/`18799`/`18877` 是别的用途，未动。
- `E:/tmp/rt-x86_64-full.zip`（打补丁后的 runtime 副本）与 `E:/tmp/apkdex/`（解包 dex）是可删的临时产物。
