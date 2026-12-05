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

## 二、GeckoView：一种可选内核，但不适配本项目

> ⚠ 本节原写「唯一能打进 APK 的独立内核」，**2026-12-04 复测后此说法作废**：
> Cefrium（CEF for Android 移植）同样能打进 APK，且是 Chromium 系、对 WebView 用法更接近。
> 两条路都不适配的**原因不同**——GeckoView 是「API 模型不同 + 体积」，
> Cefrium 是「工具链门槛 + 体积 + 桥要改成异步」。详见第七节。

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

## 四、已经在做的兜底（现状最省的做法）

`app/src/main/assets/android-plugins/chat-anchor-fallback/client.js`（11,452 B）就是
按这个思路写的：只在 `CSS.supports('position-anchor: --x') === false` 时接管，
监听 body 新增的锚定浮层，用 trigger 的 `getBoundingClientRect()` 算视口内坐标，
写内联 `!important` 压过作者样式。新内核上它什么都不做（完全 idle）。

这条路径的成本与收益：
- 成本：一个 11 KB 的插件 + 能力检测，APK 体积不变；
- 收益：把「锚点定位缺失」这一类**从不可用变成可用**；
- 对比 GeckoView：+93 MB、重写 4 个桥 + 25 处调用、失去 JS 注入能力。

所以「内置浏览器」的可行形态不是「换内核」，而是**按能力分级补兜底**。

## 五、2026-12-04 追加：自带内核（Edge 模式）的真实可行性

> 上一版结论有一处措辞含混，容易被读成「自带内核不可能」。**必须分清两件事**：
>
> | 做法 | 可能性 |
> |---|---|
> | 让本 App 成为**系统 WebView provider**（替换全设备的内核） | **不可能**（包名白名单 + release 签名 + targetSdk 三条系统级约束，见第一节） |
> | 本 App **自带一份内核，只渲染自己的页面**（Edge / Chrome 的做法） | **可能**，但代价见下表 |
>
> Android 版 Edge 正是后者。微软 2017-10-05 的官方开发者说明原文：
> "On Android, we are using the **Blink rendering engine** from the Chromium browser project.
> This approach gives us more control and better performance than using the Android WebView control,
> but means that **we are shipping our own copy of the rendering engine in the app**."
> （来源：blogs.windows.com/msedgedev/2017/10/05/microsoft-edge-ios-android-developer/，
> 2026-12-04 读取。同段还写明 iOS 侧受系统限制只能用 WKWebView——那才是真正被平台封死的一侧。）

### 能落地的现成方案：Cefrium（CEF for Android）

`cefrium/cef-android` 是把 Chromium Embedded Framework 移植到
`aarch64-linux-android` 的开源项目，2026 年在维护，已发到 SDK 0.23.0 /
Chromium 158.0.8127.18。核实到的关键事实：

| 项 | 值 | 影响 |
|---|---|---|
| Maven 坐标 | `com.cefrium:cefrium-sdk:0.23.0`，仓库 `https://maven.cefrium.com` | HEAD 返回 200，metadata 取到 0.18.0→0.23.0 共 6 版 |
| 原生体积（arm64） | `cefrium-native-libre-arm64-v8a` AAR **90,409,924 B**；`cefrium-sdk-core` 42,915,662 B | 单 abi 引擎约 90 MB，官方「每架构下载约 91 MB」 |
| 最低 Android | **minSdk 29**（Android 10） | 本项目 minSdk 26，会丢掉 Android 8/9 用户 |
| 工具链 | **JDK 25 / Gradle 9.7.1 / AGP 9.4 / compileSdk 37** | 本项目 JDK 17 / AGP 8.6.1 / compileSdk 36 |
| 许可证 | SDK 双许可 **LGPL-3.0-or-later** 或商业许可；上游 CEF 为 BSD-3 | LGPL 允许闭源 App 使用，但**修改 SDK 本身须开源** |
| JS 桥 | `window.cefriumQuery` + `setQueryHandler`（**异步**，带 origin 白名单） | 与本项目 4 个**同步返回值**的 `addJavascriptInterface` 桥不同构 |
| 无 Google 依赖 | 0.22.0 起可只用 `cefrium-sdk-core`，0 个 Google 类 | 对国内无 GMS 环境友好 |

