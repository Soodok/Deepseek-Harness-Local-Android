# 内置浏览器可行性调研（2026-12-04）

> 触发：用户反馈「有些用户系统浏览器等级太低，而且还升不了级」，要求调研内置浏览器是否可行。
> 结论先行：**普通 App 无法自带 WebView 内核；能打进 APK 的独立内核只有 GeckoView，
> 但它替换不了本项目对 WebView 的用法，代价远超收益。真正可行的是「能力检测 + 补兜底」，
> 而本项目已经在这条路上跑了一半。**

## 一、为什么「自带 WebView 内核」在普通设备上不成立

Chromium 官方文档 `android_webview/docs/webview-providers.md` 把 WebView provider 的准入
写成三条硬约束，全部由系统的 WebViewUpdateService 强制：

1. **包名白名单**：只有预设包名能当 provider。有 GMS 的设备是
   `com.google.android.webview` 及其 beta/dev/canary 变体；AOSP 是 `com.android.webview`。
   `com.google.android.webview.debug` 与 AOSP `com.android.webview` 这两条**只在
   userdebug/eng 构建**上放行。**用户的普通手机不在名单内**，装上去也不会被采纳。
2. **签名校验**：「only permitting apps signed with the expected release keys」，
   userdebug/eng 才豁免。第三方签名过不了。
3. **targetSdkVersion ≥ 平台 Build.VERSION.SDK_INT**，且必须是配套 SDK 编译
   （文档明确写「not sufficient to simply change targetSdkVersion in the APK：
   new API calls will still crash at runtime」）。

结论：把 WebView 包装下去在普通设备上不可达；「换 provider」这条只在 root 改系统镜像时成立。
（来源：chromium main 分支 `android_webview/docs/webview-providers.md`，2026-12-04 读取，
经 ghproxy 镜像取到原文；三条约束分别在该文档的 package name / Signature / targetSdkVersion 三节。）

## 二、GeckoView：唯一能打进 APK 的独立内核，但不适配本项目

体积（实测，Maven `maven.mozilla.org`，release = `161.0.20261130185826`）：

| artifact | AAR 字节 | 说明 |
|---|---|---|
| `geckoview` | 249,726,578 | 全 ABI 聚合 |
| `geckoview-arm64-v8a` | **93,448,531** | 单 ABI，手机 |
| `geckoview-x86_64` | 98,515,189 | 单 ABI，模拟器 |

对照现行 APK：`app-debug.apk` 45,698,129 字节（这只是 debug 壳，完整运行时包约 150 MB）。
**单 ABI 的 GeckoView 就比整个 debug APK 大一倍**，而它只是「内核」，不含我们的运行时。

更关键的是**接口不兼容**。本项目对 WebView 的依赖（已核实）：

- `MainActivity.kt` 有 **4 个 `addJavascriptInterface` 桥**：
  `WebViewDownloader.BRIDGE_NAME`（blob 落盘）、`DshAndroidClipboard`（剪贴板兜底）、
  `DshAndroidOpen`（系统打开/分享）、返回栈桥（布局插件专用）。
- 25 处 `evaluateJavascript` 调用点。

GeckoView **没有** `addJavascriptInterface`。官方推荐替代是 WebExtension +
`runtime.sendNativeMessage` / `runtime.connectNative`：

> "Extensions are the preferred way to interact with Web content." …
> "GeckoView allows bidirectional communication with Web pages through extensions.
> When using GeckoView, native messaging can be used … `runtime.sendNativeMessage` for
> one-off messages, `runtime.connectNative` for connection-based messaging."
> — GeckoView 文档 *Interacting with Web content*（gecko-docs.mozilla.org，2026-12-04 读取）

也就是说：换成 GeckoView 不是「换个渲染引擎」，而是**重建全部原生↔网页通道**——
4 个桥要先写一个内置 WebExtension，再把 25 处 `evaluateJavascript` 逐个改成消息往返。
另外第三方实测（web-to-app 项目的 *浏览器内核* 文档）明确列出 GeckoView 下不可用的能力：
`addJavascriptInterface` 类 NativeBridge 全量 API、JS 注入类功能、广告拦截、
Service Worker 注入、blob/data: 下载拦截。我们正好重度依赖前两项。

## 三、CSS 能力门槛：这是用户真实痛点，但和「内置内核」是两件事

