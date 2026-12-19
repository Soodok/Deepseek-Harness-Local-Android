#!/usr/bin/env python3
"""M3E 设置体系一致性（v1.9.0「设置界面统一」）。

本探针守的不是「某个页面长什么样」，而是**跨页面的一致性契约**：
设置体系里 21 个页面必须共用同一套外观入口，且这套入口的每个判据都必须
落在 Google 官方 Material 3 Expressive 的定义上，而不是我们自创的数字。

背景（真实反馈）：设置页此前风格分裂 —— 有的页面用横线分隔、有的没有；
有的图标带底圈、有的裸图标；标题字号 12/14/16/20sp 混用。根因不是某一页写错，
而是 25 个布局各自演进，从来没有「一套」外观入口。

守的判据：
  A  主题族是 Material 3 Expressive（不是 M3），且仍只有一套 Theme.Dsh
  B  设置体系页面全部 `usesSettingsBackground = true`（= 同一个外观入口）
  C  SettingUi 使用的是**官方形状表**（ShapeAppearance.Material3.ListItem.*）
  D  分段列表的间隙 / 行高 / 图标底座 / 分隔线口径与官方取值一致
  E  ThemedActivity 在 applySettingsBackground 之后调用 applySettingSkin
      （顺序反了会把背景图压暗的外层卡又透明掉）
  F  设置布局不再出现「自绘分隔线」的旧写法（<View height=1dp> 当线用）
"""
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
RES = ROOT / "app/src/main/res"
JAVA = ROOT / "app/src/main/java/app/dsh/mobile"

failures = []


def check(label, ok, detail=""):
    print(("PASS  " if ok else "FAIL  ") + label + (("  -> " + detail) if not ok else ""))
    if not ok:
        failures.append(label)


def read(path):
    return Path(path).read_text(encoding="utf-8")


def strip_comments(text):
    return re.sub(r"<!--.*?-->", "", text, flags=re.S)


# ---------------------------------------------------------------- A 主题族

light = read(RES / "values" / "themes.xml")
night = read(RES / "values-night" / "themes.xml")
light_parent = re.search(r'<style name="Theme\.Dsh" parent="([^"]+)"', light)
night_parent = re.search(r'<style name="Theme\.Dsh" parent="([^"]+)"', night)
check("A1 日间主题继承 Material 3 Expressive",
      bool(light_parent) and "Theme.Material3Expressive." in light_parent.group(1),
      light_parent.group(1) if light_parent else "no parent")
check("A2 夜间主题继承同一族（Expressive Dark，不是两套设计）",
      bool(night_parent) and "Theme.Material3Expressive.Dark." in night_parent.group(1),
      night_parent.group(1) if night_parent else "no parent")
check("A3 仍然只有一套应用主题（没有 Theme.Dsh.MD3 之类副本）",
      "Theme.Dsh.MD3" not in light and "Theme.Dsh.MD3" not in night)
# M3E 的价值就在「组件令牌被换掉」；若显式覆盖回 M3 样式，等于没升级
for token in ("materialButtonStyle", "materialCardViewStyle", "materialSwitchStyle"):
    check(f"A4 主题没有把 {token} 覆盖回 M3 组件",
          f'<item name="{token}">' not in light,
          f"found override of {token}")

# ---------------------------------------------------------------- B 外观入口

pages = sorted(p for p in JAVA.glob("*.kt") if p.is_file())
opted_in = [p.name for p in pages if "usesSettingsBackground: Boolean get() = true" in read(p)]
check("B1 设置体系页面都走同一个外观入口", len(opted_in) >= 20, f"only {len(opted_in)}: {opted_in}")
for must in ("SettingsActivity.kt", "AppearanceActivity.kt", "ThemeActivity.kt",
             "PermissionCenterActivity.kt", "MaintenanceActivity.kt",
             "BackupActivity.kt", "AboutActivity.kt", "DeveloperOptionsActivity.kt",
             "LogViewerActivity.kt", "VoiceServiceActivity.kt", "UserPromptActivity.kt"):
    check(f"B2 {must} 属于设置体系（共用外观）", must in opted_in)

# ---------------------------------------------------------------- C 官方形状表

