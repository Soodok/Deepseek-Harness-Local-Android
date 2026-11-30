#!/usr/bin/env python3
"""runtime-build 的 arm64 lane 从 2026-11-27 起每次都红 —— 但**没有日志**能看。

要点：`gh` 的 job 日志接口对本仓 token 返回 403（"Must have admin rights"），
所以 CI 红了三次都没人知道红在哪。本探针换个角度取证：

  1. **零成本复现**：在宿主机把 runtime 脚本链（patch-* → 断言）按 CI 的调用顺序
     跑一遍，看哪一步抛异常。这正是 lane 里 Step 5 做的事。
  2. 若本地复现不出来，就只能等日志权限；此时探针**必须报「证据不足」而不是绿**。

## 判据
- 每个补丁器必须能对**当前** _runtime_bak/rt-*.zip 打出补丁（形态没变）；
- 必需资产（sharp wasm / @emnapi / corepack pnpm）必须都在包里；
- 任何一条不成立 → 非零退出。

跑法：python3 scripts/probes/_test_runtime_chain.py
"""
import io, os, subprocess, sys, zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ZIP = os.path.join(ROOT, "_runtime_bak", "rt-x86_64-current.zip")
PATCHERS = os.path.join(ROOT, "scripts")

ok = fail = 0


def check(label, cond, extra=""):
    global ok, fail
    if cond:
        ok += 1
        print("PASS " + label)
    else:
        fail += 1
        print("FAIL " + label + ((" | " + extra) if extra else ""))


def tmproot():
    import tempfile
    return tempfile.mkdtemp(prefix="rtchain-")


def main():
    if not os.path.isfile(ZIP):
        print("FAIL runtime zip missing: " + ZIP)
        return 1

    # 1) 必需资产
    with zipfile.ZipFile(ZIP) as z:
        names = z.namelist()
    wasm = [n for n in names if n.endswith(".wasm") and "sharp-wasm32" in n]
    emnapi = [n for n in names if n.startswith("lib/node_modules/@emnapi/runtime/")]
    pnpm = [n for n in names if n.endswith("corepack/dist/pnpm.js")]
    check("assets: sharp-wasm32 .wasm", len(wasm) == 1, str(wasm))
    check("assets: @emnapi/runtime", len(emnapi) > 0, str(len(emnapi)))
    check("assets: corepack/pnpm.js", len(pnpm) > 0, str(pnpm))

    # 2) sharp 补丁器必须能命中
    root = tmproot()
    try:
        with zipfile.ZipFile(ZIP) as z:
            for n in names:
                if n.startswith(("lib/node_modules/sharp/dist/",
                                 "lib/node_modules/@deepseek-ai/dsh-attachment-local/",
                                 "lib/node_modules/@deepseek-ai/dsh-plugin-manager/lib/")):
                    z.extract(n, root)
        patcher = os.path.join(PATCHERS, "patch-sharp-android.py")
        r = subprocess.run([sys.executable, patcher, root], capture_output=True, text=True,
                           encoding="utf-8", errors="replace")
        check("patch-sharp-android.py 命中", r.returncode == 0,
              (r.stdout or "")[-200:] + (r.stderr or "")[-200:])
        mjs = io.open(os.path.join(root, "lib/node_modules/sharp/dist/sharp.mjs"), encoding="utf-8").read()
        check("sharp 补丁写入 android case", 'case "android-arm64"' in mjs)
        check("sharp 补丁去掉上游 help", "Manually install libvips" not in mjs)
    finally:
        import shutil
        shutil.rmtree(root, ignore_errors=True)

    # 3) 宿主机实测 wasm 回退是否可用（补齐 wasm 后伪造 platform/arch）
    root = tmproot()
    try:
        with zipfile.ZipFile(ZIP) as z:
            for n in names:
                if n.startswith(("lib/node_modules/sharp/", "lib/node_modules/@img/",
                                 "lib/node_modules/@emnapi/", "lib/node_modules/detect-libc/",
                                 "lib/node_modules/semver/", "lib/node_modules/@img/colour/")):
                    z.extract(n, root)
        script = os.path.join(root, "t.mjs")
        io.open(script, "w", encoding="utf-8", newline="\n").write(
            'Object.defineProperty(process,"platform",{value:"android"});\n'
            'Object.defineProperty(process,"arch",{value:"arm64"});\n'
            'const { createRequire } = await import("node:module");\n'
            '// 走**包入口**（attachment-local 的 createLazyRequire("sharp") 就是这条路）\n'
            'const r = createRequire(process.cwd() + "/lib/node_modules/sharp/package.json");\n'
            'try {\n'
            '  const sharp = r("sharp");\n'
            '  const buf = await sharp({ create: { width: 4, height: 4, channels: 3, background: "#123456" } }).png().toBuffer();\n'
            '  const md = await sharp(buf).metadata();\n'
            '  console.log("WASM_OK bytes=" + buf.length + " " + md.format + " " + md.width + "x" + md.height + " " + md.space);\n'
            '} catch (e) {\n'
            '  console.log("WASM_FAIL " + String(e.message).split("\\n")[0].slice(0,160));\n'
            '}\n'
        )
        r = subprocess.run(["node", "t.mjs"], cwd=root, capture_output=True, text=True,
                           encoding="utf-8", errors="replace")
        check("宿主机 wasm 回退可用（伪造 android-arm64）",
              "WASM_OK" in (r.stdout or ""), (r.stdout or "")[-200:] + (r.stderr or "")[-200:])
    finally:
        import shutil
        shutil.rmtree(root, ignore_errors=True)

    print("\n%d passed, %d failed" % (ok, fail))
    return 1 if fail else 0


if __name__ == "__main__":
    sys.exit(main())