工具链是硬门槛中最疼的一条。官方文档把「JDK 25 不能降」解释得很清楚：Chromium 152+ 用
`--release 25` 编译自带 Java 代码，0.23.0 的 AAR 里 32,292 个类有 32,100 个是 class-file
major 69（Java 25），其中 31,727 个属于 Chromium 而非 Cefrium。JDK 17 工具链读不了那些类。

官方为此给了官方的隔离做法（原文）：

> "An app that cannot move to AGP 9.4 yet. Gradle resolves one AGP version per build, so
> a Cefrium module cannot sit in the same build as an AGP 8 app. **Give it its own Gradle
> build**, with its own `settings.gradle.kts` and wrapper, and build it from its own directory.
> Source and assets can still be shared through source sets."

也就是说：**不必把主工程升到 AGP 9.4 / JDK 25**，而是给 Cefrium 单独一个 Gradle 构建
（自己的 wrapper + settings），主工程继续 AGP 8.6.1。产物仍可以是一个 APK（module 依赖）。

另一条官方给的分级策略（正对本项目的矛盾）：

> "**Android 9 and older: keep the System WebView** … Chromium sets `minSdk 29` …
> If you must support Android 7 to 9, **pick the engine once at startup**. Put each engine
> behind one interface, and put each implementation in its own class. The class loader on
> an Android 9 device then never loads the Cefrium one."

### 若真要做，需要付的代价（逐项，可核对）

1. **体积**：单 abi +90 MB（且需 App Bundle / abiFilters 才能避免双 abi 翻倍）。
   现行 debug APK 45,698,129 B；完整运行时包约 150 MB。Cefrium 后每架构再加 ~90 MB。
2. **丢掉 Android 8/9**：除非按官方建议做双引擎分流（WebView + Cefrium 两套实现、
   启动时按 `SDK_INT >= 29` 选一个）。这意味着**两条渲染路径都要维护**，
   而本项目有 4 个 JS 桥 + 25 处 `evaluateJavascript`，双引擎等于双份桥实现。
3. **JS 桥要重写**：`addJavascriptInterface` 是**同步返回值**，`cefriumQuery` 是
   **异步 callback**。4 个桥都要改成 Promise 风格，并同步改 JS 侧调用点
   （`WebViewDownloader.kt:333` 已有 `window.DshAndroidDownloader.saveBase64(...)` 这类直接调用）。
4. **工具链第二套**：Cefrium 自己的 Gradle build 要 JDK 25 + Gradle 9.7.1 + AGP 9.4 +
   compileSdk 37。本机现有 JDK 17、Gradle 9.2/9.3/9.5、AGP 8.x/9.1/9.3，**都还缺这四样**。
   CI 也要加第二个构建阶段。
5. **许可证义务**：LGPL-3.0-or-later 下可闭源分发 App，但**若修改 Cefrium SDK 本身**须按
   LGPL 开源该修改；`libcef.so` 内第三方组件（如 FFmpeg LGPL-2.1）义务独立存在。

### 建议的决策点

> **2026-12-04 用户已决策：不放弃 Android 8/9。** 因此只剩 C（双引擎）。
> 下面是当时的原始权衡，保留以便日后回看为什么这么选。

三条路，按「代价 vs 收益」排：

- **A. 不做内置内核（维持现状）**：成本 0；低版本设备继续靠「升级 / 用系统浏览器打开 /
  CSS 能力兜底插件」三条已有出路。缺点：仍有一批设备用着不完美。
- **B. 做 Cefrium 单引擎（放弃 Android 8/9）**：+90 MB/架构、+一套工具链、+重写 4 个桥
  与 JS 侧调用。收益：WebView 版本不一致问题彻底消失，CSS 门槛到 Chromium 158。
- **C. 做双引擎分流（保留 8/9）**：B 的全部代价，**再加** WebView 路径的长期维护（两套桥）。

当时的判断是「B 最干净」。用户随后明确「不放弃安卓 8、9」，B 被排除，落到 C：
**Android 10+ 走 Cefrium，8/9 继续用系统 WebView**，两条渲染路径并存。

### 最小可验证 POC（若你选 B/C，第一步该做什么）

