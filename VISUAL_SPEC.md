# DSH 视觉规范（改界面之前先读）

适用于设置体系（Flutter 设置页、Android 原生设置页）、新手引导、各类弹窗与面板、Web 远程控制台。
目的只有一个：**以后谁来改（人或 AI），界面都长同一张脸，不再越改越杂。**

> 三条总原则
> 1. **只用令牌，不写数字。** 颜色、字号、间距、圆角、时长都从下表的令牌文件取。
> 2. **先复用现有组件，再考虑新写。** 弹窗、页面转场、提示条、按钮、设置行都有统一入口（第 7 节）。
> 3. **拿不准就不加。** 本规范没写的装饰（渐变、发光、额外阴影、彩色底座、emoji、循环动画……）一律不要加。

令牌所在位置：

| 端 | 文件 |
|---|---|
| Flutter 设置 | `flutter_ui/lib/src/ui/settings/settings_ui.dart`（`SettingsType` / `SettingsSpace` / `SettingsRadius`、`settingsThemeData`） |
| Flutter 全局 | `flutter_ui/lib/src/theme/dsh_tokens.dart`（`DshTokens`、`DshMotion`）、`dsh_theme.dart`（`DshPalette` 颜色角色） |
| Flutter 弹窗动效 | `flutter_ui/lib/src/ui/design/dsh_dissolve.dart`、`dsh_popup_route.dart` |
| Android | `res/values/themes.xml`（`?attr/dsh*`、Material 角色）、`res/values/md3_dimens.xml`、`ui/DshDialog.kt` |
| Web | `web-hub/client/src/rhui/tokens.ts`（`--rh-*` 变量与 `.rh-*` 类） |

---

## 1. 红线：不要做的事

| 不要 | 要 |
|---|---|
| 写死颜色（`Color(0x…)`、`#RRGGBB`、`Colors.red`） | 用颜色角色：Flutter `DshPalette.of(context).xxx`，Android `?attr/colorXxx` / `?attr/dshXxx`，Web `var(--rh-xxx)` |
| 写死字号（`fontSize: 15`、`android:textSize="15sp"`） | Flutter `SettingsType.*` 或主题 `textTheme`；Android `?attr/textAppearanceXxx`；Web `var(--rh-fs-*)` |
| 新增字号档位、字重 700/800/粗体 | 字重只用 400 / 500 / 600 |
| 不在 4/8 网格上的间距（5、6、10、14、18…） | 4 / 8 / 12 / 16 / 24 / 32（Android 只有「标题与副标题之间」允许 1–2dp） |
| 自己写圆角数字 | `SettingsRadius.*`、`?attr/dsh*Radius`、`var(--rh-radius*)` |
| 直接 `showDialog`、`showGeneralDialog`、`AlertDialog.Builder`、`MaterialAlertDialogBuilder` | 第 7 节的统一弹窗入口 |
| 设置页里用 `MaterialPageRoute` | `SettingsPageRoute` |
| Android 设置页里 `Toast.makeText` | `notice()`（Snackbar）；页面马上 `finish()` 时才用 Toast |
| 按钮写「确定」「OK」「是」，或用 `android.R.string.ok` / `cancel` | 写动作：保存、应用、删除、重启引擎、去设置；取消统一用应用自己的「取消」 |
| 退场动画缩小、回弹 | 退场一律原地淡出（第 8 节） |
| 背景模糊在某一帧突然出现或消失 | 模糊与压暗随进退场动画逐帧变化 |
| 在玻璃面板（`GlassPanel` / 带 BackdropFilter 的面板）外面套 `Opacity` / `FadeTransition` | 用 `DshPopIn`，玻璃自己淡出（`DshPanelPresence`） |
| 为某一页单独定制主题、按钮样式、配色 | 全部走 `settingsThemeData` / 主题 overlay |
| 加装饰：渐变、发光、额外阴影、彩色图标底座、emoji 图标、角标、循环动画 | 不加。确实需要时先改规范与令牌（第 11 节） |
| 编造成功状态（「已连接」「已同步」但没有真实结果） | 只显示真实结果；拿不准就写「暂时无法确认」 |
| 页面里直接调 `HapticFeedback`，或每次点按都震 | 只用 `InteractionHaptics`，只在第 8 节列出的时刻震 |
| 可点区域小于 48dp | 至少 48dp（显示大小为「紧凑」时也一样，见 `DshDisplayScope.minTargetOf`） |

