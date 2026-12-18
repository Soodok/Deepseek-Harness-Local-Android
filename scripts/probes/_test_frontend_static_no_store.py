#!/usr/bin/env python3
"""`patch-frontend-static-no-store.py` 的语义与负对照探针。

## 这条补丁保护什么

冷启首屏白屏（私人反馈库 80fd70d6a5c9）。首页 index.html 由
`dsh-host-frontend-static` **每次请求现场渲染**，响应原本没有任何缓存指令；
而首页里的 bundle URL 带 rev（文件元信息哈希）。缓存住这份 shell 就等于缓存住
一组会失效的 URL —— 旧 shell 配新资源、或新 shell 配旧资源，首屏脚本对不上。

修法是**只给首页**加 `cache-control: no-store`，静态资源继续 no-cache + 弱 ETag。

## 本探针测什么（全部真跑，不做文本复述）

1. **夹具是真实产物**：两种形态的 serveStatic 源码原样内嵌在本文件（字符串常量），
   不依赖 `_runtime_bak/*.zip`（CI 上没有那个 zip）。若本地有 zip，额外校验夹具与
   真实产物逐字节一致（防夹具过期），没有则 SKIP。
2. **行为**：把补丁脚本对夹具的**真实输出**写盘，用 braces 截取 serveStatic
   源码，在 node 里构造假环境（假 readFile / renderIndex / createHash /
   STATIC_MISS_CODES / distRoot / distIndex / Response）后真跑，断言：
   · 请求 / 与 /index.html → 200 + `cache-control: no-store`；
   · 请求静态 css → **不含** no-store；beta.36 形态仍含 no-cache + 弱 ETag，
     If-None-Match 命中回 304；
   · 请求**另一个静态 .html** → 不含 no-store。这一条专抓「用 MIME 判首页」的
     偷懒写法：静态 .html 与首页共用 HTML_MIME，按 MIME 加头会顺带砍掉它的缓存。
3. **幂等**：连打两次文本不变。
4. **负对照**：在内存里把补丁的关键替换改成空操作 / 改成 MIME 判首页 / 一刀切，
   断言行为测试**必须变红**。（第一版手抄语义踩过：补丁改成空转，探针照样全绿。）
5. **入口**：目录形态只认 DSH_PATCH_TARGET（argv 路径必须被拒），zip 形态走
   --zip 且全量重写、其它成员不动。

用法：`python scripts/probes/_test_frontend_static_no_store.py`（在仓库任意位置）。
"""

from __future__ import annotations

import importlib.util
import io
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PATCH = os.path.join(ROOT, "scripts", "patch-frontend-static-no-store.py")
HARNESS = os.path.join(ROOT, "scripts", "probes", "_frontend_static_no_store.mjs")

MEMBER = "lib/node_modules/@deepseek-ai/dsh-host-frontend-static/lib/index.js"
OTHER_MEMBER = "lib/node_modules/@deepseek-ai/other-plugin/lib/index.js"

FAILURES: list[str] = []
CHECKS = 0

# ── 真实夹具：从 beta.36 runtime 与 _runtime_bak/rt-x86_64-current.zip 原样取出 ──
# 内嵌而非读 zip：CI 上没有 _runtime_bak（被 .gitignore 挡住），读 zip 会变成
# 长期假红。夹具与真实产物的逐字节一致性由第 8 节在本地有 zip 时校验。
FIXTURE_BETA36 = '''
async function serveStatic(request, distRoot, distIndex, authorizeIndex, renderIndex) {
	const target = resolve(normalize(join(distRoot, decodeURIComponent(new URL(request.url).pathname))));
	if (target !== distRoot && !target.startsWith(distRoot + sep)) return new Response(null, { status: 403 });
	let body;
	let headers;
	try {
		if (target === distRoot || target === distIndex) {
			const refusal = authorizeIndex();
			if (refusal !== void 0) return refusal;
			body = renderIndex(await readFile(distIndex, "utf8"));
			headers = { "content-type": HTML_MIME };
		} else {
			body = await readFile(target);
			const cache = {
				"cache-control": "no-cache",
				etag: `W/"${createHash("sha1").update(body).digest("base64url")}"`
			};
			if (request.headers.get("if-none-match") === cache.etag) return new Response(null, {
				status: 304,
				headers: cache
			});
			headers = {
				"content-type": MIME[extname(target)] ?? "application/octet-stream",
				...cache
			};
		}
	} catch (error) {
		if (!STATIC_MISS_CODES.has(error.code)) throw error;
		return new Response(null, { status: 404 });
	}
	if (request.method === "HEAD") return new Response(null, {
		status: 200,
		headers
	});
	return new Response(typeof body === "string" ? body : bytesBody(body), {
		status: 200,
		headers
	});
}
'''

