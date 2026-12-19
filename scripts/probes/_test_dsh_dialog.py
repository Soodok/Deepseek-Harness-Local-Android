#!/usr/bin/env python3
"""统一玻璃弹窗（DshDialog）+ 设置页图标 / 工作目录行 + 引导动效降级 回归门禁。

只测「改了会静默坏掉」的行为，不测长什么样：

1. 弹窗令牌：dshDialogRadius / dshDialogBlur 在 attrs 与日夜两套主题里都有定义；
2. DshDialog 的降级集中在一处：关动画 / API<31 / 系统禁用跨窗口模糊 → 不开模糊、面板不透明；
   玻璃态不叠阴影（半透明面板会透出阴影内框）；
3. 首批弹窗已迁移：MainActivity 不再用系统 AlertDialog；引导与权限中心的 Root 双确认走 DshDialog；
   开关类确认框取消时会把开关拨回去（onCancel）；
4. 设置图标块：ShapeableImageView 不能用 padding / contentPadding 留白（形状会缩成 24dp 小块）；
5. 工作目录行：路径在标题列里当副标题、从中间省略，不再放在行尾挤掉标题；
6. 引导动效：关闭动画时光晕呼吸不启动、完成时刻不播（直接进入应用）；
7. 设置体系整理：选择类弹窗统一、语言副标题真的刷新、下载代理挪到升级页、维护页分三组、
   两个「状态」行不同名、语音测试只在语音页、能力磁贴各有图标且同排等高、缺权限显示「去授权」；
8. Linux 工作台 B 版：配色取主题角色、步骤时间线在最前、当前步是卡片、标题显示剩余步数。

## 反向验证
已验证会变红：
  · 删掉 glassAvailable 里的 areAnimatorsEnabled 判断        → check 2 红
  · 把 restyleIcon 改回 setContentPadding(inset, …)          → check 4 红
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = os.path.join(ROOT, "app", "src", "main")
KT = os.path.join(APP, "java", "app", "dsh", "mobile")
RES = os.path.join(APP, "res")

checks = []


def read(*parts):
    with open(os.path.join(*parts), encoding="utf-8") as f:
        return f.read()


def check(name, ok, detail=""):
    checks.append(ok)
    print(("  ok    " if ok else "  FAIL  ") + name + (("\n         -> " + detail) if not ok and detail else ""))


def strip_comments(src):
    src = re.sub(r"/\*[\s\S]*?\*/", "", src)
    return re.sub(r"//[^\n]*", "", src)


def fn_body(src, signature):
    start = src.find(signature)
    if start < 0:
        return ""
    brace = src.find("{", start)
    depth = 0
    for i in range(brace, len(src)):
        if src[i] == "{":
            depth += 1
        elif src[i] == "}":
            depth -= 1
            if depth == 0:
                return src[start:i + 1]
    return ""


print("dsh dialog / settings / onboarding motion")

# 1. 令牌
attrs = read(RES, "values", "attrs_style.xml")
for tok in ("dshDialogRadius", "dshDialogBlur"):
    check("attr %s is declared" % tok, '<attr name="%s"' % tok in attrs)
    for theme in ("values", "values-night"):
        check("%s defines %s" % (theme, tok), '<item name="%s">' % tok in read(RES, theme, "themes.xml"))

# 2. DshDialog 降级
dlg = strip_comments(read(KT, "ui", "DshDialog.kt"))
glass = fn_body(dlg, "fun glassAvailable(")
check("glass is off when animations are off", "ValueAnimator.areAnimatorsEnabled()" in glass)
check("glass needs API 31", "Build.VERSION_CODES.S" in glass)
check("glass respects the system cross-window blur switch", "isCrossWindowBlurEnabled" in glass)
check("blur is only requested in glass mode",
      re.search(r"if \(glass && Build\.VERSION\.SDK_INT >= Build\.VERSION_CODES\.S\)[\s\S]{0,200}FLAG_BLUR_BEHIND", dlg)
      is not None)
check("panel is opaque without glass",
      re.search(r"if \(glass\) ColorUtils\.setAlphaComponent\(opaque,[\s\S]{0,80}?\) else opaque,", dlg) is not None)
check("no shadow under a translucent panel", "cardElevation = if (glass) 0f else" in dlg)
check("panel radius comes from the dialog radius token", "R.attr.dshDialogRadius" in dlg)
check("no colour literals in DshDialog", re.search(r"0x[0-9A-Fa-f]{8}|Color\.parseColor", dlg) is None)

# 3. 迁移
main = strip_comments(read(KT, "MainActivity.kt"))
check("MainActivity no longer builds framework AlertDialogs", "AlertDialog.Builder(" not in main)
check("runtime setup dialog cannot be dismissed", re.search(
    r"fun showRuntimeSetupDialog\(\)[\s\S]*?\.cancelable\(false\)", main) is not None)
ob = strip_comments(read(KT, "OnboardingActivity.kt"))
for fn in ("private fun warnRoot(", "private fun warnRootAgain("):
    body = fn_body(ob, fn)
    check("%s uses DshDialog with a destructive continue" % fn.split()[-1].rstrip("("),
          "DshDialog(this)" in body and "destructive = true" in body and ".cancelable(false)" in body)
check("onboarding has no Material alert dialogs left", "MaterialAlertDialogBuilder" not in ob)
pc = strip_comments(read(KT, "PermissionCenterActivity.kt"))
check("permission centre root confirmations use DshDialog",
      fn_body(pc, "private fun warnRootSwitch(").count("DshDialog(this)") == 2)
st = strip_comments(read(KT, "SettingsActivity.kt"))
check("remote access consent flips the switch back on cancel", ".onCancel { swRemote.isChecked = false }" in st)
check("LAN consent flips the switch back on cancel", ".onCancel { swLan.isChecked = false }" in st)

# 4. 设置图标块
su = strip_comments(read(KT, "SettingUi.kt"))
icon = fn_body(su, "private fun restyleIcon(")
check("ShapeableImageView icons clear content padding", "setContentPadding(0, 0, 0, 0)" in icon)
check("ShapeableImageView icons are inset on the drawable", "InsetDrawable(it, inset)" in icon)
check("icon chip radius comes from the token", "R.attr.dshIconChipRadius" in fn_body(su, "private fun chipRadius("))
check("trailing values are width-capped and single-line",
      all(x in fn_body(su, "private fun restyleTrailingValue(") for x in ("maxWidth", "maxLines = 1", "TruncateAt.END")))

# 5. 工作目录行
lay = read(RES, "layout", "activity_settings.xml")
row = lay[lay.index('android:id="@+id/rowFilesDir"'):]
row = row[:row.index('android:src="@drawable/ic_chevron"')]
col_end = row.index("</LinearLayout>")
check("files dir path sits inside the title column", 0 <= row.find('@+id/valFilesDir"') < col_end)
check("files dir path is middle-ellipsized on one line",
      'android:ellipsize="middle"' in row and 'android:singleLine="true"' in row)

# 6. 引导动效降级
breath = fn_body(ob, "private fun startGlowBreath(")
check("glow breath does not start when animations are off",
      "motionMs(" in breath and "if (base == 0L) return" in breath)
done = fn_body(ob, "private fun showDoneOverlay(")
# v3 合并后完成时刻就是就地等待页本身：关闭动画时直接把背景、logo、光晕落定，
# 不启动任何动画（也不启动呼吸）；不再有独立的 playCompletion。
check("completion moment is skipped when animations are off",
      re.search(
          r"if \(fadeMs == 0L\) \{\s*doneOverlay\.alpha = 1f\s*logo\.alpha = 1f\s*glow\.alpha = 1f\s*return\s*\}",
          done,
      ) is not None)
setup = fn_body(ob, "private fun enterAfterSetup(")
wait = fn_body(ob, "private fun startWaiting(")
calls = len(re.findall(r"(?<!fun )showDoneOverlay\(\)", ob))
check("preferences are saved before the completion moment plays",
      0 <= setup.find("Privilege.markOnboarded(this)") < setup.find("startWaiting(blocked)")
      and calls == 1 and "showDoneOverlay()" in wait)

# 7. 设置体系整理（2026-12 设置页核查后）
LAY = os.path.join(RES, "layout")
check("DshDialog offers a single-choice list", "fun choices(" in dlg and "private fun choiceList(" in dlg)
for name in ("AppearanceActivity.kt", "UpdateSettingsActivity.kt", "SettingsBgActivity.kt", "BackupActivity.kt",
             "SettingsActivity.kt", "PermissionCenterActivity.kt", "A11ySettingsActivity.kt", "MaintenanceActivity.kt"):
    src = strip_comments(read(KT, name))
    check("%s has no Material single-choice / item dialogs" % name,
          "setSingleChoiceItems" not in src and ".setItems(" not in src)
st_src = strip_comments(read(KT, "SettingsActivity.kt"))
check("language subtitle is actually refreshed", st_src.count("refreshLangSub()") >= 2)
check("download proxy moved off the main page",
      'android:id="@+id/rowRuntimeProxy"' not in read(LAY, "activity_settings.xml")
      and 'android:id="@+id/rowRuntimeProxy"' in read(LAY, "activity_update_settings.xml"))
mnt = read(LAY, "activity_maintenance.xml")
check("maintenance no longer duplicates grant-all", "rowGrantPerms" not in mnt)
check("maintenance is split into diagnose / repair / danger",
      all("@string/%s" % k in mnt for k in ("maint_group_diagnose", "maint_group_repair", "maint_group_danger")))
danger = mnt[mnt.index("@string/maint_group_danger"):]
check("danger zone holds the destructive rows and is marked in the error colour",
      all(r in danger for r in ("rowWipeChats", "rowDeepClean", "rowResetHome"))
      and 'app:strokeColor="?attr/colorError"' in danger)
for loc in ("values", "values-zh-rCN", "values-de", "values-pt-rBR", "values-th", "values-ru"):
    st = read(RES, loc, "strings.xml")
    a = re.search(r'<string name="setting_island_dock">([^<]*)<', st).group(1)
    b = re.search(r'<string name="a11y_row_overlay">([^<]*)<', st).group(1)
    check("%s: the two status rows have different names" % loc, a != b, "%s == %s" % (a, b))
pc_lay = read(LAY, "activity_permission_center.xml")
check("TTS test lives only on the voice page", "rowTtsTest" not in pc_lay)
tiles = re.findall(r'android:id="@\+id/(rowCap\w+)"', pc_lay)
icons = []
for t in tiles:
    seg = pc_lay[pc_lay.index('android:id="@+id/%s"' % t):]
    icons.append(re.search(r"@drawable/(ic_\w+)", seg).group(1))
dups = sorted({i for i in icons if icons.count(i) > 1})
check("every capability tile has its own icon", not dups, "duplicates: %r" % dups)
# 等高靠「标题固定两行」：不能把磁贴设成 match_parent —— 在 ScrollView 里那会把整排高度
# 压成 0，整个能力网格消失（模拟器实测）。
check("capability tiles keep wrap_content height (match_parent collapses the grid)",
      'android:id="@+id/rowCap' in pc_lay and re.search(
          r'android:id="@\+id/rowCap\w+" android:layout_width="0dp" android:layout_height="match_parent"', pc_lay) is None)
check("capability tile titles all reserve two lines, so every tile has one height",
      pc_lay.count('android:maxLines="2" android:minLines="2"') == len(tiles))
mnt_icons = [re.compile(r"@drawable/(ic_\w+)").search(mnt, m.end()).group(1)
             for m in re.finditer(r'android:id="@\+id/row\w+"', mnt)]
check("maintenance rows each have their own icon", len(set(mnt_icons)) == len(mnt_icons), "%r" % mnt_icons)
su_src = strip_comments(read(KT, "SettingUi.kt"))
check("trailing-value styling leaves inline action texts alone", "!isActionText(child)" in su_src)
pc = strip_comments(read(KT, "PermissionCenterActivity.kt"))
tile = fn_body(pc, "private fun renderCapTile(")
check("blocked capabilities show a grant button instead of a dead switch",
      "grantChipFor(sw)" in tile and "sw.visibility = if (ok) View.VISIBLE else View.GONE" in tile)
check("grant button always leads somewhere the permission can be granted",
      "openCapSettings(spec.action ?: Settings.ACTION_APPLICATION_DETAILS_SETTINGS)" in tile)
check("appearance page has section titles",
      all("@string/%s" % k in read(LAY, "activity_appearance.xml")
          for k in ("appearance_group_theme", "appearance_group_screen", "appearance_group_web", "appearance_group_more")))
a11y = strip_comments(read(KT, "A11ySettingsActivity.kt"))
check("overlay row shows its precondition instead of toasting",
      "SettingUi.setRowAvailable(findViewById(R.id.rowA11yOverlay), svcOn)" in a11y
      and "toast(getString(R.string.a11y_overlay_need_service))" not in a11y)

# 8. Linux 工作台 B 版（2026-12 用户选定：步骤引导优先 + 原生化配色）
pal = strip_comments(read(KT, "LinuxWorkbenchPalette.kt"))
check("workbench neutrals come from Material theme roles",
      all(r in pal for r in ("attr.colorSurface", "attr.colorSurfaceContainer", "attr.colorOutlineVariant",
                             "attr.colorOnSurface", "attr.colorOnSurfaceVariant")))
check("workbench accent follows the theme primary when the container runs", "HeroTone.ACTIVE -> primary" in pal)
wbv = strip_comments(read(KT, "LinuxWorkbenchView.kt"))
build = fn_body(wbv, "fun build(): View")
order = [build.find(x) for x in ("buildSetup()", "buildBanner()", "buildHero()", "buildImages()")]
check("B layout: step timeline comes first, then banner, then hero",
      all(i >= 0 for i in order) and order == sorted(order))
check("workbench decides dark from the theme surface, not system uiMode",
      "UI_MODE_NIGHT_MASK" not in build and "isColorLight" in build)
step = fn_body(wbv, "private fun stepRow(")
check("timeline step has a dot and a connector", "connector" in step and "STEP_DOT" in step)
render = fn_body(wbv, "fun render(")
check("timeline headline counts the remaining steps", "linux_workbench_setup_remaining" in render)
check("current step is drawn as a card, others as light rows",
      "mark == StepMark.CURRENT" in render and "row.content.background = null" in render)
for loc in ("values", "values-zh-rCN", "values-de", "values-pt-rBR", "values-th", "values-ru"):
    check("%s has the remaining-steps headline" % loc,
          '<string name="linux_workbench_setup_remaining">' in read(RES, loc, "strings.xml"))
la = strip_comments(read(KT, "LinuxActivity.kt"))
check("Linux activity no longer paints with static text colours",
      "getColor(R.color.text_primary)" not in la and "getColor(R.color.text_secondary)" not in la)

print()
if all(checks):
    print("All dsh dialog checks passed (%d checks)." % len(checks))
    sys.exit(0)
print("FAILED: %d of %d checks." % (checks.count(False), len(checks)))
sys.exit(1)
