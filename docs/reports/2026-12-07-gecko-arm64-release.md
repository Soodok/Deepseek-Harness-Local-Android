# 1.6.0-gecko.1 · arm64 自带内核（GeckoView）完整包（2026-12-07）

## 产物身份

| 项 | 值 |
|---|---|
| 文件 | `D:/dsh-native-chat-validation/gecko-release/dsh-mobile-1.6.0-gecko.1-arm64-full.apk` |
| 大小 | 366,521,925 B（约 349.5 MiB） |
| SHA-256 | `a1d8f30478c8a8c8a645ac1383225e74da8bf3e4eb7fd9a559848c6c97931c40` |
| versionCode / versionName | **601 / 1.6.0-gecko.1** |
| ABI | `arm64-v8a`（仅此一档） |
| 形态 | **full**（内嵌 `assets/runtime.zip`，141,036,242 B，sha256 `37a469b7ea6bb47016c737c1a4fb3511…`） |
| 内核 | GeckoView 143.0.20251003115653（`libxul.so` 139.8 MB） |
| 签名 | `CN=DSH Mobile, OU=DSH, O=Soodok, L=NA, ST=NA, C=CN` |
| 证书 SHA-256 | `d28ca4f5b7467ea19564983f492af25fd21b26b2577fbfa32c46ed59042892c8` |

证书与主线 release 同一把 `keystore/dsh-release.keystore`，可覆盖升级、数据不丢。

## 为什么要单独打这个包

自带内核用 `-PwithGecko=true` 属性开关，默认构建完全不受影响。该开关让
`MainActivity` 把启动交给 `LowBrowserActivity`（GeckoView 宿主），绕开系统
WebView 的能力短板 —— 本机系统 WebView 是 Chrome 83 等价
（`com.google.android.webview 83.0.4103.106`），连 `:has()`、`color-mix()` 都没有。
Gecko 143 支持 `has/colorMix/dvh/container/backdrop/offscreen/wasm`。

## 本次修掉的两个真缺陷

### 1. 首启引导被内核转交跳过（提交 `6589fddb`）

原顺序：`onCreate` → `HAS_GECKO` 转交 → 返回 → 才检查 `isOnboarded`。于是
**第一次安装直接进浏览器**，永久跳过 `OnboardingActivity.commitNow` 写入的 7 项
设置：权限模式（普通/Shizuku/Root）、语言、主题、屏幕方向、页面缩放、设置页
布局、沉浸式。用户再也选不到 Shizuku/Root。
修法：把「清显式退出标记 + 首启保护」整体上移到 `HAS_GECKO` 分支之前。

### 2. 侧栏返回键（提交 `2d3bb0d0`，已在本包内）

窄屏展开侧栏时按系统返回键原先直接退出宿主。改为在页面世界点 DSH 自己的折叠
按钮（其 `onClick` 就是 `toggleSidebar()`）；判据用**列宽**而非
`[data-sidebar-collapsed]` 属性（该属性只在侧栏存在时写入，会话页没有侧栏，凭
属性缺失会误判并把侧栏点开）；点击后 250ms 重新量宽，真收起才回
`handled=true`，否则如实回 `false` 让原生继续回退历史。

## 验证到的（emulator-5560 / x86_64 / full 包实测）

| 项 | 结果 |
|---|---|
| 全新安装冷启动 | 进 `OnboardingActivity`（不是浏览器） |
| 引导 8 步走完 | 自动进 `LowBrowserActivity` |
| 引擎启动 | `loading http://127.0.0.1:3080/?token=…` |
| 桥 | `bridge port connected: dsh` + `content script alive` + `page bridge ready` |
| 真实 UI | DSH 完整界面渲染，弹 Preview Notice；容器菜单含 Plugins / Automation tasks / SSH workspaces |
| 返回键·浮层 | BACK → `back handled by page=true`，浮层关闭、页面留在 DSH |
| 返回键·侧栏 | 展开侧栏 BACK → `page=true`，侧栏收起为图标栏，宿主持有焦点 |
| APK 身份 | versionCode=601 / versionName=1.6.0-gecko.1 / native-code=arm64-v8a |
| 签名 | 证书 SHA-256 与正式 keystore 一致 |
| 包完整性 | `unzip -t` 无错误；内嵌 runtime.zip sha256 与本地补丁副本逐字节一致 |