FIXTURE_LEGACY = '''
async function serveStatic(pathname, res, distRoot, distIndex, authorizeIndex, renderIndex) {
	const target = resolve(normalize(join(distRoot, pathname)));
	if (target !== distRoot && !target.startsWith(distRoot + sep)) {
		res.writeHead(403);
		res.end();
		return;
	}
	let body;
	let type;
	try {
		if (target === distRoot || target === distIndex) {
			if (!authorizeIndex()) return;
			body = await renderIndex();
			type = HTML_MIME;
		} else {
			body = await readFile(target);
			type = MIME[extname(target)] ?? "application/octet-stream";
		}
	} catch (error) {
		if (!STATIC_MISS_CODES.has(error.code)) throw error;
		res.writeHead(404);
		res.end();
		return;
	}
	res.writeHead(200, { "content-type": type });
	res.end(body);
}
'''


def check(name: str, cond: bool, detail: str = "") -> bool:
    global CHECKS
    CHECKS += 1
    if cond:
        print("  PASS  " + name)
        return True
    print("  FAIL  " + name + ("  [" + detail + "]" if detail else ""))
    FAILURES.append(name)
    return False


def banner(title: str) -> None:
    print()
    print(title)


def load_patch_module():
    spec = importlib.util.spec_from_file_location("fsp_no_store", PATCH)
    if spec is None or spec.loader is None:
        raise SystemExit("错误：无法载入补丁脚本 " + PATCH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def run_harness(js_text: str, shape: str, tag: str) -> tuple[bool, str]:
    """把 js_text 写临时文件后跑 node 行为探针，返回 (是否全绿, 原始输出)。"""
    tmpdir = tempfile.mkdtemp(prefix="nostore-" + tag + "-")
    try:
        js_path = os.path.join(tmpdir, "index.js")
        with io.open(js_path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(js_text)
        proc = subprocess.run(
            ["node", HARNESS, js_path, shape],
            capture_output=True, text=True, encoding="utf-8", errors="replace",
        )
        out = (proc.stdout or "") + (proc.stderr or "")
        return proc.returncode == 0, out
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)


def assert_shape_behaviour(mod, fixture: str, shape: str, label: str) -> None:
    """对某形态：打补丁 → 真跑 → 逐条断言。全是行为断言，不是文本比对。"""
    patched, applied = mod.patch_text(fixture)
    if patched == fixture:
        check(label + ": patch changed the source", False, "patch_text was a no-op")
        return
    ok, out = run_harness(patched, shape, shape)
    tail = " | ".join(out.strip().splitlines()[-3:]) if out.strip() else "no output"
    check(label + ": node behaviour probe is green", ok, tail)
    for line in out.splitlines():
        if line.startswith("FAIL  "):
            check(label + ": harness " + line[6:].strip(), False)


def with_edits(mod, new_edits, old_edits):
    """上下文管理器：临时替换补丁模块的编辑表（负对照用），退出即还原。"""

    class _Ctx:
        def __enter__(self):
            self.saved = (mod.NEW_EDITS, mod.OLD_EDITS)
            mod.NEW_EDITS, mod.OLD_EDITS = new_edits, old_edits
            return mod

        def __exit__(self, *exc):
            mod.NEW_EDITS, mod.OLD_EDITS = self.saved
            return False

    return _Ctx()


def main() -> int:
    # Windows 控制台默认 cp1252，中文断言名会让整个探针 UnicodeEncodeError
    # 而不是报出真实结果。先兜底切 utf-8。
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass

    src = io.open(PATCH, encoding="utf-8").read()
    mod = load_patch_module()

    banner("== 1. 补丁自身契约 ==")
    check("patch has a stable idempotency marker",
          "[dsh-android: frontend-static no-store]" in src)
    check("targets dsh-host-frontend-static", "dsh-host-frontend-static" in src)
    check("supports directory targets", "def patch_dir" in src)
    check("supports zip targets", "def patch_zip" in src)
    check("directory target comes from DSH_PATCH_TARGET only",
          "DSH_PATCH_TARGET" in src and "os.environ.get" in src,
          "argv path would bypass the build caller contract")
    check("rejects argv paths for the directory form",
          "目录形态不接受 argv 路径" in src)
    check("supports --zip", "--zip" in src)
    check("zip rewrite goes through a temp file + os.replace",
          "os.replace(tmp, zip_path)" in src, "in-place rewrite cannot be rolled back")
    # 「静默跳过」的判据要分级，不能一刀切（2026-12-07 审查后的修订）：
    #   · 允许的唯一 WARN 是「这个 runtime 根本没有该引擎包」——那时补丁无事可做，
    #     而 fail-fast 会让构建永远红、重跑也救不回来（历史上 dsh-apiproxy 整包消失过）；
    #   · 「包在、锚点对不上」必须 SystemExit，绝不能 WARN 放过。
    warn_prints = [ln for ln in src.splitlines() if "WARN" in ln and "print" in ln]
    check("only the missing-package case may WARN-skip (at most 2 sites, dir + zip)",
          len(warn_prints) <= 2 and all("引擎包" in ln for ln in warn_prints),
          "unexpected WARN sites: " + str(warn_prints[:2]))
    check("anchor drift still fails fast (patch_text raises, not warns)",
          "raise SystemExit" in src and "patch_text" in src,
          "a drifted shape must break the build, not silently ship an unpatched runtime")
    check("every shape must hit exactly once",
          "all(c == 1 for c in counts)" in src and "if not hits and partial:" in src,
          "would tolerate a partial match or mask a drifted shape")

    banner("== 2. 夹具是真实产物（自检，不是复述补丁） ==")
    NEW_ANCHOR = "\t\t\theaders = { \"content-type\": HTML_MIME };"
    OLD_ANCHOR = "\tres.writeHead(200, { \"content-type\": type });"
    check("beta.36 fixture has exactly one new-shape anchor",
          FIXTURE_BETA36.count(NEW_ANCHOR) == 1)
    check("beta.36 fixture does NOT match the legacy shape",
          FIXTURE_BETA36.count(OLD_ANCHOR) == 0)
    check("legacy fixture has exactly one legacy writeHead anchor",
          FIXTURE_LEGACY.count(OLD_ANCHOR) == 1)
    check("legacy fixture does NOT match the new shape",
          FIXTURE_LEGACY.count(NEW_ANCHOR) == 0)
    for fx, tag in ((FIXTURE_BETA36, "beta.36"), (FIXTURE_LEGACY, "legacy")):
        check(tag + " fixture exposes serveStatic", "async function serveStatic(" in fx)
        check(tag + " fixture has no no-store yet", "no-store" not in fx)
        check(tag + " fixture keeps the static branch intact",
              "STATIC_MISS_CODES" in fx)

    banner("== 3. 行为：打补丁后真跑 serveStatic ==")
    assert_shape_behaviour(mod, FIXTURE_BETA36, "beta36", "beta.36")
    assert_shape_behaviour(mod, FIXTURE_LEGACY, "legacy", "legacy")

    banner("== 4. 幂等 ==")
    for fx, tag in ((FIXTURE_BETA36, "beta.36"), (FIXTURE_LEGACY, "legacy")):
        once, applied1 = mod.patch_text(fx)
        twice, applied2 = mod.patch_text(once)
        check(tag + ": second pass is a no-op", twice == once, str(applied2))
        check(tag + ": second pass reports already-patched",
              any("already" in a for a in applied2), str(applied2))
        check(tag + ": first pass applied the expected edits",
              bool(applied1) and "already" not in applied1[0], str(applied1))
        check(tag + ": second pass still carries no-store", "no-store" in twice)

    banner("== 5. 未知形态必须显式失败 ==")
    drifted = FIXTURE_BETA36.replace(NEW_ANCHOR, "headers = {};")
    for bad, why in (
        ("async function serveStatic() { res.writeHead(200, {}); }", "no known anchor"),
        (drifted, "anchor drifted"),
    ):
        try:
            mod.patch_text(bad)
            check("unknown shape raises SystemExit (" + why + ")", False, "silently returned")
        except SystemExit as exc:
            msg = str(exc)
            check("unknown shape raises SystemExit (" + why + ")",
                  "误" in msg, msg[:90])
            check("diagnosis prints per-anchor counts (" + why + ")",
                  "锚点计数" in msg, msg[:120])
            check("diagnosis names the file size (" + why + ")", "字节" in msg, msg[:120])

    # 半打状态（标记在、代码没改）也必须报错，不能被幂等分支吞掉。
    half = FIXTURE_BETA36 + "\n// [dsh-android: frontend-static no-store]\n"
    try:
        mod.patch_text(half)
        check("half-patched file is rejected", False, "marker alone was accepted")
    except SystemExit as exc:
        check("half-patched file is rejected", "半打状态" in str(exc), str(exc)[:120])

    banner("== 6. 负对照：把关键替换改坏，行为测试必须变红 ==")
    saved_new, saved_old = mod.NEW_EDITS, mod.OLD_EDITS

    # N1：replacement 变空操作（只保留原锚点）—— 等于完全没加 no-store。
    noop_new = tuple((lbl, a, a) for lbl, a, _r in saved_new)
    noop_old = tuple((lbl, a, a) for lbl, a, _r in saved_old)
    with with_edits(mod, noop_new, noop_old):
        for fx, shape, label in (
            (FIXTURE_BETA36, "beta36", "beta.36"),
            (FIXTURE_LEGACY, "legacy", "legacy"),
        ):
            patched, _applied = mod.patch_text(fx)
            ok, out = run_harness(patched, shape, "noop-" + shape)
            check("N1 no-op replacement turns " + label + " probe RED", not ok,
                  "probe stayed green -> the test is vacuous")
            check("N1 fails specifically on the index header (" + label + ")",
                  "index (/): cache-control is no-store" in out, out.strip()[-160:])

    # N2：一刀切把 no-store 泼给所有响应 —— 静态资源必须被抓住。
    blanket_old = tuple(
        (
            lbl,
            a,
            'res.writeHead(200, { "content-type": type, "cache-control": "no-store" });',
        )
        if lbl == "writehead-index-only"
        else (lbl, a, r)
        for lbl, a, r in saved_old
    )
    with with_edits(mod, saved_new, blanket_old):
        patched, _ = mod.patch_text(FIXTURE_LEGACY)
        ok, out = run_harness(patched, "legacy", "broadcast")
        check("N2 blanket no-store turns the legacy probe RED", not ok,
              "static assets would lose their cache")
        check("N2 is caught on the static css asset",
              "static css: cache-control is NOT no-store" in out, out.strip()[-160:])

    # N3：改用「type === HTML_MIME 就加 no-store」的偷懒写法 —— 静态 .html 必须被抓住。
    mime_old = tuple(
        (
            lbl,
            a,
            'res.writeHead(200, type === HTML_MIME ? { "content-type": type, '
            '"cache-control": "no-store" } : { "content-type": type });',
        )
        if lbl == "writehead-index-only"
        else (lbl, a, r)
        for lbl, a, r in saved_old
    )
    with with_edits(mod, saved_new, mime_old):
        patched, _ = mod.patch_text(FIXTURE_LEGACY)
        ok, out = run_harness(patched, "legacy", "mimegate")
        check("N3 MIME-gated no-store turns the legacy probe RED", not ok,
              "static .html shares HTML_MIME with the index")
        check("N3 is caught on the other static .html",
              "static other.html: cache-control is NOT no-store" in out, out.strip()[-160:])

    banner("== 7. 入口形态：目录 + zip（真写盘） ==")
    tmpdir = tempfile.mkdtemp(prefix="nostore-entry-")
    try:
        # 7a 目录形态：DSH_PATCH_TARGET 指向解压后的 runtime 根。
        root = os.path.join(tmpdir, "runtime")
        target = os.path.join(root, *MEMBER.split("/"))
        os.makedirs(os.path.dirname(target))
        with io.open(target, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(FIXTURE_BETA36)
        env = dict(os.environ)
        env["DSH_PATCH_TARGET"] = root
        env["PYTHONIOENCODING"] = "utf-8"
        proc = subprocess.run(
            [sys.executable, PATCH], capture_output=True, text=True,
            encoding="utf-8", errors="replace", env=env,
        )
        check("directory form succeeds via DSH_PATCH_TARGET", proc.returncode == 0,
              ((proc.stdout or "") + (proc.stderr or "")).strip()[-220:])
        on_disk = io.open(target, encoding="utf-8").read()
        check("directory form rewrote the file on disk", "no-store" in on_disk)
        ok, out = run_harness(on_disk, "beta36", "dir")
        check("directory form output passes the behaviour probe", ok, out.strip()[-200:])
        # 再跑一次：幂等，且退出码仍是 0（构建链不能因为重跑而红）。
        proc2 = subprocess.run(
            [sys.executable, PATCH], capture_output=True, text=True,
            encoding="utf-8", errors="replace", env=env,
        )
        check("directory form re-run exits 0 (idempotent for the build chain)",
              proc2.returncode == 0, ((proc2.stdout or "") + (proc2.stderr or "")).strip()[-180:])
        check("directory form re-run leaves bytes unchanged",
              io.open(target, encoding="utf-8").read() == on_disk)

        # 7b 目录形态拒绝 argv 路径（构建调用方的约定）。
        proc3 = subprocess.run(
            [sys.executable, PATCH, root], capture_output=True, text=True,
            encoding="utf-8", errors="replace", env=dict(os.environ),
        )
        check("argv path without DSH_PATCH_TARGET is rejected", proc3.returncode != 0,
              ((proc3.stdout or "") + (proc3.stderr or "")).strip()[-160:])

        # 7c zip 形态：合成含参照成员的 zip，打完后其它成员必须逐字节不变。
        zip_path = os.path.join(tmpdir, "runtime.zip")
        decoy = b"module.exports = { untouched: true };\n"
        with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr(MEMBER, FIXTURE_LEGACY)
            z.writestr(OTHER_MEMBER, decoy)
        proc4 = subprocess.run(
            [sys.executable, PATCH, "--zip", zip_path], capture_output=True, text=True,
            encoding="utf-8", errors="replace", env=dict(os.environ),
        )
        check("zip form succeeds", proc4.returncode == 0,
              ((proc4.stdout or "") + (proc4.stderr or "")).strip()[-220:])
        with zipfile.ZipFile(zip_path) as z:
            patched_member = z.read(MEMBER).decode("utf-8")
            decoy_after = z.read(OTHER_MEMBER)
        check("zip form rewrote the member", "no-store" in patched_member)
        check("zip form left the other member byte-identical", decoy_after == decoy)
        ok, out = run_harness(patched_member, "legacy", "zip")
        check("zip form output passes the behaviour probe", ok, out.strip()[-200:])
        check("zip form leaves no .tmp litter", not os.path.exists(zip_path + ".tmp"))
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)

    banner("== 8. 本地有真运行时则校验夹具未过期 ==")
    real = {
        "beta.36": os.path.join(ROOT, ".scratch", "dl", "runtime-v1.6.0-beta.36-arm64.zip"),
        "legacy": os.path.join(ROOT, "_runtime_bak", "rt-x86_64-current.zip"),
    }
    fixtures = {"beta.36": FIXTURE_BETA36, "legacy": FIXTURE_LEGACY}
    for tag, zpath in real.items():
        if not os.path.isfile(zpath):
            print("  SKIP  " + tag + " real runtime absent (" + os.path.relpath(zpath, ROOT) + ")")
            continue
        try:
            with zipfile.ZipFile(zpath) as z:
                actual = z.read(MEMBER).decode("utf-8")
        except (KeyError, zipfile.BadZipFile) as exc:
            check(tag + " fixture matches the real runtime", False, str(exc)[:120])
            continue
        # 夹具是 serveStatic 片段，不是整文件：用「片段在整文件里」校验即可。
        check(tag + " fixture is still contained in the real runtime",
              fixtures[tag] in actual,
              "fixture drifted; re-extract from the runtime zip")

    print("\n" + str(CHECKS - len(FAILURES)) + "/" + str(CHECKS) + " checks passed")
    if FAILURES:
        print("FAILED:")
        for name in FAILURES:
            print("  -", name)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