setting_ui = read(JAVA / "SettingUi.kt")
for style in ("ShapeAppearance_Material3_ListItem_First",
              "ShapeAppearance_Material3_ListItem_Middle",
              "ShapeAppearance_Material3_ListItem_Last",
              "ShapeAppearance_Material3_ListItem_Single"):
    check(f"C1 SettingUi 引用官方形状表 {style}", style in setting_ui)
check("C2 形状表走 MaterialR（不是自建 style 名）",
      "MaterialR.style.ShapeAppearance_Material3_ListItem" in setting_ui)
# 位置 → 形状 的映射必须完整：单行/首行/末行/中间
for cond in ("total == 1", "index == 0", "index == total - 1"):
    check(f"C3 位置判定包含 `{cond}`", cond in setting_ui)
check("C4 不再自造 16/4dp 圆角常量替代官方表",
      not re.search(r"SEGMENT_RADIUS|cornerSizeLarge\s*=\s*16", setting_ui))

# ---------------------------------------------------------------- D 分段口径

check("D1 行间间隙是官方 2dp（segmented list 的间隙，不是分隔线）",
      "SEGMENT_GAP_DP = 2" in setting_ui)
check("D2 分段列表移除组内分隔线（间隙承担分隔）",
      "MaterialDivider" in setting_ui and "removeViewAt" in setting_ui)
check("D3 行高分两档：56dp（单行）/ 72dp（双行）",
      "ROW_MIN_HEIGHT_ONE_LINE_DP = 56" in setting_ui
      and "ROW_MIN_HEIGHT_TWO_LINE_DP = 72" in setting_ui)
check("D4 图标底座 40dp / 8dp 内缩 / 8dp 圆角（M3 icon container）",
      "ICON_CHIP_DP = 40" in setting_ui
      and "ICON_CHIP_INSET_DP = 8" in setting_ui
      and "ICON_CHIP_RADIUS_DP = 8" in setting_ui)
check("D5 图标底/图形色成对使用 primaryContainer / onPrimaryContainer",
      "colorPrimaryContainer" in setting_ui and "colorOnPrimaryContainer" in setting_ui)
check("D6 文本走 textAppearance 档位，不写死 sp",
      "TextAppearance_Material3_BodyLarge" in setting_ui
      and "TextAppearance_Material3_BodyMedium" in setting_ui
      and "MaterialR.style.TextAppearance" in setting_ui)

# ------------------------------------------------------- D7 属性归属（编译期坑）
# SettingUi 里用 MaterialR.attr.* 取色。Material 库只提供 colorPrimaryContainer
# 这类**容器角色**，`colorPrimary` 属于 appcompat —— 写成 MaterialR.attr.colorPrimary
# 会 Unresolved reference（CI 实测红过一次）。这条断言把「属性归属」这一
# 只有编译期才暴露的错误前移成静态检查。
check("D7 colorPrimary 走 appcompat（Material 没有这个属性）",
      "MaterialR.attr.colorPrimary," not in setting_ui
      and "MaterialR.attr.colorPrimary)" not in setting_ui
      and "androidx.appcompat.R.attr.colorPrimary" in setting_ui)

# ---------------------------------------------------------------- E 施加顺序

themed = read(JAVA / "ThemedActivity.kt")
# v1.9.0 修正：顺序必须是「先整形、再压暗」。
# 整形会把分组卡换成透明容器 + 每行一张行卡；若先压暗，压的是即将被丢弃的
# 外层卡，新行卡全不透明 → 开了「设置页背景图」时图被整个盖住（实测回归点）。
order_ok = True
for method in ("setContentView(layoutResID: Int)", "setContentView(view: View)"):
    seg = themed.split(method, 1)[-1].split("}", 1)[0]
    i_bg = seg.find("applySettingsBackground()")
    i_skin = seg.find("applySettingSkin()")
    order_ok = order_ok and i_bg >= 0 and i_skin >= 0 and i_skin < i_bg
check("E1 先整形、再压暗（反了会把新行卡盖在背景图上）", order_ok)
check("E2 外观整形只在设置体系页面生效", "usesSettingsBackground" in themed.split("fun applySettingSkin", 1)[-1][:400])

# ---------------------------------------------------------------- F 布局层

