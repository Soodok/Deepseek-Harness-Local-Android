#!/usr/bin/env python3
"""client-modules「HTML did not preload」诊断补丁的**行为**回归。

反馈 80fd70d6a5c9：白屏时唯一的线索是那句 throw，而它区分不了三种成因：
① <script src> 压根没进 HTML；② 标签在但 404 / 被 Service Worker 拦截；
③ 请求成功但脚本执行报错。补丁把三样现场证据拼进消息，本探针证明它真的拼上了，
并且证明「没拼上」时判据会红。

判据都来自**真实产物**，不是手写近似：

  scripts/probes/data/client-modules-boot-injections.js
      bootInjections() 全文，从 .scratch/dl/runtime-v1.6.0-beta.36-arm64.zip 的
      lib/node_modules/@deepseek-ai/dsh-client-modules/lib/index.js 原样切出
      （beta.19 那份字节完全一致：1731 字节，sha256 697a36a4…）。

断言分组：

  A 补丁器：锚点恰好命中一处、幂等（连打两次文本不变）、未知形态显式失败；
  B 模板安全：补丁体与**补丁产物**里反引号 0 个、模板插值只有既有的那 1 处 ——
    并且这条判据**能被最小破坏触发**（插一个插值序列或一个反引号立刻变红）；
  C 行为：把补丁后的函数交给 node **真跑** —— 由引擎自己求值外层模板，再执行产出
    的 queue 源码，在空队列上调 create()；断言消息同时含原句与三个诊断段键名，
    健康环境里还要看到真实的 responseStatus / duration / controlling；
  D 退化：没有 document / performance / navigator，或它们一读就抛时，**仍然抛出原句**
    （取证失败不许改变「抛错」这一行为本身）；
  E 负对照：把 replacement 在内存里换成空操作，**C 组的同一份判据表**必须全红
    （只剩「原句仍在」仍绿）—— 证明 C 组不是假绿。

跑法：python3 scripts/probes/_test_client_modules_diagnostics.py
"""
import difflib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PATCHER = os.path.join(ROOT, "scripts", "patch-client-modules-diagnostics.py")
FIXTURE = os.path.join(ROOT, "scripts", "probes", "data", "client-modules-boot-injections.js")

ORIGINAL_SENTENCE = "client-modules: HTML did not preload"
MARKER = "[dsh-android: client-modules-diagnostics]"
TICK = chr(96)
INTERP = "$" + "{"

# Windows 控制台默认 cp1252，中文断言标签会直接炸在 print 上（本机实测）。
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")

ok = 0
fail = 0


def check(label, cond, extra=""):
    global ok, fail
    if cond:
        ok += 1
        print("  ok   %s" % label)
    else:
        fail += 1
        print("  FAIL %s%s" % (label, ("  -> " + str(extra)) if extra else ""))