## 2. 颜色

只有这些角色，不要新增：

| 角色 | Flutter（`DshPalette`） | Android | Web |
|---|---|---|---|
| 页面底色 | `paper` | `?attr/colorSurface`（`dshBg`） | `var(--rh-bg)` |
| 卡片 / 面板 | `surface`、`surfaceRaised` | `?attr/dshSurface`、`dshDialogBg` | `.rh-card` |
| 主文字 | `ink` | `?attr/colorOnSurface` | `var(--rh-text)` |
| 次文字 | `inkSoft`、`inkFaint` | `?attr/colorOnSurfaceVariant` | `var(--rh-text-2)`、`var(--rh-text-3)` |
| 分隔线 / 描边 | `line` | `?attr/colorOutlineVariant` | `var(--rh-border)` |
| 强调（唯一） | `ice` | `?attr/colorPrimary`（`@color/accent`，浅 `#3E5F90` / 深 `#A7C8FF`） | `var(--rh-blue)` |
| 危险 | `bad` | `?attr/colorError` | `var(--rh-red)` |
| 成功 / 警告 | `good` / `warn` | `?attr/dshSuccess` / `?attr/dshWarning` | `var(--rh-green)` / `var(--rh-orange)` |

- 操作强调色统一。设置目录的图标和浅色底座按功能区分：模型与连接用蓝，插件与外观用紫，扩展与权限用绿，容器与备份用琥珀，关于用中性色。分类不改变正文、开关和危险操作的语义颜色。
- 深浅色由主题切换，代码里不判断 `brightness` 去选颜色（唯一例外：第三方品牌图标，如 Telegram 的品牌蓝）。

## 3. 文字

**Flutter 设置（`SettingsType`，行高 1.4）**

| 用途 | 字号 / 字重 |
|---|---|
| 大数字（用量等） | 28 / 600 |
| 页面标题、弹窗标题 | 20 / 600 |
| 行标题 | 16 / 600（`titleMedium`） |
| 正文 | 16 / 400 |
| 副标题、说明 | 14 / 400 |
| 按钮 | 14 / 600 |
| 分组标题 | 13 |
| 脚注、计数、时间 | 12 |

**Flutter 对话界面与玻璃面板（`DshTokens.text`）**：28 / 20 / 16 / 15 / 13 / 12 / 11（display / panelTitle / cardTitle / body / label / meta / caption），不要混用设置字阶。

**Android**：只用主题字级。页面与弹窗标题 `TitleLarge`；行标题 `BodyLarge`；正文与取值 `BodyMedium`；副标题 `BodySmall`；按钮 `LabelLarge`。

**Web**：20 / 16 / 14 / 14 / 12（`--rh-fs-h1` / `h2` / `h3` / `body` / `label`），统计数字 28，等宽 12。

## 4. 间距

- 一律 4/8 网格：4、8、12、16、24、32。
- Flutter 设置：`SettingsSpace.xs…xxl`；页面左右 16（宽屏 24），内容最宽 840。
- Android 设置：行左右 `@dimen/md3_item_padding_h`（16），卡片间距 `md3_card_gap`（12），首张卡距顶栏 8，单行 56 / 双行 72，分隔线左缩进 64。
- 标题与副标题之间允许 1–2dp，其他地方不允许。

## 5. 圆角

| 用途 | 值 | Flutter | Android | Web |
|---|---|---|---|---|
| 卡片、分组 | 16 | `SettingsRadius.l` | `?attr/dshCardRadius`（`md3_card_radius` 同为 16） | `var(--rh-radius)` |
| 输入框、小控件、图标底座 | 12 | `SettingsRadius.m` | `?attr/dshControlRadius` | `var(--rh-radius-sm)` |
| 弹窗面板 | 28 | `SettingsRadius.xl` | `?attr/dshDialogRadius` | 28 |
| 按钮 | 胶囊 | `StadiumBorder` | `?attr/dshButtonRadius`（高 40 → 20） | `var(--rh-radius-pill)` |

