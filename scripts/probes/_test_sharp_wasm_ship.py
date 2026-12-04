#!/usr/bin/env python3
"""发布期断言：runtime 里必须真有 sharp 的 wasm 回退（2026-11-30 用户第 6~7 次报同一问题）

## 背景（真机取证，不是推测）
2026-11-30 在 HONOR PLZ110 / Android 16 / vC552（beta.177）上跑：

    platform=android arch=arm64 node=v24.22.3
    LOADSECTION_FAIL len=359
    Could not load the "sharp" module using the android-arm64 runtime
    Possible solutions: - Manually install libvips >= 8.18.7 ...

同时目录里**只有** `@img/colour` —— `@img/sharp-wasm32` 与 `@emnapi` 都不存在。
而官方 beta.19 / beta.36 运行时里两样都在 ⇒ 设备上那只包不是这两条链路产出的，
或第 3.5 段的 npm 在不同 runner 上给出了不同结果（linux-x64 装上了、wasm32 没装）。

## 关键机制（这解释了「本机能加载、真机必失败」）
`@img/sharp-wasm32` **不是** sharp 的 optionalDependency。它是
`@img/sharp-webcontainers-wasm32` / `@img/sharp-freebsd-wasm32` 的普通依赖，
而这两个壳包的 os/cpu 与 x86_64 Linux runner 不匹配 → npm 只装壳包、不装 wasm32。
于是 runner 上有 `@img/sharp-linux-x64`（能被 dlopen，本机一切正常），
该目录随后被 collect 第 4 段删掉 → 真机上既无 native 也无 wasm。

## 本探针断言什么
1. `collect-termux-runtime.sh` 里存在显式安装 `@img/sharp-wasm32` 的段（缺失即漏修）；
2. 存在发布期硬断言段，且**对真实的残缺目录能转红**（负对照，不是恒绿）；
3. 对真实完好产物（从官方 beta.19 / beta.36 运行时抽出来的子树）必须转绿；
4. 官方 beta.19 的 sharp.mjs 里没有 android case（证明「只打补丁不够」，
   补丁与资产缺一不可）；beta.36 有 —— 说明补丁链路本身是通的。

跑法：python3 scripts/probes/_test_sharp_wasm_ship.py
"""
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
COLLECT = os.path.join(ROOT, "scripts", "collect-termux-runtime.sh")
ZIPS = [
    os.path.join(ROOT, "_runtime_bak", "rt-x86_64-current.zip"),
    os.path.join(ROOT, ".scratch", "dl", "runtime-v1.6.0-beta.19-arm64.zip"),
    os.path.join(ROOT, ".scratch", "dl", "runtime-v1.6.0-beta.36-arm64.zip"),
]


def assertion_py() -> str:
    """从 collect 里把那段发布期断言的 python 原文抠出来（单一真源，避免两处漂移）。"""
    text = io.open(COLLECT, encoding="utf-8").read()
    # 不用正则：heredoc 里的 \$ 在 raw string 里会被当成锚点，踩过一次。
    head = 'python3 - "$ROOT" <<' + chr(39) + 'PY' + chr(39) + chr(10)
    start = text.find(head)
    if start < 0:
        raise SystemExit("collect 里找不到 sharp wasm 断言段（被删了？）")
    start += len(head)
    end = text.find(chr(10) + "PY" + chr(10), start)
    if end < 0:
        raise SystemExit("sharp wasm 断言段没有收尾 PY（heredoc 被改坏了？）")
    return text[start:end]


def install_block() -> str | None:
    """把 collect 里「缺失则显式安装 @img/sharp-wasm32」那段 shell 原样截出来。"""
    text = io.open(COLLECT, encoding="utf-8").read()
    start = text.find('if [ ! -f "$ROOT/lib/node_modules/@img/sharp-wasm32/lib/"*.node.wasm ]')
    if start < 0:
        return None
    end = text.find(chr(10) + "fi" + chr(10), start)
    if end < 0:
        return None
    return text[start:end + len(chr(10) + "fi" + chr(10))]


def run_assertion(root: str) -> tuple[int, str]:
    src = assertion_py().replace("sys.argv[1]", repr(root))
    proc = subprocess.run([sys.executable, "-c", src], capture_output=True, text=True,
                          encoding="utf-8", errors="replace")
    return proc.returncode, (proc.stdout or "") + (proc.stderr or "")


def extract_sharp(zip_path: str, dest: str) -> bool:
    if not os.path.isfile(zip_path):
        return False
    with zipfile.ZipFile(zip_path) as z:
        for name in z.namelist():
            if ("@img/sharp-wasm32" in name or "@emnapi/runtime" in name
                    or "sharp/dist/" in name):
                z.extract(name, dest)
    return True