1. 建独立 Gradle build（`cefrium/` 子目录，自己的 wrapper + settings，JDK 25），
   依赖 `com.cefrium:cefrium-sdk:0.23.0`，先只做一个**空白页 + `loadUrl`** 的 Activity；
2. 指标一：APK 增量（arm64 单 abi，AAB 与 APK 各测一次）；
3. 指标二：冷启动到首帧时间（与 WebView 路径同机对照）；
4. 指标三：把 1 个最简桥（`DshAndroidClipboard.copyText`）改写成 `cefriumQuery`，
   验证同步→异步改写对页面侧的实际影响（这是最大的行为风险点）；
5. 指标四：Android 9 设备上双引擎分流是否真的不会加载 Cefrium 类（官方说靠类加载器隔离，
   需实测 `ClassNotFound` 而非崩溃）。

只有 1–5 都过，才值得继续往 25 处调用点铺开。
### 五之二、2026-12-04 实测：放弃 Android 8/9 也躲不掉的两条硬约束

**约束 A：Cefrium 的 minSdk 29 是 Chromium 自己的地板，不放弃 Android 8/9 就必须双引擎。**
所以「保住 8/9」不是可选项，而是强制形态：Android 10+ 走 Cefrium，8/9 继续用系统 WebView。
两条渲染路径都要维护，4 个 JS 桥要写两套实现（WebView 同步 / Cefrium 异步）。

**约束 B（本轮新发现，比 A 更疼）：Cefrium 的 AAR 全是 Java 25 的 class 文件，
而本项目 AGP 8.6.1 自带的 R8 8.6.27 读不了。**

实测方法与结果（可复跑，脚本在 `D:/dsh-native-chat-validation/cefrium-probe/`）：

| 步骤 | 做法 | 结果 |
|---|---|---|
| 1 | 用 javac 编一个普通类（major 61），把 header 的 major 逐档改成 65/66/67/68/69 | 得到 5 份合成 class |
| 2 | 用 **R8 8.6.27**（AGP 8.6.x 配套）`D8 --output` 处理 | major **65/66/67 通过**；**68 失败**、**69 失败**，报 `IllegalArgumentException: Unsupported class file major version 69` |
| 3 | 用 **R8 9.5.34**（最新稳定线）处理同一个 major 69 | **通过，产出 classes.dex** |
| 4 | 在真实工程上强制 R8 9.5.34（init script `force 'com.android.tools:r8:9.5.34'`），跑 `:app:dexBuilderDebug` | **BUILD SUCCESSFUL**（6m11s），项目现有类照常 dex |

含义：
- Cefrium 官方说「字符集来自 Chromium，0.23.0 里 32,292 个类有 32,100 个是 class-file
  major 69（Java 25）」。按第 2 步，AGP 8.6.1 的默认 R8 **在 dex 阶段就会整条失败** ——
  这跟「用 JDK 25 编译」是两件事：即使 Cefrium 放在独立 Gradle build 里产出 AAR，
  最终打进 APK 时仍是**主工程的 D8/R8** 去做 dex。
- 第 3/4 步说明有一条不必升 AGP 的路：**把主工程的 R8 强制到 9.5.34**。
  但这是绕过 AGP 官方配套版本组合的做法，需要自己承担兼容性风险，
  且 AGP 8.6.1 + R8 9.x 不属于官方测试过的组合（第 4 步只证明「现有类能 dex」，
  尚未证明「含 major 69 的类能 dex」，因为注入 major69.jar 的那次试验
  dexBuilderDebug 被判定 UP-TO-DATE、jar 没真正进入输入，**该项未验证**）。

**本机工具链现状（2026-12-04 实测）**

| 需要 | Cefrium 要求 | 本机现状 |
|---|---|---|
| JDK | 25 | **只有 17**（`jdk-17` / `17.35-tem`），需下载 |
| Gradle | 9.7.1 | 9.2.1 / 9.3.1 / 9.5.0，需下载 |
| AGP | 9.4 | 缓存里有 8.5.2 / 8.6.1 / 8.13.1 / 9.1.1 / 9.3.1，**无 9.4** |
| compileSdk | 37 | **有 `android-37.0`**（Platform.Version=17 / ApiLevel=37.0），这一项已满足 |
| NDK | — | 26.1.10909125 / 28.2.13676358 |