## 6. 尺寸

- 可点区域 ≥ 48dp。
- 按钮高 40（Android 弹窗按钮最小高 48）。
- 设置行图标底座 40×40。
- 弹窗宽度 min(屏宽 − 48, 360)，内边距 24（Android 20）。
- 对话列表底部的账号行只是设置入口：头像 28、名字 14、状态 12，不要再做成大卡片。

## 7. 组件：必须走的统一入口

**Flutter**

| 需要 | 用 |
|---|---|
| 进入设置子页 | `Navigator.push(SettingsPageRoute(builder: …))` |
| 设置页骨架 | `SettingsDetailPage`；零散的行交给 `groupSettingsRows()` 自动分组成卡片 |
| 设置弹窗 | `showSettingsDialog` + `SettingsDialogSurface` |
| 确认 / 危险确认 | `showSettingsConfirm(..., danger: true)`（危险按钮 `settingsDangerStyle`，红色） |
| 单选 | `showSettingsChoice` |
| 告知 | `showSettingsNotice` |
| 对话界面里的弹窗与面板 | `showDshDialog`、`showDshConfirm`、`showDshFloatingPanel`、`showDshBottomPanel`（内容用 `GlassPanel`） |
| 页面内提示 | `ScaffoldMessenger.showSnackBar` |

**Android**

| 需要 | 用 |
|---|---|
| 弹窗（含确认、危险确认、单选、自定义内容） | `DshDialog(this).title().message()/body().positive(label, destructive = …).negative().neutral().choices()` |
| 页面内提示 | `notice()`（`ThemedActivity`，Snackbar） |
| 新设置页 | 继承 `ThemedActivity`，`usesSettingsBackground = true`；行布局照抄现有行（`md3_item_*`、图标底座 `bg_md3_icon_chip`、右侧取值 + `ic_chevron`），卡片用 `?attr/dshCardRadius` |
| 新引导页内容 | 放进 `ui/FitScaleLayout`（一屏放不下时整体缩小到最多 80%，再不够才滚动） |
| 页面转场 | 主题里的 `Animation.Dsh.Settings`，不要单页 `overridePendingTransition` |

**Web**：按钮 `.rh-btn`（高 40）；卡片 `.rh-card`；弹窗 `.rh-dialog-scrim` + `.rh-dialog-panel` + `.rh-dialog-title`，关闭时加 `is-closing`，等淡出结束再回调（参考 `DeviceDeleteDialog.ts`）。

## 8. 动效

| 场景 | 时长 | 曲线 / 做法 |
|---|---|---|
| 按压、颜色、图标变化 | 150ms（`motion.fast`） | `easeOutCubic` |
| 行进场、展开折叠、内容切换 | 240ms（`motion.base`） | `easeOutCubic` |
| 弹窗、面板进场 | 360ms（`motion.slow`） | 从 92% 轻弹到原大小（`settle` = cubic(.34, 1.36, .64, 1)）+ 淡入 |
| **弹窗、面板退场** | **200ms（`DshDissolve`）** | **原地淡出：大小与位置停在退场开始那一刻，先快后慢；不缩小、不回弹** |
| 设置页切换 | 进 300 / 出 210ms | 共享 X 轴：新页从右侧滑入 + 淡入（Flutter 24px，Android 6%）；被盖住的页只后退一点、不淡出 |
| 背景模糊与压暗 | 跟随弹窗进退场 | Flutter σ 0→16，Android 0→24dp，Web 0→8px；逐帧变化 |

- 「回弹」只用于面板落位、完成勾、胶囊出现，其他地方不用。
- 退场一律不比进场长；不新增超过 360ms 的转场。
- 系统开启「减少动态效果」时：时长为 0，模糊关闭，改用不透明底。
- 循环动画（呼吸、闪烁）只保留已有的几处，不再新增。

### 触感反馈（震动）

只通过 `flutter_ui/lib/src/ui/interaction_haptics.dart`（`InteractionHaptics`）调用，不在页面里直接写 `HapticFeedback`。只在「确实发生了」的那一刻震一下；系统关掉触感时自然不震。

