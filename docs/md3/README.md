# Material 3 官方规范（本仓库的强制依据）

本页记录仓库的 Material 3 Views 实现约定；官方规范以原文为准，不在 PR 中复制整套文档。

- [Material Components for Android 1.14.0](https://github.com/material-components/material-components-android/tree/1.14.0/docs)
- [Material 3 颜色角色](https://m3.material.io/styles/color/roles)
- [Android Views 动态配色](https://developer.android.com/develop/ui/views/theming/dynamic-colors)
- [Material 3 单选](https://github.com/material-components/material-components-android/blob/1.14.0/docs/components/RadioButton.md) · [对话框](https://github.com/material-components/material-components-android/blob/1.14.0/docs/components/Dialog.md)

---

## 一、硬性规则（不可协商）

1. **只用官方组件。** 每一处 UI 都必须是 `com.google.android.material.*` 里的控件；
   不允许自绘卡片、自绘圆角、自绘按钮、自绘输入框、自绘开关。
   官方没有提供「设置行」这类复合控件时，用
   `MaterialCardView` + 行容器 + `MaterialDivider` 组合——这是官方文档里的做法，
   不是「自己拼」。

2. **颜色只用主题属性。** 代码与布局里只写 `?attr/colorPrimary` /
   `?attr/colorSurface` / `?attr/colorOnSurfaceVariant` 这类语义属性，
   不写死 `#RRGGBB`，也不直接引用 `@color/xxx`（设计令牌除外，且令牌本身要映射进主题）。

3. **系统动态取色走官方 API。** 本项目在 Application 中注册：
   在 `Application.onCreate()` 里调用
   `DynamicColors.applyToActivitiesIfAvailable(application, options)`，
   由 `onActivityPreCreated` 套用覆盖层。
   Activity 不应在动态色覆盖层之后重置主题，否则可能抹掉颜色。
   Google 的 `setContentBasedSource` 是官方支持的内容色 API，但它不是系统壁纸 Monet，
   且 1.14.0 的公开 DynamicColors API 在 Android 12 以下不可用。本项目为兼容
   API 26+，用官方 Material Color Utilities 预生成浅/深色预设 overlay。

4. **形状与字号用令牌。** 圆角走 `shapeAppearanceCorner*`，字号走
   `?attr/textAppearance*`（DisplayLarge…LabelSmall）。不手写 `textSize="15sp"`。

5. **深浅色靠资源限定符。** 只维护一个应用主题 ID `Theme.Dsh`；
   `values` 和 `values-night` 以 Material 3 Light/Dark 资源限定符提供明暗变体。
   禁止再造 `Theme.Xxx.MD3` 这类副本主题（副本必然漏映射色阶）。

6. **可点击元素必须有 MD3 反馈。** `?attr/selectableItemBackground` 或
   组件自带 ripple；不允许出现点了没反应的「死控件」。

7. **对话框用 `MaterialAlertDialogBuilder`**，不使用平台 `AlertDialog.Builder`。

8. **完整性优先。** 一个页面要么整体按规范做完，要么不要动；
   不允许「一半原生一半自绘」的混合状态。

---

## 二、本仓库的落地对照表

| 场景 | 必须使用 | 官方文档 |
|---|---|---|
| 页面顶栏 | `MaterialToolbar`（navigationIcon + title） | `components/TopAppBar.md` |
| 分组容器 | `MaterialCardView`（`?attr/colorSurfaceContainer`、`shapeAppearanceCornerLarge`） | `components/Card.md` |
| 行分隔 | `MaterialDivider`（`dividerInsetStart` 对齐文字起点） | `components/Divider.md` |
| 开关 | `MaterialSwitch` | `components/Switch.md` |
| 单选 | `MaterialRadioButton` + 整行点击 | `components/RadioButton.md` |
| 多选 | `MaterialCheckBox` | `components/Checkbox.md` |
| 滑杆 | `Slider`（`tickVisible=false`、`labelBehavior`） | `components/Slider.md` |
| 文本输入 | `TextInputLayout` + `TextInputEditText` | `components/TextField.md` |
| 按钮 | `MaterialButton` / `ButtonGroup`（M3E） | `components/Button.md`、`ButtonGroup.md` |
| 分段选择 | `MaterialButtonToggleGroup` / `ToggleButtonGroup` | `components/ToggleButtonGroup.md` |
| 标签 | `Chip` + `ChipGroup` | `components/Chip.md` |
| 图标容器 | `ShapeableImageView` + `shapeAppearanceOverlay` | `theming-Shape.md` |
| 图标按钮 | `MaterialButton`（icon 样式） | `components/IconButton.md` |
| 加载 | `CircularProgressIndicator` / `LoadingIndicator`（M3E） | `components/ProgressIndicator.md`、`LoadingIndicator.md` |
| 提示条 | `Snackbar` | `components/Snackbar.md` |
| 底部弹层 | `BottomSheetDialog` | `components/BottomSheet.md` |
| 对话框 | `MaterialAlertDialogBuilder` | `components/Dialog.md` |

---

## 三、动态取色（官方流程）

```kotlin
// Application.onCreate()
if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
    DynamicColors.applyToActivitiesIfAvailable(
        this,
        DynamicColorsOptions.Builder()
            .setPrecondition { activity, _ -> /* 用户是否开启 */ true }
            .build(),
    )
}
```

配套要求：

- `Theme.*` 必须继承 `Theme.Material3.*`（或 DayNight），否则没有 `dynamicColorThemeOverlay`。
- Activity **不要** `setTheme()`；主题由 Manifest 的 `android:theme` 决定。
- 需要强制浅/深色时，改 `resources.configuration.uiMode`（`attachBaseContext`），
  不要用 `setTheme` 切换主题资源。
- 不支持动态取色时，保留用户偏好并回落到蓝色色板。

---

## 四、检查清单（提交前自查）

- [ ] 没有自绘 `shape` 充当卡片/按钮/输入框
- [ ] 没有写死颜色；`?attr/color*` 覆盖全部取色
- [ ] 圆角来自 `shapeAppearance*`，字号来自 `textAppearance*`
- [ ] 所有可点元素有 ripple
- [ ] 深浅色都验证过（`values-night` 有对应令牌）
- [ ] 动态取色开启/关闭两种状态都验证过
- [ ] 没有 `Theme.*.MD3` 副本主题
- [ ] 没有 `app:tint`（框架 ImageView 不认）

---

## 五、常见反例（本仓库真实踩过）

| 反例 | 后果 |
|---|---|
| `Theme.Dsh.MD3` 副本主题 | 漏映射 `colorSurfaceContainer*`，卡片容器色无定义 |
| 自绘 `bg_md3_seg_*` 分段圆角 | 与 MD3 卡片规范不符，且深浅色难维护 |
| 将 `setContentBasedSource(种子色)` 宣称为系统壁纸色 | 它生成内容配色而非系统壁纸方案，且公开 API 依赖设备版本 |
| Activity 里 `setTheme()` + 动态色 | 覆盖层被冲掉，或触发重建闪烁 |
| `app:tint` 用在框架 `ImageView` | 完全不生效，图标保持原色 |
| `@color/accent_sky` 只定义了 string | AAPT 直接报错，整包构建失败 |

---

## 六、设置体系的统一外观（v1.9.0）

设置体系 21 个页面此前是三批演进留下的三种外观：有的页面用横线分隔、有的用间隙；
leading 图标有的带底圈、有的裸图标；标题字号 12/14/16/20sp 混用。根因不是某一页
写错，而是**没有统一入口**。现在收敛成一套，规则如下（`SettingUi` 是唯一实现）：

### 6.1 主题族：Material 3 Expressive

`Theme.Dsh`（日间）/ `Theme.Dsh`（夜间，values-night）的 parent 是
`Theme.Material3Expressive.Light.NoActionBar` / `.Dark.NoActionBar`。

反查 material 1.14.0 的 `Base.Theme.Material3Expressive.Light`：它以
`Base.Theme.Material3.Light` 为父，然后把 **49 个组件令牌**换成 M3E 版本 ——
按钮（filled/tonal/outlined/text/elevated/icon）、卡片、开关、进度条、滑杆五档、
对话框（`android:layout` → `@layout/m3expressive_alert_dialog`）、toolbar、
button/toggle group、搜栏，以及 **motion spring**
（`motionSpringFast/Default/Slow` × Effects/Spatial）。
不继承这一层，控件永远停在 M3 形态 —— 这就是「写着 MD3 但和 M3E 不一致」的根因。

色彩仍按本项目语义映射（M3 只要求角色齐全 + 深浅由资源限定符给出）；
动态取色仍在 `DshApp` 注册，继承 M3E 后自动套
`ThemeOverlay.Material3Expressive.DynamicColors.*`。

### 6.2 分段列表（segmented list）

分组内的设置行 = 一行一张小卡 + 行间 **2dp 间隙**，圆角按位置取**官方形状表**：

| 位置 | 官方样式 | 圆角（取自主题令牌） |
|---|---|---|
| 首行 | `ShapeAppearance.Material3.ListItem.First` | 上 `shapeCornerSizeLarge`(16dp) / 下 ExtraSmall(4dp) |
| 中间 | `ShapeAppearance.Material3.ListItem.Middle` | ExtraSmall(4dp) |
| 末行 | `ShapeAppearance.Material3.ListItem.Last` | 上 4dp / 下 16dp |
| 仅一行 | `ShapeAppearance.Material3.ListItem.Single` | 16dp |

**分段列表不画分隔线** —— 官方口径是间隙承担分隔；线只留给非分段列表
（`MaterialDivider` + `dividerInsetStart`）。
不要自创圆角数字：四张表就是规范本体，圆角值跟着主题走。

### 6.3 其余统一口径

| 项 | 取值 | 依据 |
|---|---|---|
| 页面留白 | 左右 16dp、底部 32dp | M3 页边距 |
| 行高 | 56dp（单行）/ 72dp（双行） | M3 list item 两档 |
| 行内边距 | 16dp / 12dp | M3 list leading/trailing space |
| 图标底座 | 40dp 方块 + 8dp 圆角 + `colorPrimaryContainer` 底 + `colorOnPrimaryContainer` 图形 | M3 icon container 配色关系 |
| 顶栏标题 | `?attr/textAppearanceTitleLarge` | M3E small app bar title 宏 |
| 分区标题 | `textAppearanceTitleSmall` + `colorPrimary` | M3 分区标题 |
| 行正文 | `textAppearanceBodyLarge` / `BodyMedium` | M3 typescale |

施加顺序：`ThemedActivity.setContentView` → `applySettingsBackground` →
**`applySettingSkin`** → `applyAccentTint`。
顺序反了会「先压暗外层卡、再把它透明成容器」，等于白做。

### 6.4 门禁

`scripts/probes/_test_m3e_settings_consistency.py`（CI 的 i18n-check 工作流会跑）
守住 6.1–6.3 的每一条：主题族是 M3E、21 个设置页都走同一入口、形状表是官方四张、
2dp/56-72dp/40dp 口径、施加顺序、无自绘分隔线、`colorPrimary` 走 appcompat。