**结论（写给决策用）**：C 路线在「技术上能走通」，但代价是
①必须双引擎（因为 minSdk 29 是死线）；②必须动 dex 工具链（升 AGP 9.4 或强推 R8 9.x）；
③每架构 +90 MB；④4 个桥 + 25 处 evaluateJavascript 双实现；⑤LGPL 义务。
其中 ② 是**全项目级**影响：它改变的是所有构建的产物生成方式，不只是浏览器模块。
### 五之三、2026-12-04 用户决策：只做 Android 10+，特殊版本按 debug 那套逻辑分发

> **用户原话**：「要不这样吧，就只做安卓10以上，然后把内置web view内核作为一个特殊版本，跟之前debug版一样的逻辑分发」

这条决策把方案从「双引擎共存」改成「两个独立产物」，复杂度大幅下降：

| | 普通包（现有） | 特殊包（新增） |
|---|---|---|
| minSdk | 26 | **29** |
| 内核 | 系统 WebView | **Cefrium 自带 Chromium 158** |
| 分发 | Release 常规资产 | 独立资产，按 debug 那套逻辑（不进自动更新索引） |

这样**不需要**类加载器隔离、不需要在同一个 APK 里塞两套桥 —— 每个包只有一套内核、一套桥实现。

### 五之四、决定性负面结果：AGP 8.6.1 无法 dex Cefrium（强制 R8 也不行）

上一节留了一个「未验证」格子：AGP 8.6.1 + 强制 R8 9.5.34 能否 dex 含 major 69 的真实输入。
本轮补测，结论是**不能**：

| 试验 | 工程 | 做法 | 结果 |
|---|---|---|---|
| 1 | `_poc/r8probe`（AGP 8.6.1 最小工程） | 把含 major-69 class 的 jar 放进 `app/libs`，直接 `assembleDebug` | **FAILED**：`desugarDebugFileDependencies` → `D8: IllegalArgumentException: Unsupported class file major version 69` |
| 2 | 同上 | 加 init script `force 'com.android.tools:r8:9.5.34'` 后重跑 | **仍 FAILED**，同一条 `desugarDebugFileDependencies` 报错 |

要点：AGP 在 dex 之前还有一道 **desugar**（`desugarDebugFileDependencies`），它用的 D8 不是
buildscript classpath 上那个可被 `resolutionStrategy.force` 换掉的 R8 —— 换不掉。
所以「强制 R8 9.x 绕过 AGP 升级」这条路**不成立**，必须升 AGP。

这也顺带说明：**独立 Gradle build 不能当作绕开字节码版本约束的手段**。特殊包无论怎么隔离，
只要它的 APK 由 AGP 8.6.1 产出，就 dex 不了 Cefrium。

### 五之五、由此确定的实施形态

特殊包必须是**独立的 Gradle build**，且用满 Cefrium 要求的工具链：

```
dsh-android/                  <- 主工程不动：AGP 8.6.1 / JDK 17 / minSdk 26 / WebView
  app/
  cefrium-shell/              <- 新增独立 build：AGP 9.4 / Gradle 9.7.1 / JDK 25 / compileSdk 37 / minSdk 29
    settings.gradle           <- 自己的仓库声明与 wrapper
    app/                      <- 共享主工程源码（sourceSets 指过去），换掉浏览器层实现
```

已在本机备好并在 `_poc/cefrium-poc` 上跑通的工具链（实测）：

| 组件 | 版本 | 状态 |
|---|---|---|
| JDK | Microsoft OpenJDK **25.0.5.1+2** | 已下载并 `java -version` 确认 |
| Gradle | **9.7.1** | 已下载；`--version` 输出 Gradle 9.7.1 |
| AGP | **9.4.1** | 通过 pluginManagement 解析（google maven 可达，19 MB/s） |
| compileSdk | **37** | 本机 `android-37.0` 在位 |
| Cefrium | **0.23.0** | 坐标 `com.cefrium:cefrium-sdk:0.23.0` + `id 'com.cefrium' version '0.23.0'` |