| 时刻 | 强度 | 方法 |
|---|---|---|
| 长按改变形态（顶部卡片 ↔ 图标）、长按打开发送选项 | 中（`mediumImpact`） | `deckFolded`、`deliveryChoiceOpened` |
| 拖动、滑动经过一个档位：换到另一张卡片、图标转盘每过一格、思考强度每过一档 | 选择（`selectionClick`），每档一次 | `deckStepped`、`effortStepped` |
| 展开或收起工作区：工作区菜单打开、会话列表里的工作区分组折叠或展开 | 选择 | `workspaceToggled` |
| 选中立即生效的选项：模型、工作区、深浅色、模式 | 选择 | `optionChosen`、`modeSelected` |
| 发送被接受、进入编辑 | 轻（`lightImpact`）/ 选择 | `sendAccepted`、`editEntered` |

- 不震：普通点按、只是浏览（展开说明、翻看分组）、拖动没跨过档位、重复选中同一项、界面重建。
- `InkWell` / `ListTile` 的长按系统已经会震，不要再叠一次。
- 新的震动时刻先加到 `InteractionHaptics`，写清「什么时候震、什么时候不震」，再在页面里调用。

## 9. 文案

- 按钮写动作，主操作放在行尾；取消在主操作左边。
- 危险操作：红色主按钮，正文写清后果（删掉什么、能不能恢复）；Web 弹窗默认焦点落在「取消」。
- 状态如实：没有真实结果就不显示成功；未知写「暂时无法确认」，失败写下一步能做什么。
- 一句话说清，不用感叹号和 emoji。

## 10. 显示大小与适配

- 「显示大小」紧凑 90%（默认）/ 标准 100% / 宽松 110% 是全应用同一项（Flutter：个性化主题 → 显示大小；Android：外观 → 显示大小；同一份存储 `native_chat_ui/displaySize`）。保留用户已选档位。
  - Android 原生页在 `ThemedActivity.attachBaseContext` 里按密度缩放（`DisplaySize.kt`），网页壳和终端不跟随。
  - Flutter 用 `DshDisplayCanvas` 整体缩放。
  - 新页面不要自己再乘系数。
- 「页面缩放」只管网页（浏览器缩放），与上面无关。
- 引导页必须能在大字体、大显示大小的手机上一屏看完：内容放进 `FitScaleLayout`，不要把关键按钮放进会滚出屏幕的区域。

## 11. 需要新东西时

1. 先确认现有令牌和组件确实不够用。
2. 把新令牌加进令牌文件（见开头的表），三端都有就三端一起加。
3. 更新本文件对应小节。
4. 让守卫测试认识它（第 12 节）。
5. 再在页面里使用。

**不要在页面里就地写一个「临时」的值。**

## 12. 自动检查（改完必须跑）

| 命令 | 检查什么 |
|---|---|
| `cd flutter_ui && flutter test test/visual_spec_guard_test.dart` | Flutter 设置目录：无写死字号、圆角、颜色；间距在 4/8 网格；字重只有 400/500/600；不直接调 `showDialog` / `showGeneralDialog`；设置页不用 `MaterialPageRoute`；按钮不写「确定」；震动只走 `InteractionHaptics` |
| `cd flutter_ui && flutter test test/chat_touch_feedback_test.dart` | 顶部卡片长按、滑动、图标转盘、工作区展开的震动时机；图标间距；工作区菜单只有一层边框 |
| `cd flutter_ui && flutter test test/popup_dissolve_test.dart` | 弹窗、面板退场：大小不变、只淡出、半途关闭不跳变；玻璃外层不套淡出 |
| `node --test app/src/test/visual-spec-guard.mjs` | Android 设置类布局：无写死字号和颜色、间距在网格上（标题副标题 1–2dp 除外）；Material 默认弹窗、Toast、系统「确定/取消」的数量只减不增，新文件不许出现；弹窗窗口动画仍是「轻弹进、淡出退」；Web 弹窗退场不缩放 |

守卫测试里的「旧代码基线」（还没改完的老页面）只允许变少。改掉一处就把基线数字调小；**不要为了让测试通过去调大基线。**
