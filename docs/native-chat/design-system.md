# 原生对话界面设计规范

适用范围：`flutter_ui/lib/src/ui/` 下的原生对话界面（设置页 `ui/settings/` 除外）。
本文是现行规范；`cards-and-motion.md` 描述各组件的具体行为，二者冲突时以本文为准。

## 1. 基本规则

1. **所有尺寸、字号与动效取自设计令牌**：`DshTokens.of(context)`（`flutter_ui/lib/src/theme/dsh_tokens.dart`）。界面代码中不得出现写死的 `BorderRadius.circular(<数字>)`、`Radius.circular(<数字>)`、`fontSize: <数字>`、`Duration(milliseconds: <数字>)` 与 `Curves.*`。门禁测试 `test/design_token_gate_test.dart` 强制执行，没有基线、没有例外。
2. **与动效无关的等待**（「已复制」提示停留、卡帧判定、走马灯停顿）取自 `DshWaits`，同样不得写死。
3. **弹出层只有两种**：快速选择或一眼查看用玻璃浮层，较长内容用底部面板；需要确认的操作用玻璃对话框。不使用 Material 原生对话框与原生底部面板。
4. **卡片、胶囊与内嵌块一律用 `DshSurface`**，不自行拼装 `BoxDecoration`。
5. **减少动态效果**：系统开启时（Android 上由「过渡动画缩放」为 0 触发，即 `MediaQuery.disableAnimations`），`DshTokens.of` 返回的所有过渡时长为 0，循环动画停止；玻璃面板关闭模糊并改用不透明底色。组件不得另行判断，统一经令牌生效。

## 2. 设计令牌

### 2.1 圆角 `radius`

| 令牌 | 值 | 用途 |
| --- | --- | --- |
| `xs` | 6 | 小标签：退出码、状态标签 |
| `sm` | 10 | 内嵌块：终端输出、差异区、代码块；列表行的点按范围 |
| `md` | 16 | 卡片 |
| `lg` | 28 | 玻璃浮层、底部面板顶角、对话框 |
| `pill` | 全圆 | 胶囊、按钮、输入框、顶栏 |

### 2.2 间距 `space`

只用 `s4`、`s8`、`s12`、`s16`、`s20`、`s24`。卡片内边距 `cardPadding`（16），紧凑卡片 `cardPaddingCompact`（12），行间距 `rowGap`（8），分节间距 `sectionGap`（20）。

### 2.3 字号 `text`

| 令牌 | 值 | 用途 |
| --- | --- | --- |
| `panelTitle` | 20 | 浮层、面板、对话框标题 |
| `cardTitle` | 16 | 卡片标题、回合标题、列表主文字 |
| `body` | 15 | 正文、说明 |
| `label` | 13 | 按钮小字、次要说明、面板副标题 |
| `meta` | 12 | 时间、计数、状态标签 |
| `mono` | 13 | 终端、差异、路径（等宽字体） |

字重只用 `regular`（400）与 `strong`（600）。不使用半号。

### 2.4 动效 `motion`

| 令牌 | 值 | 用途 |
| --- | --- | --- |
| `fast` | 150 ms | 按压、颜色与图标切换、箭头旋转 |
| `base` | 240 ms | 行入场、展开收起、内容替换、面板内翻页 |
| `slow` | 360 ms | 浮层、面板、对话框进场 |
| `exitOf(d)` | d × 0.7 | 所有离场 |
| `enter` | `easeOutCubic` | 进场与展开 |
| `settle` | `Cubic(0.34, 1.36, 0.64, 1)`，过冲约 4% | 仅浮层与对话框落定 |
| `exit` / `exitReverse` | `easeInCubic` | 离场，不回弹；作为反向曲线传给框架时用 `exitReverse` |
| `stagger` / `staggerMax` | 40 ms / 6 项 | 依次入场，第 6 项之后同时出现；用 `staggerDelay(i)` |
| `popFrom` | 0.92 | 浮层与对话框起始缩放 |
| `pressScale` | 0.975 | 可点按表面按下时的缩放 |
| `liftScale` | 1.03 | 拖动中的列表项 |
| `rise` / `travel` | 6 / 8 dp | 入场上浮距离 / 浮层移入距离与离锚点间距 |
| `caretBlink` / `shimmer` / `breathe` | 530 / 1400 / 1200 ms | 循环动画周期 |