**已知阻塞（当前唯一）**：`maven.cefrium.com` 下载速度实测约 **40~73 KB/s**，
而三个必需产物合计 **224 MB**（sdk-core 42,915,662 + native-libre-arm64-v8a 90,409,924 +
native-codecs-arm64-v8a 91,146,588），完整拉一轮约需 60~90 分钟，且中途会因
`SSL peer shut down incorrectly` 断开，需要 `curl -C -` 断点续传。

这意味着：**特殊包在本机构建是可行的，但首次依赖拉取很慢**，CI 上大概率同样慢
（除非自建 Maven 代理或把 AAR 缓存进构建缓存）。

**镜像实测对比（2026-12-04，同一网络）**：

| 源 | 实测速率 | 224 MB 预计耗时 |
|---|---|---|
| `maven.cefrium.com` | **11 KB/s**（首个 40s 采样 73 KB/s，随后掉到 11 KB/s） | ~5.6 小时 |
| `codeberg.org/api/packages/cefrium/maven` | **59 KB/s** | ~63 分钟 |

Codeberg 的 Maven 注册表只镜像最新版（0.23.0 正是最新），因此特殊包构建应优先用它。
拉取脚本带 `-C -` 断点续传与 8 次重试，实测中途会 `SSL peer shut down incorrectly`。
### 五之六、POC 实跑结果：体积代价的**实测**数字（2026-12-05）

隔离验证工程 `D:/dsh-native-chat-validation/_poc/cefrium-poc`（**不属于本仓库**）已构建成功。
工具链：JDK 25.0.5.1+2 / Gradle 9.7.1 / AGP 9.4.1 / compileSdk 37 / minSdk 29 / arm64 单 ABI。

**一个「空白 Activity + Cefrium」的 APK 有多大**：

| 构建类型 | 字节数 | 构成 |
|---|---|---|
| debug | **199,461,225**（190 MB） | libcef.so 原始 214.9 MB（APK 内压缩后 99.0 MB）、dex 20 个共 80.2 MB、其余 19.5 MB |
| release + R8 + 资源压缩 | **154,772,494**（148 MB） | libcef.so **91.1 MB**、dex 10 个共 **46.6 MB**、资源/资产 16.7 MB |

关键结论：**即使 R8 全开，单 arm64 的内核本体也要 148 MB**。其中：
- `libcef.so` 是硬成本（Chromium 本体，压缩不动）；
- **dex 46.6 MB 是意外的大头** —— Cefrium 的 `classes.jar` 解包后 **120 MB**，
  里面是 Chromium 的 Java 层（32,292 个类）。R8 已经砍过一轮，仍剩 46.6 MB。
  注意：本 POC 的 proguard 规则里有一条 `-keep class com.cefrium.** { *; }`，
  为保 JNI 反射安全而保守全留；正式接入时可以收紧，dex 还有下降空间，但量级不会变。

**换算到本项目的特殊包**（arm64 单 ABI）：

| 组合 | 估算字节数 | 说明 |
|---|---|---|
| 主工程 noruntime (24,843,452) + Cefrium (154,772,494) | **≈ 180 MB** | 两边的 dex/res 不能简单相加，实际略小 |
| 主工程 full (155,038,341) + Cefrium | **≈ 290 MB** | full 里已含 ~130 MB runtime.zip |

对比现状：主工程 arm64 release-noruntime 是 **24.8 MB**，full 是 **155 MB**。
也就是说特殊包至少是普通包的 **7 倍**。这是「自带内核」的真实价格，不是估算。

**构建过程中撞到并解决的三处（对正式接入有用）**：
1. `appComponentFactory` 冲突：`androidx.core` 写 `CoreComponentFactory`，Cefrium 写
   `CefriumAppComponentFactory`，必须在 `<application>` 上加
   `tools:replace="android:appComponentFactory"` 并显式指定 Cefrium 的工厂 ——
   否则 renderer 子进程会去读 files/prefs 然后崩。
2. `material` 与 `lottie` 必须显式声明：sdk-core 的 POM 把它们标成 `runtime` 作用域，
   但它的布局里用了 `material_dynamic_*` 颜色与 `lottie_rawRes`/`lottie_colorFilter` 属性，
   编译期解析不到就会 `mergeResources` 报一堆 not found。