def load_patcher():
    """把补丁脚本当模块导入（探针必须用它本体，不能复制一份逻辑）。"""
    spec = importlib.util.spec_from_file_location("cmd_diag_patcher", PATCHER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read(path):
    with io.open(path, encoding="utf-8") as f:
        return f.read()


# ── C / E 共用的同一份判据表 ─────────────────────────────────────────
# 负对照要「用同一把尺子量两种产物」，否则它只能证明自己红，证明不了 C 组真。
DIAG_MESSAGE_CHECKS = (
    ("原句仍在", lambda m: ORIGINAL_SENTENCE in m),
    ("script tags 段", lambda m: "script tags: " in m),
    ("performance 段", lambda m: "performance: " in m),
    ("service worker 段", lambda m: "service worker: " in m),
    ("真实 responseStatus 404", lambda m: "responseStatus: 404" in m),
    ("取整 duration 13ms", lambda m: "duration: 13ms" in m),
    ("匹配到的 script src", lambda m: "/plugins/market/client.js" in m),
    ("service worker controlling", lambda m: "service worker: controlling" in m),
)


def diagnostics_verdict(message):
    """对一条诊断消息跑完整判据表，返回 (通过项, 失败项)。"""
    passed = []
    missing = []
    for label, fn in DIAG_MESSAGE_CHECKS:
        try:
            good = bool(fn(message))
        except Exception:  # noqa: BLE001
            good = False
        (passed if good else missing).append(label)
    return passed, missing
def added_code(before, after):
    """从两份文本里取出「补丁真正新增的代码块」—— 产物级判据的对象。

    不拿我生成的那份 REPLACEMENT 自查（那是自证），而是对产物与原文做逐行差异，
    把插入的行拼回来：这才是真正会被嵌进外层模板的那段字节。
    """
    added = []
    for line in difflib.unified_diff(before.splitlines(), after.splitlines(), lineterm="", n=0):
        if line.startswith(("+++", "---", "@@")):
            continue
        if line.startswith("+"):
            added.append(line[1:])
    return "\n".join(added)

# 执行用的两段 JS 放在 data/ 里，避免 python 源码里出现反引号/插值序列（那正是被测风险本身）。
HARNESS_HEAD_PATH = os.path.join(ROOT, "scripts", "probes", "data", "client-modules-diag-harness-head.js")
HARNESS_TAIL_PATH = os.path.join(ROOT, "scripts", "probes", "data", "client-modules-diag-harness-tail.js")


def run_harness(boot_injections_src):
    """由 node 真跑 bootInjections：引擎自己求值外层模板，再执行产出的 queue 源码。

    boot_injections_src 是**补丁前/后**的整段函数文本；这里不模拟任何东西。
    """
    harness = read(HARNESS_HEAD_PATH) + boot_injections_src + read(HARNESS_TAIL_PATH)
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "diag_harness.js")
        with io.open(path, "w", encoding="utf-8") as f:
            f.write(harness)
        proc = subprocess.run(
            ["node", path], capture_output=True, text=True,
            encoding="utf-8", errors="replace",
        )
        return proc.returncode, (proc.stdout or ""), (proc.stderr or "")


def parse_out(stdout):
    try:
        return json.loads(stdout.strip().splitlines()[-1])
    except Exception:  # noqa: BLE001
        return {}