需要在拿不到 `context` 的位置（静态常量、构造参数默认值）取值时，用 `DshTokens.standard`，并在使用处保证减少动态效果仍然生效。

## 3. 共用组件（`flutter_ui/lib/src/ui/design/`）

| 组件 | 用途与约定 |
| --- | --- |
| `DshSurface` | `card` / `capsule` / `inset` 三种表面。状态（`DshTone`）只改描边与图标颜色，不改底色。可点按时按压缩放并作为一个按钮供读屏，读出其中全部文字。未指定样式的文字在卡片中为 `body`，在内嵌块中为等宽 `mono`。`padding` 与（胶囊的）`height` 可覆盖，用于既有节奏。 |
| `showDshFloatingPanel` | 锚定在某个控件旁的玻璃浮层（默认在下方，`DshPanelSide.above` 在上方）。与锚点同宽，不窄于 280 dp，保持在屏幕内且边距不大于锚点自身的边距。点外部或返回键关闭；同一时刻只有一个浮层。内容行用 `dshStaggered` 依次入场。 |
| `showDshBottomPanel` | 贴在屏幕底部的玻璃浮层，用于从输入区等底部控件打开的菜单（附件、模型、权限、插话 / 排队、文件操作）。动效与规则同上；不带拖动把手。 |
| `showDshSheet` / `DshSheet` | 底部面板，用于较长内容。默认半屏打开，长阅读内容（差异、预览）可用 `initialSize` 开得更高；拖动标题区或在列表顶端继续下拉可改变高度或关闭。标题 20、副标题 13、右上关闭键。 |
| `DshSheetPager` | 面板内翻页：新页自右滑入、旧页淡出，返回方向相反；返回键先退页再关面板；被覆盖的页面保持挂载与状态。 |
| `showDshDialog` / `DshDialog` | 玻璃对话框，居中并压暗背景（深浅色主题都压暗）。按钮在右，主操作在最后，用 `dshDialogAction`；破坏性操作 `destructive: true`（`bad` 色）。表单字段随键盘上移。 |
| `showDshConfirm` | 是 / 否确认的 `DshDialog`，返回 `bool`。 |
| `DshEnter` | 首次出现时上浮淡入（`base` + `enter`），只动绘制；入场期间读屏已可读到。 |
| `DshSwap` | 同一位置内容替换：交叉淡入，高度平滑过渡。 |
| `DshReorderItem` / `dshReorderProxy` | 列表项增删的展开收起；可重排列表的拖动外观（放大与阴影）。 |

玻璃面板内的内容须放在面板内侧的 `Material` 上，点按水波纹才不会被玻璃底色遮住；上述组件已处理，自行组合 `GlassPanel` 时同样遵守。

## 4. 新增界面时

1. 先选组件：弹出内容按第 1 节规则 3 选择浮层、底部面板或对话框；卡片类元素用 `DshSurface`；出现与替换用 `DshEnter` / `DshSwap`。
2. 数值全部取自令牌；令牌中没有合适的值时，先修改本文与 `dsh_tokens.dart`，不要在调用处写死。
3. 测试断言令牌而非字面数值（例如 `DshTokens.standard.motion.base`），并为每条新断言做负对照；动画中途的断言注意帧时序（延迟启动的动画从计时器触发后的下一帧开始）。
4. 外观与动效以模拟器截图与录屏验收：浅色、深色、减少动态效果各一套，动效以录屏逐帧检查为准。