3. R8 需要 `protobuf-javalite`：sdk-core 里有 Cardboard 的 proto 类引用它，
   缺了 release 构建会在 `minifyReleaseWithR8` 报 Missing class 直接失败。

**尚未做**：没有在设备上跑起来（本机两个可用设备：PLZ110 是真机、emulator-5554 是共享模拟器，
都未经授权占用）。所以「冷启动到首帧」「CSS.supports 实测」这两项**仍未验证**。
### 五之七、POC 上机实测（2026-12-05，emulator-5554 / dsh36 / x86_64 / Android 16）

**结论先行**：**渲染链路与 CSS 能力全部通过；但 Cefrium 0.23.0 启动时必崩，暂不可发布。**

#### 通过的部分（这是「自带内核能解决旧 WebView 问题」的直接证据）

探针页 `file:///android_asset/probe.html` 在 Cefrium 内执行并把结果写进 `document.title`，
由 `setOnTitleChangedListener` 打到 logcat（`PROBE_LOG`）。实测返回：

```json
{"ua":"Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.8127.18 Cefrium/1.0 Mobile Safari/537.36",
 "has":true, "colorMix":true, "positionAnchor":true, "anchorFunc":true,
 "dvh":true, "backdrop":true, "container":true, "viewTransition":true,
 "offscreen":true, "wasm":true, "devicePixelRatio":2.625, "screen":"411x785"}
```

对照本项目真实的兼容痛点（Chrome 85 门禁下 85–124 的 CSS 静默降级）：
`:has()` 需 105、`color-mix()` 需 111、`anchor-name`/`position-try` 需 125 ——
**这一份内核实测三项全部为 true**，等于把用户端内核直接抬到 Chromium 158。

引擎自报：`Cefrium.initialize=true version=0.23.0 chromium=158.0.8127.18`。

#### 没通过的部分（阻断发布）

每次启动都会在引擎起来 ~2 秒后炸掉：

```
F libc: Fatal signal 5 (SIGTRAP) in tid (AudioThread), pid (.dsh.cefriumpoc)
F DEBUG: Abort message: 'Failed to find class static method
        createAudioManagerAndroid (J)Lorg/chromium/media/AudioManagerAndroid;'
```

已排除的原因（逐条实测，不要重复走）：
| 假设 | 验证方式 | 结果 |
|---|---|---|
| R8 把类/方法裁掉 | debug（minifyEnabled=false）同样崩 | 排除 |
| 打包漏了类 | `dexdump` 在 `classes19.dex` 找到 `createAudioManagerAndroid (J)Lorg/chromium/media/AudioManagerAndroid;`，`PRIVATE STATIC` | 排除 |
| 没调 `Cefrium.initialize()` | 补 `PocApp.onCreate → Cefrium.initialize(this)`，日志确认返回 true | 已修，但仍崩 |
| 引擎变体（codecs vs libre）不匹配 | 两种引擎各测一次（`cefrium-native-codecs-x86_64` / `cefrium-native-libre-x86_64`） | 均崩，同一 Abort |
| debug 包启动太慢被 ANR 打断 | `cmd package compile -m speed -f` 预编译后仍崩 | 排除（ANR 是另一个独立现象） |

补充观察：崩溃信号发出后进程并未立刻死，页面仍能加载并回传探针结果，
约 20 秒后进程消失。所以「能渲染」和「能稳定用」是两件事，不能拿前者当结论。

#### 上机得到的其他数字

- x86_64 debug APK **213,210,789 B**（libcef.so 原始 243.2 MB）；
  release **164,924,370 B**（R8 + 资源压缩）。
- 冷启动（预编译后、release）：`loading=true@1.98s`、首帧标题 `@9.9s`、`loading=false@11.7s`；
  debug 未预编译时启动超过系统阈值会 ANR（`failed to complete startup`）。

#### 对「发给旧浏览器用户」的建议

1. **不要发 Cefrium 特殊包** —— 现在是必崩，发出去只会更糟。
2. 这批用户当下可用的路径是已有的「**用系统浏览器打开**」出口 + 让用户装一个现代浏览器
   （Chrome / Edge / Firefox / Cromite 的 APK 都能装，不依赖系统 WebView 能不能升级），
   这条今天就能用，零改码。
