#!/usr/bin/env python3
"""引导页 v3（封面 + 三步：权限 / 模型与 API / 选择界面）回归门禁。

取代 v2 的九页探针。和 v2 一样不测「长什么样」，只测**改了会静默坏掉的行为**：

1. 四页顺序与页面 View 一一对应（少一个就会漏页且不报错）；
2. 进度与步数不计封面；
3. 首页「上一步」用 GONE 而不是 INVISIBLE（否则按钮偏右）；
4. 返回键在封面仍走完成出口（历史 bug：卡死出不去）；
5. 所有出口都过 finishOnboarding，Root 要两次确认；
6. su 探测在后台线程（主线程同步跑会 ANR）；
7. 推荐能力不含高危项；
8. 三个选择在 commit 里真的落库，MainActivity 在引擎就绪后按它分流且只分流一次；
9. 不写死字号、圆角、动画时长与色值；关闭动画时时长归零；
10. 设置页有「默认进入原生界面」开关，读写的是引导里同一个偏好；
11. 选项卡选中态真的换了描边与底色（只靠小圆点用户看不出选了哪张）。

## 反向验证
已验证会变红：
  · 把 btnBack 的 GONE 改回 INVISIBLE               → check 3 红
  · 在 RECOMMENDED_CAPS 里加入 NOTIFY_READ           → check 7 红
  · 把 motionMs 里的 areAnimatorsEnabled 判断删掉    → check 9 红
  · 把 maybeRouteAfterLaunch 里的 isReady 判断删掉   → check 8 红
  · 把设置页开关的监听删掉                           → check 10 红
  · 把 markCard 里的 strokeColor 着色删掉             → check 11 红
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = os.path.join(ROOT, "app", "src", "main")
KT = os.path.join(APP, "java", "app", "dsh", "mobile")
ACT = os.path.join(KT, "OnboardingActivity.kt")
MAIN = os.path.join(KT, "MainActivity.kt")
CHOICES = os.path.join(KT, "OnboardingChoices.kt")
SETTINGS = os.path.join(KT, "SettingsActivity.kt")
SETTINGS_LAYOUT = os.path.join(APP, "res", "layout", "activity_settings.xml")
RES = os.path.join(APP, "res")
LAYOUT = os.path.join(APP, "res", "layout", "activity_onboarding.xml")

checks = []


def read(p):
    with open(p, encoding="utf-8") as f:
        return f.read()


def check(name, ok, detail=""):
    checks.append(ok)
    print(("  ok    " if ok else "  FAIL  ") + name + (("\n         -> " + detail) if not ok and detail else ""))


def strip_comments(src):
    src = re.sub(r"/\*[\s\S]*?\*/", "", src)
    return re.sub(r"//[^\n]*", "", src)


def fn_body(src, signature):
    """从签名取到配对右花括号；找不到返回空串。"""
    start = src.find(signature)
    if start < 0:
        return ""
    brace = src.find("{", start)
    if brace < 0:
        return ""
    depth = 0
    for i in range(brace, len(src)):
        if src[i] == "{":
            depth += 1
        elif src[i] == "}":
            depth -= 1
            if depth == 0:
                return src[start:i + 1]
    return ""


act = read(ACT)
code = strip_comments(act)
layout = read(LAYOUT)
main = read(MAIN)
choices = read(CHOICES)

print("onboarding v3")

# 1. 四页顺序
expected = ("pageWelcome", "pagePermissions", "pageModel", "pageInterface")
block = re.search(r"private val pageIds = listOf\(([\s\S]*?)\)", act)
ids = tuple(re.findall(r"R\.id\.(\w+)", block.group(1))) if block else ()
check("four pages are bound in order", ids == expected, "found: %r" % (ids,))
for pid in expected:
    check("layout declares %s" % pid, '@+id/%s"' % pid in layout)
layout_order = [m for m in re.findall(r'android:id="@\+id/(page\w+)"', layout) if m != "pageHost"]
check("layout stacks the pages in the same order", tuple(layout_order) == expected, "found: %r" % (layout_order,))

# 2. 进度不计封面
check("progress max excludes the cover", "progress.max = pages.size - 1" in code)
goto = fn_body(code, "private fun goTo(")
check("step hint counts from one and skips the cover",
      "ob_wizard_step_fmt, index, stepCount" in goto and "if (index != 0)" in goto)

# 3. 首页上一步用 GONE
check("back button is GONE on the cover",
      "btnBack.visibility = if (index == 0) View.GONE else View.VISIBLE" in goto)

# 4. 返回键
back = fn_body(code, "override fun onBackPressed()")
check("back on the cover finishes onboarding", "finishOnboarding()" in back and "goTo(page - 1)" in back)

# 5. 出口与 Root 双确认
fin = fn_body(code, "private fun finishOnboarding()")
# v3 合并后只有一个完成出口 finishOnboarding：无 su 直接 commitNow()，
# Root 走两次确认后各自的 next 回调再 commitNow()，共 2 处且必须都在它体内。
calls = len(re.findall(r"(?<!fun )commitNow\(\)", code))
check("commitNow is only reached via finishOnboarding or the root dialogs",
      calls == 2 and fin.count("commitNow()") == 2,
      "found %d calls (finishOnboarding has %d)" % (calls, fin.count("commitNow()")))
check("root needs two confirmations", "warnRoot {" in fin and "warnRootAgain {" in fin)
check("root dialogs guard against a second commit", "if (rootConfirmPending) return" in fin)

# 6. su 探测在后台
probe = fn_body(code, "private fun probeCapabilities()")
check("su probe runs on a background thread", "Thread(" in probe and "runOnUiThread" in probe)
check("no requestedOrientation is set", "requestedOrientation" not in code)

# 7. 推荐能力
rec = re.search(r"val RECOMMENDED_CAPS = listOf\(([\s\S]*?)\)", act)
check("recommended caps list is parseable", rec is not None)
if rec:
    for banned in ("NOTIFY_READ", "NOTIFY_ACTION", "PERSONAL_SMS", "PERSONAL_CALLS",
                   "INPUTWATCH", "KEYWATCH", "APPDATA", "ROOT"):
        check("recommended caps exclude %s" % banned, "CapabilityGate.%s" % banned not in rec.group(1))

# 8. 选择落库与分流
prepare = fn_body(code, "private fun commitNow()")
commit = fn_body(code, "private fun enterAfterSetup()")
check("setup completes before entering the app",
      "readyToEnter = true" in prepare and "enterAfterSetup()" in prepare
      and "if (!readyToEnter" in commit)
check("an installed runtime can sign in before engine startup",
      "StandaloneSignIn.signIn(" in prepare and "Intent.ACTION_VIEW" in prepare
      and "rtState == RtState.READY" in prepare and "EngineService.start(" not in prepare)
check("an opened standalone browser is not opened again by the main route",
      "if (browserOpened || result == StandaloneSignIn.Result.STORED)" in prepare
      and "modelSetup = OnboardingChoices.ModelSetup.LATER" in prepare)
check("privilege mode is saved", "Privilege.setMode(this, selectedPriv)" in commit)
check("recommended caps are applied only when chosen",
      "if (enableRecommended)" in commit
      and "CapabilityGate.permissionAvailable(this, cap)" in commit
      and "CapabilityGate.setEnabled(this, cap, true)" in commit
      and "blocked += getString(capLabel(cap))" in commit)
check("interface choice is saved", "OnboardingChoices.setPreferNativeUi(this, preferNative)" in commit)
check("model choice is saved", "OnboardingChoices.setModelSetup(this, modelSetup)" in commit)
check("typed key is parked for the engine only when KEY is chosen",
      "if (modelSetup == OnboardingChoices.ModelSetup.KEY)" in prepare
      and "OnboardingChoices.setPendingDeepSeekKey(" in prepare
      and "if (!staged)" in prepare and "clearPendingDeepSeekKey(applicationContext)" in prepare)
check("staged keys are encrypted and not retained as plaintext",
      "AndroidKeyStore" in choices and "AES/GCM/NoPadding" in choices
      and "putString(ENCRYPTED_KEY" in choices and "putString(KEY_PENDING_DEEPSEEK" not in choices)
check("onboarded flag is set", "Privilege.markOnboarded(this)" in commit)
route = fn_body(main, "private fun maybeRouteAfterLaunch(")
check("model choice is consumed once", "remove(KEY_MODEL_SETUP)" in fn_body(choices, "fun clearModelSetup(")
      and "OnboardingChoices.peekModelSetup(this)" in route and "OnboardingChoices.clearModelSetup(this)" in route)
check("MainActivity routes only when the engine is ready",
      "!launchRoutePending || !coldEntryCoordinator.isReady(snapshot)" in route)
check("LOGIN starts the engine sign-in and never opens a settings page",
      re.search(r"ModelSetup\.LOGIN -> \{\s*if \(!startDeepSeekSignIn\(\)\) return\s*OnboardingChoices\.clearModelSetup",
                strip_comments(route)) and 'settingsIntent(this, "home")' not in route)
check("OTHER opens the models page only for native-UI users",
      'settingsIntent(this, "models")' in route and "ob_other_provider_hint_web" in route)
signin = fn_body(main, "private fun startDeepSeekSignIn()")
check("sign-in opens the authorize URL in a browser", "DeepSeekSignIn.begin(" in signin and "Intent.ACTION_VIEW" in signin)
check("MainActivity enters native UI through the cold-entry coordinator",
      "OnboardingChoices.preferNativeUi(this)" in route and "coldEntryCoordinator.request()" in route)
check("routing happens once per fresh launch",
      "launchRoutePending = savedInstanceState?.getBoolean(KEY_LAUNCH_ROUTE_PENDING)" in main
      and "outState.putBoolean(KEY_LAUNCH_ROUTE_PENDING, launchRoutePending)" in main
      and "intent?.action != NativeChatActivity.ACTION_SHARED_DRAFT" in main)
handoff = fn_body(main, "override fun startForResult(")
check("a launched chat consumes the startup route before Web can resume",
      0 <= handoff.find("startActivityForResult(") < handoff.find("launchRoutePending = false")
      < handoff.find("catch ("))
check("native switch is remembered only after the launch succeeds",
      0 <= handoff.find("startActivityForResult(")
      < handoff.find("OnboardingChoices.setPreferNativeUi(") < handoff.find("catch ("))
chat = read(os.path.join(KT, "NativeChatActivity.kt"))
web_switch = fn_body(chat, '"openWebFallback" ->')
check("explicit Web switch changes startup preference before returning",
      0 <= web_switch.find("OnboardingChoices.setPreferNativeUi(this, false)")
      < web_switch.find("openWebFallback()"))
check("launch failure and plugin fallback are temporary",
      "setPreferNativeUi" not in fn_body(chat, "private fun openWebFallback(")
      and "setPreferNativeUi" not in fn_body(chat, "private fun returnToWebPluginPanel("))
root_back = fn_body(chat, "override fun popSystemNavigator(")
check("root Back backgrounds chat without closing settings or switching to Web",
      "settingsEntry" in root_back and "moveTaskToBack(true)" in root_back
      and "finish()" not in root_back and "openWebFallback()" not in root_back)
for key in ("KEY_PAGE", "KEY_PRIV", "KEY_RECOMMENDED", "KEY_MODEL_SETUP", "KEY_PREFER_NATIVE"):
    check("%s survives recreate" % key, ("putInt(%s" % key in code or "putString(%s" % key in code
                                          or "putBoolean(%s" % key in code))

# 9. 令牌
check("no hard-coded text sizes in the activity", re.search(r"\btextSize\s*=", code) is None)
check("no hard-coded corner radii in the activity", re.search(r"cornerRadius\s*=", code) is None)
check("no literal animation durations", re.search(r"setDuration\(\s*\d", code) is None
      and re.search(r"duration\s*=\s*\d", code) is None)
check("no colour literals in the activity", re.search(r"0x[0-9A-Fa-f]{8}|Color\.parseColor", code) is None)
motion = fn_body(code, "private fun motionMs(")
check("durations come from theme motion attributes",
      "MotionUtils.resolveThemeDuration" in motion and "motionDuration" in code)
check("durations drop to zero when animations are off", "ValueAnimator.areAnimatorsEnabled()" in motion)
check("layout has no textSize literals", "android:textSize=" not in layout)
check("layout has no colour literals", re.search(r'"#[0-9A-Fa-f]{6,8}"', layout) is None)
check("layout cards take the card radius token",
      "dshCardRadius" in layout and re.search(r'cardCornerRadius="\d', layout) is None)

# 10. 设置页入口
settings = strip_comments(read(SETTINGS))
settings_layout = read(SETTINGS_LAYOUT)
check("settings layout has the prefer-native row and switch",
      '@+id/rowPreferNative"' in settings_layout and '@+id/swPreferNative"' in settings_layout)
check("settings switch starts from the saved preference",
      "isChecked = OnboardingChoices.preferNativeUi(this)" in settings)
check("settings switch writes the same preference",
      "OnboardingChoices.setPreferNativeUi(this, on)" in settings)
check("the whole settings row toggles the switch",
      re.search(r"R\.id\.rowPreferNative\)\.setOnClickListener \{ \w+\.toggle\(\) \}", settings) is not None)
for loc in ("values", "values-zh-rCN", "values-de", "values-pt-rBR", "values-th", "values-ru"):
    strings = read(os.path.join(RES, loc, "strings.xml"))
    missing = [k for k in ("settings_prefer_native", "settings_prefer_native_sub",
                           "ob_badge_recommended", "ob_ui_change_later")
               if '<string name="%s">' % k not in strings]
    check("%s has the new strings" % loc, not missing, "missing: %r" % missing)

# 11. 选中态
mark = fn_body(code, "private fun markCard(")
check("selected cards change stroke colour and width",
      "strokeColor" in mark and "strokeWidth" in mark and "colorPrimary" in mark)
check("selected cards change background from the accent-soft token",
      "setCardBackgroundColor" in mark and "dshAccentSoft" in mark)
check("selection refresh goes through markCard",
      fn_body(code, "private fun refreshSelection()").count("markCard(") == 3)

# 9. 三种接入方式（2026-12）
models = fn_body(code, "private fun buildModelCards()")
for res in ("ob_model_login", "ob_model_key", "ob_model_other", "ob_model_later"):
    check("model page offers %s" % res, "R.string.%s" % res in models)
check("next is blocked until a plausible key is typed", "modelPageReady()" in code and "ob_key_invalid" in code)
check("key field keeps the secret out of saved state", "isSaveEnabled = false" in code)
sign = read(os.path.join(KT, "engine", "DeepSeekSignIn.kt"))
for ep in ("account/getState", "account/startSignIn", "account/cancelSignIn"):
    check("sign-in client calls %s" % ep, '"%s"' % ep in sign)
standalone = read(os.path.join(KT, "engine", "StandaloneSignIn.kt"))
check("sign-in only opens the official /dsh/authorize page",
      'StandaloneSignIn.validDestination(raw)' in sign and "usageUrl" in sign
      and 'url.rawAuthority == "platform.deepseek.com"' in standalone
      and 'url.rawPath == "/dsh/authorize"' in standalone)
pend = read(os.path.join(KT, "engine", "PendingCredential.kt"))
check("pending key lands in refs.DEEPSEEK_API_KEY with 0600", 'REF = "DEEPSEEK_API_KEY"' in pend and "0x180" in pend)
sup = read(os.path.join(KT, "engine", "EngineSupervisor.kt"))
check("supervisor writes the pending key before spawning, guarded by the port probe",
      "PendingCredential.apply(ctx) { portInUse(120) }" in sup
      and sup.index("PendingCredential.apply(") < sup.index("private fun spawnEngine("))

print()
if all(checks):
    print("All onboarding v3 checks passed (%d checks)." % len(checks))
    sys.exit(0)
print("FAILED: %d of %d checks." % (checks.count(False), len(checks)))
sys.exit(1)
