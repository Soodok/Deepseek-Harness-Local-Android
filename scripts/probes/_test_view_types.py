#!/usr/bin/env python3
"""findViewById<T> 的类型必须与布局里该 id 的真实控件兼容。

换了控件的 XML 标签（Button → MaterialButton、ImageView → ImageButton、
Switch → MaterialSwitch）而 Kotlin 侧没同步，编译能过，运行时
findViewById 返回 null 才崩 —— 这类问题只有真机才暴露，用静态检查先拦住。
"""
import glob
import os
import re
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = os.path.join(ROOT, "app", "src", "main")
RES = os.path.join(APP, "res")
JAVA = os.path.join(APP, "java", "app", "dsh", "mobile")
ANDROID = "{http://schemas.android.com/apk/res/android}"

# 简单名 -> 可接受的基类链（只列常用件，够覆盖本项目）
PARENTS = {
    "Button": {"Button", "TextView", "View"},
    "MaterialButton": {"MaterialButton", "AppCompatButton", "Button", "TextView", "View"},
    "ImageView": {"ImageView", "View"},
    "ImageButton": {"ImageButton", "ImageView", "View"},
    "TextView": {"TextView", "MaterialTextView", "Button", "MaterialButton", "EditText", "TextInputEditText", "View"},
    "Switch": {"Switch", "CompoundButton", "Button", "TextView", "View"},
    "MaterialSwitch": {"MaterialSwitch", "SwitchCompat", "CompoundButton", "View"},
    "SeekBar": {"SeekBar", "AbsSeekBar", "ProgressBar", "View"},
    "LinearLayout": {"LinearLayout", "ViewGroup", "View"},
    "FrameLayout": {"FrameLayout", "ViewGroup", "View"},
    "ScrollView": {"ScrollView", "FrameLayout", "ViewGroup", "View"},
    "View": {"View"},
    "ViewGroup": {"ViewGroup", "View"},
    "MaterialCardView": {"MaterialCardView", "CardView", "FrameLayout", "ViewGroup", "View"},
}

# 每个布局文件各自的 id -> 控件简单名
#
# 为什么必须**按布局**分开存：同一个 id 名在不同页面可以是不同控件 ——
# 实测 `btnBack` 在 6 个页面是 ImageView、在 onboarding 是 MaterialButton、
# 在 peersync / settings_a11y 是 MaterialToolbar；`btnRestart` 在主页是
# ImageView、在维护页是 TextView。旧实现用全局 setdefault，取到哪个类型
# 完全取决于 glob 的遍历顺序，于是「DeveloperOptionsActivity 用 ImageView
# 取 btnBack」会被判成不兼容 —— 那是假红，不是真回归。
# 正确判据是「这个 Activity 实际 inflate 的那个布局里，该 id 是什么控件」。
layout_id_type = {}   # layout basename -> {id: simple tag}
for p in glob.glob(os.path.join(RES, "layout", "*.xml")):
    try:
        root = ET.parse(p).getroot()
    except ET.ParseError:
        continue
    table = layout_id_type.setdefault(os.path.basename(p), {})
    for node in root.iter():
        aid = node.get(ANDROID + "id") or ""
        if aid.startswith("@+id/"):
            table.setdefault(aid[5:], node.tag.split("}")[-1].split(".")[-1])

# id -> 真实控件简单名（全局兜底：只有全仓唯一类型时才有意义）
id_type = {}
_ambiguous = set()
for table in layout_id_type.values():
    for rid, tag in table.items():
        if rid in id_type and id_type[rid] != tag:
            _ambiguous.add(rid)
        id_type.setdefault(rid, tag)
for rid in _ambiguous:
    id_type.pop(rid, None)

# Activity 源码 -> 它 inflate 的布局文件名（setContentView(R.layout.xxx)）
_activity_layout = {}   # kt basename -> layout basename
_KLAYOUT = re.compile(r"setContentView\(R\.layout\.(\w+)\)")
for f in glob.glob(os.path.join(JAVA, "*.kt")):
    src = open(f, encoding="utf-8").read()
    m = _KLAYOUT.search(src)
    if m:
        _activity_layout[os.path.basename(f)] = m.group(1) + ".xml"

FAILS = []


def check(name, ok, detail=""):
    print(("PASS  " if ok else "FAIL  ") + name + (("  -> " + detail) if not ok else ""))
    if not ok:
        FAILS.append(name)


problems = []
for f in glob.glob(os.path.join(JAVA, "*.kt")):
    src = open(f, encoding="utf-8").read()
    own_layout = _activity_layout.get(os.path.basename(f))
    own_table = layout_id_type.get(own_layout or "", {})
    for m in re.finditer(r"findViewById<([\w.]+)>\(R\.id\.(\w+)\)", src):
        decl = m.group(1).split(".")[-1]
        rid = m.group(2)
        # 优先用「本页 own 布局」里的类型；本页没有该 id（例如代码为别的布局建行）
        # 时，只有当该 id 在全仓类型唯一才回退到全局表。
        if rid in own_table:
            real = own_table[rid]
        else:
            real = id_type.get(rid)
        if real is None or decl not in PARENTS:
            continue
        # 声明成 View / ViewGroup 永远安全（任何控件都是它的子类），不算问题
        if decl in ("View", "ViewGroup"):
            continue
        if real not in PARENTS[decl]:
            line = src[: m.start()].count("\n") + 1
            problems.append(f"{os.path.basename(f)}:{line} findViewById<{decl}>({rid}) 实际是 {real}")

check("findViewById types match layout tags", not problems, "\n      " + "\n      ".join(problems[:8]))

if FAILS:
    print(f"\nFAILED: {len(FAILS)} check(s)")
    sys.exit(1)
print("\nOK: view type checks passed")