3. 若要继续走自带内核：等上游修这个 JNI 查找问题，或试更早版本（0.22.0 及以下未验证）；
   继续投入前必须先在**目标真机**（不是模拟器）复现并确认不崩。
### 五之八、同类项目先例：DSH-APP/DSHA 已经做过，且后来删掉了（2026-12-05 核实）

`DSH-APP/DSHA`（GitHub 3,847 stars，**MIT**，包名 `dsh.android.client`）是同类里最成熟的一支。
它在 **v1.2.0-rc1.4** 里真的做过「自带内核」，用的**不是 Cefrium 而是 GeckoView**，
并且有真机证据；到 **build209 又把整条线删了**。两条都值得记。

#### 他们怎么做的（可直接读的代码）

| 位置（tag `v1.2.0-rc1.4`） | 内容 |
|---|---|
| `app/build.gradle` | `low` product flavor：`minSdk 23`、`versionName '1.2.0-rc1.4low'`、`lowImplementation 'org.mozilla.geckoview:geckoview-arm64-v8a:143.0.20251003115653'` |
| `app/src/low/java/.../ui/GeckoPreviewActivity.java` | 346 行，完整网页宿主：token→Cookie 鉴权、返回、桌面 UA、文件选择上传、错误重试、全屏 |
| `app/src/low/java/.../ui/PreviewFallback.java` | 旧系统/低版本 WebView 自动切 Gecko，配置页也可手动开启 |
| `app/src/main/assets/web-integration/{manifest.json,content.js,page.js,blob.js,compat.js}` | 页面侧 WebExtension，靠 **Port 消息**与原生通信 |
| `app/src/low/AndroidManifest.xml` | `requestLegacyExternalStorage` + 存储权限 `maxSdkVersion=29` |
| `docs/evidence/rc1.4-functional/gecko-live.png` + `gecko-live-*.log` | 真机跑通留证 |

关键 API 形态（纠正本项目早期调研的一处判断）：GeckoView 确实没有 `addJavascriptInterface`，
但他们用 **WebExtension + Port** 把它补上了 ——
`runtime.getWebExtensionController().ensureBuiltIn("resource://android/assets/web-integration/", "dsha-page@dsh.client")`，
原生侧 `setMessageDelegate`/`PortDelegate` 收发 JSON（`{"type":"back","id":...}`）。
也就是说「GeckoView 没法接 JS 桥」不成立，只是要换一套接法。

#### 代价（他们自己量的）

low 版 APK **303,522,074 字节（289.46 MiB）**，只出 arm64-v8a，Android 6+。
他们文档写明 Gecko 143 是「面向旧系统的固定版本，后续新内核不再支持 Android 6/7，
不能承诺与新版浏览器具有相同更新周期」。

#### 然后他们放弃了

`docs/releases/build209-changes.zh.md` 原文：

> 放弃 Android 10 及以下：**删除 low / GeckoView 兼容线**，最低 Android 11（API 30），仅 arm64-v8a。

现行 `docs/browser-engines.md` 写得很干脆：「单 Standard 变体没有备用网页内核」，
`openGeckoAfterWebViewFailure` 在 Standard 里直接返回 false，失败只提示升级系统 WebView 或外部浏览器打开。
仓库里保留了 `docs/android-low.md` 作为历史记录，并明确标注「不再可构建、不再受支持」。

**没有找到他们公开的删除理由**（build209 说明只有那一行）。可确认的只有：他们做成了、验过了、
然后主动砍掉并放弃 Android ≤10 —— 这与「维护成本 + 289 MB 体积 + Gecko 冻结版本」的方向一致，
但**这是推测，未取证**。

#### 对本项目的含义

1. 「同类项目做过浏览器内核」属实，**是 GeckoView 不是 Cefrium**，代码在 `DSH-APP/DSHA` tag
   `v1.2.0-rc1.4`，MIT 许可可直接参考移植。
2. 他们踩过的坑（WebExtension 桥、legacy storage、低版本 NDK 重编 proot、旧系统权限）
   我们都会再踩一遍；照抄这一套比继续啃 Cefrium 的崩溃更省时间。
3. 但成熟项目最终选择「不背这个包袱」也是重要信号：若只为少数无法升级的用户，
   先评估用户占比与「引导装现代浏览器」的转化，可能比维护两条渲染路径划算。