用户说的「浏览器等级太低」对应的是 CSS 特性缺失。经 MDN browser-compat-data 核实
（2026-12-04 读取 `mdn/browser-compat-data` main 分支）：

| 特性 | Chrome/WebView | Firefox |
|---|---|---|
| `:has()` | **105** | 121 |
| `color-mix()` | **111** | 113 |
| `anchor-name` / `position-try`（CSS Anchor Positioning） | **125** | 147 |

（`chrome_android` 与 `webview_android` 均为 `mirror`，即跟随 Chrome 桌面版本。）

本项目现状：`AppGate.MIN_WEBVIEW_CHROME = 85`，语法层靠构建期
`scripts/patch-webview-syntax-floor.py` 用 esbuild `--target=chrome85` 转译，探针
`_test_webview_syntax_floor.mjs` 守着产物。**所以 85 以上不会白屏，但 85–124 会
CSS 静默降级**——不报错、不白屏，只是样式和浮层定位失效。这正是
「能进去但用着不对」的那一类反馈。

## 四、已经在做的兜底（这条是真正的答案）

`app/src/main/assets/android-plugins/chat-anchor-fallback/client.js`（11,452 B）就是
按这个思路写的：只在 `CSS.supports('position-anchor: --x') === false` 时接管，
监听 body 新增的锚定浮层，用 trigger 的 `getBoundingClientRect()` 算视口内坐标，
写内联 `!important` 压过作者样式。新内核上它什么都不做（完全 idle）。

这条路径的成本与收益：
- 成本：一个 11 KB 的插件 + 能力检测，APK 体积不变；
- 收益：把「锚点定位缺失」这一类**从不可用变成可用**；
- 对比 GeckoView：+93 MB、重写 4 个桥 + 25 处调用、失去 JS 注入能力。

所以「内置浏览器」的可行形态不是「换内核」，而是**按能力分级补兜底**。

## 五、决策建议

**不采用自带内核（GeckoView），沿用系统 WebView + 能力分级兜底。**

理由按权重排序：
1. 93 MB 单 ABI 增量 + 重建 JS 通道，对「APK 体积敏感」的项目不可接受；
2. GeckoView 缺 `addJavascriptInterface` 与 JS 注入，而我们 4 桥 25 调用全靠它；
3. 自带 Chromium 当 provider 在普通设备上被系统三条约束硬拦，不是工程量问题而是不可达。

**已存的正确出路（且已在用/已实现）**：
- 门禁弹窗已有三个出口（`webview_gate_update` / `webview_gate_open_browser` /
  `webview_gate_continue`）——升不了级的用户可以直接「用系统浏览器打开」，
  引擎在服务端渲染，浏览器只是屏幕；
- CSS 能力检测插件（`chat-anchor-fallback`）覆盖最影响体感的那一项；
- 语法门槛 85 由转译 + 探针守住。

**下一步最小可验证的 POC（若要继续压低门槛）**：
1. 写一个能力矩阵探针，把上游用到的高阶 CSS 逐项 `CSS.supports()` 实测，
   输出「特性 → 最低 Chrome 版本 → 缺失时的可见后果」三列表；
2. 对每一项「缺失即有可见后果」的特性，评估能否像 anchor fallback 那样补插件；
   评估不了的，才考虑在门禁里显式提示（而不是静默降级）；
3. 指标：低版本设备（WebView < 125）上「点了没反应 / 浮层错位」两类反馈的数量，
   以及插件生效时它带来的额外布局计算耗时（应 < 1 帧）。

## 六、未取证 / 失效条件

- **Play 政策条款未取到原文**：本轮搜到的 Play 政策页面均为非英文镜像或落在
  「设备与网络滥用」条目，未找到「不得分发自有 WebView 实现」的独立条款原文。
  但**第一、二条系统级约束（包名白名单 + 签名）本身就已经让这条路在普通设备上不可达**，
  政策问题不构成额外阻碍，故不再依赖它作为论据。
- Maven 版本号与 AAR 体积取自 `maven.mozilla.org` 的 metadata 与 HEAD 请求，
  是**发布产物的字节数**，不是解压后占用；实际 APK 增量可能更高（含资源与 so 压缩差异）。
- MDN 版本号为兼容数据表值，是「首次支持」版本，不代表该 WebView 厂商实现完整度。
- 若未来上游前端不再依赖 `addJavascriptInterface` 与 JS 注入，GeckoView 的评估前提才成立，
  届时需重测。