def main():
    for path in (PATCHER, FIXTURE, HARNESS_HEAD_PATH, HARNESS_TAIL_PATH):
        if not os.path.isfile(path):
            print("FAIL missing %s" % path)
            return 1

    patcher = load_patcher()
    fixture = read(FIXTURE)

    print("A 补丁器")
    # 补丁器自己会 fail-fast（模板风险 / 锚点异常都会 SystemExit）。这里接住它并
    # 落成一条 FAIL，而不是让整份探针崩在 traceback 上 —— 否则「红」是红在崩，
    # 看不出是哪条判据抓到的（变异测试里第一版就是这么含混）。
    try:
        patched, applied = patcher.patch_text(fixture)
    except SystemExit as exc:
        check("A1 补丁器对真实夹具能打上补丁（它自己 fail-fast 了）", False, str(exc))
        print("")
        print("%d passed, %d failed" % (ok, fail))
        return 1
    check("A1 锚点恰好命中一处并打上补丁", applied == ["throw-enriched"], applied)
    check("A2 补丁标记写入", MARKER in patched)
    check("A3 原句仍在消息里（不是把原句换掉了）", ORIGINAL_SENTENCE in patched)
    check("A4 补丁后文本与原文不同", patched != fixture)

    again, applied_again = patcher.patch_text(patched)
    check("A5 幂等：第二次打补丁文本完全不变", again == patched,
          "%d vs %d" % (len(again), len(patched)))
    check("A6 幂等：第二次报告 already-patched", applied_again == ["already-patched"], applied_again)

    # 未知形态必须显式失败（不许静默跳过）
    broken = fixture.replace("if(registration===undefined)throw",
                             "if(registration===void 0)throw", 1)
    try:
        patcher.patch_text(broken)
        check("A7 未知形态显式失败（SystemExit）", False, "没有抛错，静默跳过了")
    except SystemExit as exc:
        check("A7 未知形态显式失败（SystemExit）", "命中" in str(exc), str(exc))

    # 半打补丁也要失败：把补丁产物里的诊断代码删掉，只留标记
    half = patched.replace("var diagScriptTags=", "var diagScriptTagsRemoved=", 1)
    try:
        patcher.patch_text(half)
        check("A8 半打补丁显式失败（不许当成 already-patched 收工）", False, "静默通过了")
    except SystemExit as exc:
        check("A8 半打补丁显式失败（不许当成 already-patched 收工）", True, str(exc))

    print("B 模板安全（防「模板里嵌模板」回归）")
    hazards = patcher.template_hazards(patcher.REPLACEMENT)
    check("B1 补丁体本身无模板风险（反引号 / 非法插值）", hazards == [], hazards)
    check("B2 补丁体里反引号 0 个", TICK not in patcher.REPLACEMENT)

    # 判据对象 = 补丁**产物**里真正新增的代码（逐行 diff 出来），而不是只看我生成的
    # REPLACEMENT 字符串 —— 后者是自证，前者才是真的会被嵌进外层模板的字节。
    inserted = added_code(fixture, patched)
    check("B3 能取到补丁新增的代码块（diff 非空）", len(inserted.splitlines()) > 5,
          "%d 行" % len(inserted.splitlines()))
    check("B4 补丁新增代码里反引号 0 个", TICK not in inserted,
          inserted[inserted.find(TICK):][:60] if TICK in inserted else "")
    check("B5 补丁新增代码里模板插值只有 throw 行原有的那 1 处",
          inserted.count(INTERP) == 1, inserted.count(INTERP))
    check("B6 整份索引文件的反引号数量不变（模板边界没被破坏）",
          patched.count(TICK) == fixture.count(TICK),
          "%d vs %d" % (patched.count(TICK), fixture.count(TICK)))

    # 最小破坏：直接对**补丁产物**动手（那才是真正进 HTML 的字节），产物级判据必须变红
    product_expr = patched.replace(
        "var diagClip", "var diagLeak=\"" + INTERP + "window.x}\"\n      var diagClip", 1)
    product_hazards = patcher.template_hazards(added_code(fixture, product_expr))
    check("B7 最小破坏-产物里插一个模板插值 -> 判据变红", product_hazards != [], product_hazards)
    product_tick = patched.replace(
        "var diagClip", "var diagTick=" + TICK + TICK + "\n      var diagClip", 1)
    tick_hazards = patcher.template_hazards(added_code(fixture, product_tick))
    check("B8 最小破坏-产物里插一个反引号 -> 判据变红", tick_hazards != [], tick_hazards)

    # 真产物：补丁后仍是合法 JS
    with tempfile.TemporaryDirectory() as tmp:
        js_path = os.path.join(tmp, "index.js")
        with io.open(js_path, "w", encoding="utf-8") as f:
            f.write(patched)
        proc = subprocess.run(["node", "--check", js_path], capture_output=True,
                              text=True, encoding="utf-8", errors="replace")
        check("B9 node --check 通过（补丁后仍是合法 JS）", proc.returncode == 0,
              (proc.stdout or "") + (proc.stderr or ""))

    print("C 行为：node 真跑补丁后的 bootInjections")
    code, stdout, stderr = run_harness(patched)
    check("C0 补丁后的函数能被 node 执行（退出 0）", code == 0, (stdout + stderr)[-800:])
    data = parse_out(stdout)
    check("C0b 输出可解析为 JSON", bool(data), stdout[-400:])

    healthy = data.get("healthy") or {}
    healthy_msg = healthy.get("message") or ""
    passed, missing = diagnostics_verdict(healthy_msg)
    check("C1 空队列调 create() 会抛错", healthy.get("thrown") is True, healthy)
    check("C2 抛的仍是 Error（不是取证事故）", healthy.get("name") == "Error", healthy.get("name"))
    check("C3 判据表全绿（%d 项）" % len(DIAG_MESSAGE_CHECKS),
          missing == [], "%s\n  消息：%s" % (missing, healthy_msg))

    no_tags = (data.get("no_tags") or {}).get("message") or ""
    check("C4 没有匹配标签时写 script tags: none", "script tags: none" in no_tags, no_tags)
    check("C5 没有 responseStatus 时写 unknown", "responseStatus: unknown" in no_tags, no_tags)
    check("C6 controller 为空时写 service worker: none", "service worker: none" in no_tags, no_tags)

    no_sw = (data.get("no_sw") or {}).get("message") or ""
    check("C7 无 serviceWorker 支持时写 unsupported", "service worker: unsupported" in no_sw, no_sw)
    check("C8 没有资源条目时写 performance: none", "performance: none" in no_sw, no_sw)

    print("D 退化：取证失败不许改变「抛错」本身")
    hostile = data.get("hostile") or {}
    hmsg = hostile.get("message") or ""
    check("D1 探针一读就抛时仍然抛错", hostile.get("thrown") is True, hostile)
    check("D2 仍含原句", ORIGINAL_SENTENCE in hmsg, hmsg)
    check("D3 探针异常降级为 probe-failed（不炸掉消息）", "probe-failed" in hmsg, hmsg)

    bare = data.get("bare") or {}
    bmsg = bare.get("message") or ""
    check("D4 完全没有 document/performance/navigator 时仍然抛错", bare.get("thrown") is True, bare)
    check("D5 仍含原句", ORIGINAL_SENTENCE in bmsg, bmsg)
    check("D6 bare 环境里 service worker 写 unsupported", "service worker: unsupported" in bmsg, bmsg)

    happy = data.get("happy") or {}
    check("D7 命中时 create 正常返回（诊断分支没伤到正路）",
          happy.get("thrown") is False and (happy.get("result") or {}).get("ok") is True, happy)
    check("D8 执行出来的 queue 源码里没有反引号",
          data.get("queue_has_backtick") is False, data.get("queue_has_backtick"))

    print("E 负对照：把 replacement 换成空操作，C 组的同一份判据表必须全红")
    # 「replacement 换成空操作」的字面含义：锚点原样留在原处，什么也没加。
    noop_text = fixture
    code2, stdout2, stderr2 = run_harness(noop_text)
    check("E0 空操作版本仍能执行（红的是判据不是执行）", code2 == 0, (stdout2 + stderr2)[-800:])
    data2 = parse_out(stdout2)
    noop_msg = (data2.get("healthy") or {}).get("message") or ""
    check("E1 空操作版本仍抛原句（否则对照无效）", ORIGINAL_SENTENCE in noop_msg, noop_msg)
    n_passed, n_missing = diagnostics_verdict(noop_msg)
    diag_only = [c for c in DIAG_MESSAGE_CHECKS if not c[0].startswith("原句")]
    check("E2 空操作版本只剩「原句」绿，其余 %d 项全红" % (len(DIAG_MESSAGE_CHECKS) - 1),
          len(n_passed) == 1 and len(n_missing) == len(DIAG_MESSAGE_CHECKS) - 1,
          "passed=%s missing=%s" % (n_passed, n_missing))
    check("E3 空操作版本与补丁版本的判据结果**不同**（说明尺子确实在量东西）",
          n_missing != [], n_missing)
    check("E4 空操作版本没有 responseStatus", "responseStatus: " not in noop_msg, noop_msg)
    check("E5 负对照用的判据条数与 C 组一致", len(diag_only) == len(DIAG_MESSAGE_CHECKS) - 1, len(diag_only))

    print("")
    print("%d passed, %d failed" % (ok, fail))
    return 1 if fail else 0


if __name__ == "__main__":
    sys.exit(main())