### 五之九、Cefrium 与 GeckoView 对照实测（2026-12-05，同一台模拟器）

**结论：三项全输或持平，Cefrium 不值得继续投。**

口径：同一个 emulator-5554（dsh36 / x86_64 / Android 16）、同一张探针页
（`probe.html`，结果写 `document.title` 再打 logcat `PROBE_LOG`）、同一个空壳 Activity、
同一个 AGP 9.4.1 / Gradle 9.7.1 / JDK 25 / compileSdk 37 / minSdk 29，两边都先
`cmd package compile -m speed -f` 预编译再启动。

| 指标 | Cefrium 0.23.0（Chromium 158） | GeckoView 143.0.20251003115653 |
|---|---|---|
| **arm64 release APK**（空白壳） | **154,772,494 B**（147.6 MiB） | **85,536,470 B**（81.6 MiB） |
| x86_64 debug APK | 213,210,789 B | 114,084,743 B |
| 引擎 .so 原始体积 | libcef.so 214.9 MB（arm64）/ 243.2 MB（x86_64） | libxul.so 158.1 MB（x86_64） |
| dex | 20 个共 80.2 MB（release 里 46.6 MB） | 5 个共 13.4 MB |
| 启动：第一次 loading 回调 | 1.98 s | 10.6 s |
| 启动：首帧 / 标题 | 9.9 s（随后进程死亡） | 12.9 s（firstPaint 13.1 s） |
| **稳定性** | **✗ 每次启动必崩**（AudioThread，见五之七） | **✓ 存活，30 s+ 稳定** |
| 稳态 PSS | 峰值 170,833 KB 后崩溃（无稳态） | 187,187 KB（RSS 322,716 KB） |
| `:has()` / `color-mix()` | ✓ / ✓ | ✓ / ✓ |
| `position-anchor` / `anchor()` | ✓ / ✓ | **✗ / ✗** |
| `viewTransition` | ✓ | **✗** |
| 其它（dvh/backdrop/container/OffscreenCanvas/WASM） | 全 ✓ | 全 ✓ |

#### 读法（别把这几行读错）

1. **体积**：Cefrium 比 GeckoView 大 **约 69 MB**（arm64 release）。原因是 Java 层：
   Cefrium 的 Chromium Java 类打包后 dex 46.6 MB，GeckoView 的 8.4~13.4 MB。
   引擎本体（libcef 214.9 MB vs libxul 158.1 MB）也是一边大。
2. **启动**：这一栏**不能算 Cefrium 赢**。它的 1.98 s 只是「开始加载」，9.9 s 出标题后进程就死了；
   GeckoView 是 10.6 s 开始、13.1 s 首帧、**之后一直活着**。崩溃前的耗时不构成可用性证据。
3. **内存**：Cefrium 的 170 MB 是**崩溃前的瞬时峰值**，不是稳态；GeckoView 的 187 MB 是稳定值。
   两者量级相近（都在 170~190 MB），谁也不占明显优势。
4. **能力**：唯一实质差别是锚定定位与 View Transitions —— GeckoView 没有 `anchor-name`/`position-anchor`。
   本项目已有 `assets/android-plugins/chat-anchor-fallback/`（只在 `CSS.supports('position-anchor')===false` 时接管），
   也就是说这一项**已有现成兜底**，不构成阻断。

#### 判定

- 继续投 Cefrium 的理由只剩下「API 更像 WebView」（`evaluateJavaScript`、`addDocumentStartJavaScript` 现成）。
- 但代价是 **+69 MB、启动必崩、上游 0.23.0 未修**；而 GeckoView 的 API 差异
  （WebExtension + Port 桥）**已有 MIT 许可的完整参考实现**（`DSH-APP/DSHA` 的 346 行 + 5 个扩展文件）。
- 因此：**停止在 Cefrium 上加码**。若要做特殊包，走 GeckoView，照 DSHA 那套改。

> 证据边界：单台模拟器、空壳 App、debug 包预编译后计时；真机与实装 App 的绝对耗时会不同，
> 但「Cefrium 崩 / GeckoView 稳」「Cefrium 大 69 MB」这两个相对结论不受影响。