证据目录 `D:/dsh-native-chat-validation/gecko-release/`：`rel-onboard.png`、
`rel-gecko-ui.png`、`rel-sb-D.png`（展开）、`rel-sb-E.png`（BACK 后收起）、
`gecko-back-dialog.png`（BACK 关浮层）。

## 升级关系（发给群友前要知道）

- 本包 versionCode **601** > 主线 `1.6.0-beta.37` 的 **413** → 能覆盖升级主线包。
- flutter 原生聊天线（`/e/tmp/wt-flutter-native-chat`）已到 **568 / beta.193**；601 仍能覆盖。
- 反向不行：装过本包再装 413 或 568 会被判降级，需 `adb install -d` 或先卸载。
- 若之前装的是别的签名，引导会重来一次 —— **这是预期行为**。

## 未验证（本次交付的真实缺口）

- **未在 ARM 真机装**。arm64 包只做了产物身份与内容校验；x86_64 包在同构
  模拟器上跑通全流程，内核在 ARM 上的运行未测。已知风险是 GeckoView arm64
  `libxul.so`（139.8 MB）的加载与内存占用，低端机需注意。
- **未验 AI 回合**。只到「真实 UI 渲染 + 桥通 + 返回键」，未跑完整 AI 对话（需 key）。
- **未验下载/分享/深链**。四桥在探针页验过，真实 DSH UI 里的触发路径未验。
- **未打 tag、未推送**。分支 `release/gecko-arm64-20261207` 只在本地 worktree。

## 已知限制

- 侧栏返回键修法依赖 DSH 折叠按钮存在。若前端改版去掉 `aria-keyshortcuts` 或
  改类名，`findSidebarToggle()` 找不到按钮时会回 `false`（退回历史），不吞键 ——
  降级安全。

## 构建命令（可复现）

```bash
# 基线 = 当前 main tip（本次为 a1858c70）；只把两个本地提交叠上去
git worktree add --detach /e/tmp/wt-gecko-full-20261207 a1858c70
cd /e/tmp/wt-gecko-full-20261207 && git checkout -B feat/gecko-arm64-release
git cherry-pick 6589fddb 13d9c847   # 首启引导修复 + 版本 601 / 发布报告

mkdir -p keystore && cp <主仓>/keystore/{dsh-release.keystore,release.properties} keystore/
cp <主仓>/_runtime_bak/rt-arm64-20261112.zip /e/tmp/rt-arm64-gecko.zip
PYTHONIOENCODING=utf-8 python scripts/patch-sharp-android.py /e/tmp/rt-arm64-gecko.zip

mkdir -p local-overrides/solution-explorer
cp <主仓>/dist/solution-explorer/* local-overrides/solution-explorer/

gradle -p . --no-daemon -PwithGecko=true -Pabi=arm64-v8a -Ppackage=full \
  -PrequireReleaseSigning=true -PruntimeZip=E:/tmp/rt-arm64-gecko.zip \
  -PhardsshDir="<主仓>/dist/hardssh" \
  -Dkotlin.compiler.execution.strategy=in-process \
  :app:assembleRelease
# BUILD SUCCESSFUL in 2m 37s
```

## 另：`4a757f0f` 的坏历史已处理

`4a757f0f` 曾把 `AI_CONTEXT.md` 从 19082 行截成 530 行（用 `read` 的前 2000 行
拼回全文再 `write`）。已用 `git replace` 把该提交的 `AI_CONTEXT.md` 恢复为父提交
版本，原对象仍保留（`GIT_NO_REPLACE_OBJECTS=1` 可复现旧态），无需改写历史。