def main() -> int:
    ok = fail = 0

    def check(label, cond, extra=""):
        nonlocal ok, fail
        if cond:
            ok += 1
            print("  ok   %s" % label)
        else:
            fail += 1
            print("  FAIL %s%s" % (label, ("  -> " + extra) if extra else ""))

    text = io.open(COLLECT, encoding="utf-8").read()
    check("1 显式安装段存在", "sharp-wasm32 未随依赖树带上" in text)
    check("2 发布期硬断言段存在", "sharp wasm fallback missing" in text)
    check("3 安装段会补 @emnapi", "@emnapi" in text.split("sharp wasm fallback missing")[0])

    # 负对照：残缺目录（只有 @img/colour，没有 wasm32/emnapi）必须非零
    with tempfile.TemporaryDirectory() as tmp:
        nm = os.path.join(tmp, "lib", "node_modules", "@img", "colour")
        os.makedirs(nm)
        io.open(os.path.join(nm, "package.json"), "w", encoding="utf-8").write("{}")
        code, out = run_assertion(tmp)
        check("4 负对照：缺 wasm32 的目录必须转红", code != 0, out.strip()[:200])

        # 半残：wasm 在但 @emnapi 缺 —— 真机报 "libvipsVersion is not a function" 的那种
        nm2 = os.path.join(tmp, "lib", "node_modules", "@img", "sharp-wasm32")
        os.makedirs(os.path.join(nm2, "lib"))
        io.open(os.path.join(nm2, "lib", "sharp-wasm32-0.35.5.node.wasm"), "wb").write(b"x")
        io.open(os.path.join(nm2, "index.cjs"), "w").write("module.exports={}")
        io.open(os.path.join(nm2, "versions.json"), "w").write("{}")
        code2, out2 = run_assertion(tmp)
        check("5 半残：有 wasm 但缺 @emnapi 也必须红", code2 != 0, out2.strip()[:200])

    # 正对照：真实完好产物必须绿（两份官方运行时 + 仓库内 x86_64 zip）
    for zip_path in ZIPS:
        if not os.path.isfile(zip_path):
            continue
        label = os.path.basename(zip_path)
        with tempfile.TemporaryDirectory() as tmp:
            extract_sharp(zip_path, tmp)
            code3, out3 = run_assertion(tmp)
            check("6 正对照 %s 必须绿" % label, code3 == 0, out3.strip()[:200])

    # ── 行为组：把 collect 里「缺失则显式安装」那段 shell 真截出来执行 ──
    # 判据必须双向：缺 → 真装上（并补 @emnapi）；有 → 真跳过、不重复装。
    # 只做字符串断言等于没测 —— 装上的是空目录也能「绿」。
    block = install_block()
    check('7a 安装块可截取', block is not None and 'sharp-wasm32' in block)
    for label, with_wasm, expect_wasm, expect_emnapi, expect_note in (
        ('7b 缺 wasm → 必须补装 wasm 与 @emnapi', False, True, True, True),
        ('7c 已有 wasm → 必须跳过（不重复装）', True, True, False, False),
    ):
        work = tempfile.mkdtemp(prefix='sharp-install-')
        try:
            root = os.path.join(work, 'root')
            sdir = os.path.join(root, 'lib', 'node_modules', 'sharp')
            os.makedirs(sdir)
            io.open(os.path.join(sdir, 'package.json'), 'w', encoding='utf-8').write(
                '{"name":"sharp","version":"0.35.5"}')
            if with_wasm:
                d = os.path.join(root, 'lib', 'node_modules', '@img', 'sharp-wasm32', 'lib')
                os.makedirs(d)
                io.open(os.path.join(d, 'sharp-wasm32-0.35.5.node.wasm'), 'wb').write(b'x')
            env = dict(os.environ, ROOT=root, WORK=work)
            proc = subprocess.run(['bash', '-c', block], capture_output=True, text=True,
                                  encoding='utf-8', errors='replace', env=env, timeout=900)
            wd = os.path.join(root, 'lib', 'node_modules', '@img', 'sharp-wasm32', 'lib')
            wasm = [n for n in os.listdir(wd) if n.endswith('.node.wasm')] if os.path.isdir(wd) else []
            emnapi = os.path.isfile(os.path.join(root, 'lib', 'node_modules', '@emnapi',
                                            'runtime', 'package.json'))
            note = '未随依赖树带上' in (proc.stdout or '')
            check(label, proc.returncode == 0 and bool(wasm) == expect_wasm
                  and emnapi == expect_emnapi and note == expect_note,
                  ((proc.stdout or '') + (proc.stderr or '')).strip()[-200:])
        finally:
            shutil.rmtree(work, ignore_errors=True)

    # 补丁与资产缺一不可：两份官方产物做正/负对照。
    # beta.19 有 wasm 却没有 android case → 只补资产不补补丁，真机照样加载失败；
    # beta.36 两者都有 → 证明「补丁 + 资产」这条链路本身是通的。
    b19 = ZIPS[1]
    b36 = ZIPS[2]
    if os.path.isfile(b19) and os.path.isfile(b36):
        def mjs(zp):
            with zipfile.ZipFile(zp) as z:
                return z.read("lib/node_modules/sharp/dist/sharp.mjs").decode("utf-8", "replace")
        check("8 beta.19 的 sharp.mjs 没有 android case（只补资产≠修好）",
              'case "android-arm64"' not in mjs(b19))
        check("9 beta.36 的 sharp.mjs 有 android case（补丁链路是通的）",
              'case "android-arm64"' in mjs(b36))

    print()
    print("%d passed, %d failed" % (ok, fail))
    return 1 if fail else 0


if __name__ == "__main__":
    sys.exit(main())