decorated = 0
old_divider = []
# 终端页（activity_terminal.xml）不是设置页：它始终深色、由 1d56935d3 的终端
# 会话 UI 引入自绘 1dp 分隔线，不参与 M3 设置页「分段列表 + 统一外观」迁移。
_TERMINAL_LAYOUTS = {"activity_terminal.xml"}
for layout in sorted((RES / "layout").glob("activity_*.xml")):
    if layout.name in _TERMINAL_LAYOUTS:
        continue
    text = strip_comments(layout.read_text(encoding="utf-8"))
    # 旧写法：用 1dp 的 <View> 当分隔线（背景色遮住卡片底）
    for m in re.finditer(r'<View[^>]*android:layout_height="1dp"[^>]*>', text):
        if "background" in m.group(0):
            old_divider.append(layout.name)
            break
    if "MaterialDivider" in text or "row" in text:
        decorated += 1
# v1.9.0 的迁移顺序：先上统一外观入口（SettingUi），再把剩余页面里的自绘分隔线拆掉。
# 这里用「允许清单」而不是删除判据：清单必须逐页变短，最终为空。
LEGACY_HAND_DRAWN = set()  # v1.9.0 迁移完成：全部设置页已清空自绘分隔线
check("F1 自绘 1dp 分隔线只允许出现在迁移清单内（清单必须清空）",
      set(old_divider) <= LEGACY_HAND_DRAWN, ",".join(sorted(set(old_divider) - LEGACY_HAND_DRAWN)) or "ok")
check("F2 设置布局仍以行（row*）为单元，外观交给 SettingUi",
      decorated >= 10, f"{decorated} layouts")

# ------------------------------------------------- F 外部代码不得假设行的父类型
# 分段形态把每一行包进 MaterialCardView（FrameLayout 系）。任何
#   · `row.parent as LinearLayout`
#   · `row.layoutParams = LinearLayout.LayoutParams(...)`
# 都会在真机上抛 ClassCastException —— 这正是 v1.9.0 首轮「点设置就崩」的根因
# （SettingsActivity 的语言行一行就中了）。设置页必须走 SettingUi.rowContainer /
# SettingUi.setRowSize 这两个安全入口。
def strip_kotlin_comments(src):
    """Kotlin 注释里会**点名**这些写法（解释为什么不能这么写），必须剥掉再判，
    否则注释替代码背书 —— 这正是 check-ui-tokens.py 里踩过的同一个坑。"""
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    return re.sub(r"//[^\n]*", "", src)


# 只查**设置体系**的页面：它们的行会被 SettingUi 整形（行外面多一张行卡）。
# RunModeOverlay 之类的自建浮层不在此列 —— 它自己 new LinearLayout 当父容器，
# 类型是确定的，不构成风险。
_SETTING_PAGES = {p.name for p in JAVA.glob("*.kt")
                  if "usesSettingsBackground" in p.read_text(encoding="utf-8")}
_SETTING_PAGES |= {"SettingUi.kt", "InlinePanels.kt", "SettingsActivity.kt"}
_suspect = []
for _f in sorted(JAVA.glob("*.kt")):
    if _f.name not in _SETTING_PAGES:
        continue
    _src = strip_kotlin_comments(_f.read_text(encoding="utf-8"))
    for _i, _line in enumerate(_src.splitlines(), 1):
        _s = _line.strip()
        if re.search(r"\.parent\s+as\s+(?:android\.widget\.)?LinearLayout", _s):
            _suspect.append(f"{_f.name}:{_i} parent as LinearLayout")
        if re.search(r"(row|Row)\w*\.layoutParams\s*=\s*LinearLayout\.LayoutParams", _s):
            _suspect.append(f"{_f.name}:{_i} row.setLinearLayoutParams")
check("F3 没有代码假设行的父容器是 LinearLayout（分段后是 MaterialCardView）",
      not _suspect, "; ".join(_suspect[:6]))
check("F4 设置页用安全入口改行尺寸", "SettingUi.setRowSize" in read(JAVA / "SettingsActivity.kt"))
check("F5 行内面板用安全锚点插入", "SettingUi.anchorOf" in read(JAVA / "InlinePanels.kt"))

# ---------------------------------------------------------------- 汇总
print()
if failures:
    print(f"FAILED: {len(failures)} check(s)")
    sys.exit(1)
print(f"OK: M3E settings consistency checks passed ({len(failures)} failures)")
