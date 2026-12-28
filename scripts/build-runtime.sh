#!/usr/bin/env bash
# build-runtime.sh —— 运行时唯一流水线：收集 → 去重 → 校验 → BUILD.json。
#
# 用法:
#   scripts/build-runtime.sh --abi arm64-v8a --out dist/runtime-arm64-v8a.zip
#   scripts/build-runtime.sh --abi x86_64 --out dist/runtime-x86_64.zip
#   scripts/build-runtime.sh --check dist/runtime-arm64-v8a.zip --abi arm64-v8a
#
# 说明:
#   · full APK、tag Release、云端运行时全部用这个脚本的产物，保证 sha 一致；
#   · Gradle 不再打补丁/去重，只校验 + 嵌入；
#   · 需要 Linux + apt/dpkg（GitHub ubuntu runner），本地 Windows 请用 WSL/CI。
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ABI=""
OUT=""
CHECK=""
# 0.3.0-rc.1 起 engines 要求 node ^24.22.3 || >=26.13.1（0.2.x 只要 >=24.9.0）。
# Termux 现役 nodejs-lts 24.23.0 满足；换更旧的 Termux 镜像前先核这一条，
# 否则 npm install 会在 engines 处报错、或运行时行为不一致。
DSH_VERSION="${DSH_VERSION:-0.3.0-rc.4}"

usage() {
  echo "usage: $0 --abi arm64-v8a|x86_64 --out <zip> | --check <zip> --abi ..." >&2
  exit 2
}
while [ $# -gt 0 ]; do
  case "$1" in
    --abi) ABI="${2:?}"; shift 2 ;;
    --out) OUT="${2:?}"; shift 2 ;;
    --check) CHECK="${2:?}"; shift 2 ;;
    --dsh-version) DSH_VERSION="${2:?}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown arg: $1" >&2; usage ;;
  esac
done

case "$ABI" in
  arm64-v8a) TERMUX_ARCH=aarch64 ;;
  x86_64) TERMUX_ARCH=x86_64 ;;
  *) echo "unsupported abi: $ABI (arm64-v8a|x86_64)" >&2; exit 2 ;;
esac

FIND=/usr/bin/find
[ -x "$FIND" ] || FIND=find

verify_zip() {
  local zip="$1"
  [ -f "$zip" ] || { echo "错误：找不到 $zip" >&2; return 1; }
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  # 必须用 unzip（Info-ZIP）恢复 zip 里的 Unix 权限位；Python extractall 会丢可执行位。
  unzip -q "$zip" -d "$tmp"

  test -x "$tmp/bin/bash" || { echo "错误：缺少 bin/bash" >&2; return 1; }
  test -x "$tmp/bin/rg" || { echo "错误：缺少 bin/rg" >&2; return 1; }
  for so in libreadline.so.8 libhistory.so.8 libncursesw.so.6 libncurses.so.6 \
            libiconv.so libpcre2-8.so; do
    test -e "$tmp/lib/$so" || { echo "错误：SONAME 库 lib/$so 缺失" >&2; return 1; }
  done
  test -x "$tmp/bin/pnpm" || { echo "错误：缺少 bin/pnpm" >&2; return 1; }
  test -x "$tmp/bin/curl" || { echo "错误：缺少 bin/curl" >&2; return 1; }
  # 垫片必须与唯一真源逐字节一致（2026-11-28 用户反馈 657df09de6bf：
  # 内联副本漂移导致修好的 curl 一版都没发出去。只查存在性/关键字挡不住它）。
  cmp -s "$tmp/bin/curl" "$SCRIPT_DIR/shims/curl" \
    || { echo "错误：bin/curl 与 scripts/shims/curl 不一致" >&2; return 1; }
  test -e "$tmp/usr/bin/.keep" || { echo "错误：usr/bin 丢失" >&2; return 1; }

  local na
  case "$ABI" in
    arm64-v8a) na=arm64 ;;
    x86_64) na=x64 ;;
  esac
  test -x "$tmp/lib/node_modules/@vscode/ripgrep-android-$na/bin/rg" \
    || { echo "错误：ripgrep 平台包缺失（$na）" >&2; return 1; }
  if "$FIND" "$tmp" -type f -path '*@vscode/ripgrep-linux-*/*/rg' -print -quit | grep -q .; then
    echo "错误：runtime 混入宿主 Linux ripgrep" >&2; return 1
  fi
  if [ -e "$tmp/lib/node_modules/@xiaopb/dsh-hardssh" ]; then
    echo "错误：runtime.zip 不应包含 hardssh（已解耦）" >&2; return 1
  fi

  python3 - "$tmp/bin/node" "$ABI" <<'PY'
import sys
path, abi = sys.argv[1], sys.argv[2]
want = {"arm64-v8a": 183, "x86_64": 62}[abi]
head = open(path, "rb").read(20)
if head[:4] != b"\x7fELF":
    raise SystemExit(f"not ELF: {path}")
got = int.from_bytes(head[18:20], "little")
if got != want:
    raise SystemExit(f"node architecture mismatch: e_machine={got}, expected {want}")
PY

  # 仅在显式构建 0.4 时执行包内的 Android 行为测试。
  # --check 可接收外部 ZIP，保持静态校验，不在宿主机执行包内代码。
  if [[ -z "$CHECK" && "$DSH_VERSION" == 0.4.* ]]; then
    node --no-global-search-paths "$SCRIPT_DIR/verify-engine-android.mjs" "$tmp" "$DSH_VERSION"
  fi

  # 补丁标记（Gradle 只校验，不现场打）
  python3 - "$zip" <<'PY'
import re, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
def text(name):
    return z.read(name).decode("utf-8", "replace") if name in z.namelist() else ""
ptc = text("lib/node_modules/@deepseek-ai/dsh-ptc-runtime-node/lib/index.js")
need = ['"LD_LIBRARY_PATH"', "Inject the runtime library path unconditionally",
        "OPENSSL_CONF", "SSL_CERT_FILE", '"MAGICK_CONFIGURE_PATH"',
        # v1.4.33（issue #65）：bootstrap 路径映射兜底，缺它 run_code 必报
        # "PTC runtime bootstrap is unavailable" 而文件其实存在。
        "[dsh-android] bootstrap path fallback"]
if any(n not in ptc for n in need):
    raise SystemExit("runtime lacks PTC patch; run collect/build-runtime again")
poly = text("lib/node_modules/@deepseek-ai/dsh-web-frontend/dist/index.html")
# ⚠️ 不要在这里写死 polyfill 的版本号（v1.6.3 教训）：patch-webview-polyfill.py
# 升到 v5 后这里仍断言 "…polyfill v4"，于是**任何人推 runtime-build 都必红**
# （报 "runtime lacks WebView polyfill v4"，看着像补丁丢了，其实是版本字面量在
# 两个文件里各写了一份、升级时只改了一处）。
# 现在只认稳定前缀 + 与版本无关的能力标记，并接受任意 vN。
import re as _re
m = _re.search(r"legacy-webview polyfill v(\d+)", poly)
# 断言**定义动作**而不是名字：polyfill 顶部的版本注释里也写着这些 API 名
# （"v5: + URL.canParse …"），只判 in poly 会把「定义被删掉、注释还在」判成绿
# —— 2026-12-07 的负向对照就是这么假绿过一次。
core = [
    "def(AbortSignal.prototype, 'throwIfAborted'",
    "def(AbortSignal, 'any'",
    "def(Promise, 'withResolvers'",
]
if m is None or any(n not in poly for n in core):
    raise SystemExit(
        "runtime lacks WebView polyfill"
        + (f" (found {m.group(0)!r} but missing capability markers)" if m else " (no polyfill marker at all)")
    )

# [capability-coverage] 能力需求跟着**前端真实用到的 API** 走，而不是写死一份清单。
#
# 为什么：issue #129 的现场是「polyfill 补过 URL.canParse，但三个校验点只认
# throwIfAborted / AbortSignal.any / Promise.withResolvers」——于是 polyfill
# 退回到不含 canParse 的旧版时，构建**全绿**，产出的包在 WebView 114 上必崩。
# 反过来把 canParse 无条件写进清单同样有害：x86_64 的滚动运行时前端从没用过
# canParse（实测 0 处），v4 补丁配它是**正确产物**，无条件要求会把它判红。
#
# 所以判据是条件式：前端 dist/assets 里出现某个 API → 才要求 polyfill 覆盖它。
_FE = "lib/node_modules/@deepseek-ai/dsh-web-frontend/dist/assets/"
try:
    _frontend_assets = [n for n in z.namelist() if n.startswith(_FE) and n.endswith(".js")]
except Exception:
    _frontend_assets = []
frontendText = "".join(text(n) for n in _frontend_assets)

# 只列「polyfill 真会按名字定义」的 API：左边是前端源码里的用法，右边是
# polyfill 文本里必须出现的定义痕迹（def(...) / globalThis.X = ...）。
# 每条都断言**定义动作**（def(...) / globalThis.X = ...），不是「名字出现过」：
# polyfill 顶部的版本注释里也写着 URL.canParse，只判名字会把「定义被删、注释还在」判绿。
CASES = [
    ("URL.canParse", "def(URL, 'canParse'"),
    ("URL.parse", "def(URL, 'parse'"),
    ("Promise.withResolvers", "def(Promise, 'withResolvers'"),
    ("AbortSignal.any", "def(AbortSignal, 'any'"),
    ("AbortSignal.prototype.throwIfAborted", "def(AbortSignal.prototype, 'throwIfAborted'"),
    ("structuredClone", "globalThis.structuredClone ="),
    ("Object.hasOwn", "def(Object, 'hasOwn'"),
    ("Object.groupBy", "def(Object, 'groupBy'"),
    ("Array.fromAsync", "def(Array, 'fromAsync'"),
    ("String.prototype.replaceAll", "def(String.prototype, 'replaceAll'"),
    ("Array.prototype.at", "def(Array.prototype, 'at'"),
    ("Array.prototype.findLast", "def(Array.prototype, 'findLast'"),
]
required = [api for api, _ in CASES if api in frontendText]
missing = [api for api, mark in CASES if api in frontendText and mark not in poly]
if missing:
    raise SystemExit(
        "runtime polyfill misses API(s) the frontend actually uses: "
        + ", ".join(missing)
        + f" ({m.group(0)}) - bump scripts/patch-webview-polyfill.py"
    )
print(f"verify: webview polyfill v{m.group(1)}")
print("verify: [capability-coverage] frontend assets=%d, required APIs=%d, all covered"
      % (len(_frontend_assets), len(required)))

# 2026-12-07（反馈 80fd70d6a5c9 冷启白屏）两条补丁的产物断言。
#
# 为什么断言放在 verify 而不是只靠 collect 里那两行：collect 的补丁调用是
# "跑一次脚本"，删掉那两行、或把它们挪出 python3 分支，构建仍会全绿，
# 而静默退化的代价是「白屏没修」直接发出去。这里在**最终产物**里查标记，
# 属于「补丁真的进了包」这一层。
#
# 只认稳定标记，不认具体写法：两个补丁的替换文本以后可能变，但标记是契约。
fs = text("lib/node_modules/@deepseek-ai/dsh-host-frontend-static/lib/index.js")
if "no-store" not in fs:
    raise SystemExit(
        "runtime lacks frontend-static no-store patch (冷启首屏白屏未修): "
        "run scripts/patch-frontend-static-no-store.py against the runtime",
    )
cm = text("lib/node_modules/@deepseek-ai/dsh-client-modules/lib/index.js")
if "[diagnostics: script tags: " not in cm:
    raise SystemExit(
        "runtime lacks client-modules diagnostics patch: "
        "run scripts/patch-client-modules-diagnostics.py against the runtime",
    )
# 2026-12-14（issue #108 第二项）：上下文超限时的可操作提示。
ui = text("lib/node_modules/@deepseek-ai/dsh-client-ui-chat/lib/client.js")
if "message.failure.contextWindowExceeded" not in ui:
    raise SystemExit(
        "runtime lacks ui-chat context-window copy patch (issue #108 第二项未修): "
        "run scripts/patch-ui-chat-context-window-copy.py against the runtime",
    )
if "CONTEXT_WINDOW_EXCEEDED" not in ui:
    raise SystemExit(
        "runtime lacks the CONTEXT_WINDOW_EXCEEDED branch in failureMessage: "
        "run scripts/patch-ui-chat-context-window-copy.py against the runtime",
    )
# issue #142：WebView 误报 offline 后必须能自愈（pageshow/visibilitychange 对账 + park 超时）。
cb = text("lib/node_modules/@deepseek-ai/dsh-client-connection/lib/client.browser.js")
if "pageshow" not in cb or "netReconcile" not in cb:
    raise SystemExit(
        "runtime lacks client-connection network recover patch (issue #142): "
        "run scripts/patch-client-connection-network-recover.py against the runtime",
    )
if "waitForAbort(retryDelay.signal)" in cb and "Promise.race" not in cb:
    raise SystemExit(
        "runtime lacks the park timeout (issue #142): "
        "run scripts/patch-client-connection-network-recover.py against the runtime",
    )
print("verify: frontend-static no-store + client-modules diagnostics + ui-chat context copy + connection network recover")
PY

  # [sharp] android-* 分支 break 之后走的是 require("@img/sharp-wasm32/sharp.node")。
  # 这个包**不是** sharp 的 optionalDependency（它是 webcontainers/freebsd 两个
  # 壳包的普通依赖），所以能不能进包取决于 runner 的 os/cpu 判定 ——
  # 2026-11-30 的滚动运行时就是这样：runner 上有 linux-x64（随后被裁掉），
  # 真机上既无 native 也无 wasm，用户第 6~7 次看到
  # "Could not load the sharp module using the android-arm64 runtime"。
  # 断言放在这里（而不是只放 collect）：无论运行时从哪儿来，这一票必须过。
  python3 - "$zip" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = z.namelist()
wasm = [n for n in names if n.startswith("lib/node_modules/@img/sharp-wasm32/lib/")
        and n.endswith(".node.wasm")]
if not wasm:
    raise SystemExit(
        "runtime lacks sharp wasm fallback (@img/sharp-wasm32/lib/*.node.wasm). "
        "On Android it is the ONLY loadable sharp variant; without it every message "
        "carrying an image fails the whole turn as TRANSPORT."
    )
for rel in ("lib/node_modules/@img/sharp-wasm32/index.cjs",
            "lib/node_modules/@img/sharp-wasm32/versions.json",
            "lib/node_modules/@emnapi/runtime/package.json"):
    if rel not in names:
        raise SystemExit("runtime sharp wasm fallback incomplete: missing " + rel)
marker = z.read("lib/node_modules/sharp/dist/sharp.mjs").decode("utf-8", "replace")
if 'case "android-arm64"' not in marker:
    raise SystemExit("runtime sharp patch missing: no android-arm64 case (collect 没打补丁？)")
print("verify: sharp wasm fallback " + wasm[0].rsplit("/", 1)[-1])
PY

  # 对最终解包目录检查两种 Linux 容器的原生图片依赖，不在构建机加载目标架构的库。
  node --no-global-search-paths "$SCRIPT_DIR/test-linux-sharp.cjs" "$tmp" "$ABI"
  echo "verify OK: $zip ($ABI)"
}

if [ -n "$CHECK" ]; then
  verify_zip "$CHECK"
  exit 0
fi

[ -n "$OUT" ] || usage
OUT="$(realpath -m "$OUT")"
mkdir -p "$(dirname "$OUT")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

RAW="$WORK/runtime-raw.zip"
DEDUPED="$WORK/runtime-zodded.zip"

echo "== build-runtime =="
echo "abi:          $ABI ($TERMUX_ARCH)"
echo "dsh version:  $DSH_VERSION"
echo "output:       $OUT"

# 1) 收集 Termux Node 闭包 + dsh 引擎（collect 内部已打全部 Android 补丁）
chmod +x "$SCRIPT_DIR/collect-termux-runtime.sh"
DSH_VERSION="$DSH_VERSION" "$SCRIPT_DIR/collect-termux-runtime.sh" "$RAW" "$TERMUX_ARCH"

# 2) 嵌套 zod 去重（已去重则跳过）
NESTED="$(python3 - "$RAW" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
n = 0
for name in z.namelist():
    if name.startswith("lib/node_modules/zod/"):
        continue
    parts = name[len("lib/node_modules/"):].split("/") if name.startswith("lib/node_modules/") else []
    for i, p in enumerate(parts):
        if p == "node_modules" and i + 1 < len(parts) and parts[i + 1] == "zod":
            n += 1
            break
print(n)
PY
)"
if [ "$NESTED" -gt 0 ]; then
  echo "zod:          $NESTED nested entries -> dedupe"
  python3 "$SCRIPT_DIR/dedupe-zod.py" "$RAW" "$DEDUPED" >/dev/null
else
  echo "zod:          no nested duplicates, skip"
  cp "$RAW" "$DEDUPED"
fi

# 3) SONAME 别名去重（就地）
python3 "$SCRIPT_DIR/dedupe-runtime.py" "$DEDUPED"

# 4) 写入 BUILD.json + 计算版本（内容 sha 前 8 位）
python3 - "$DEDUPED" "$ABI" "$DSH_VERSION" <<'PY'
import hashlib, json, os, sys, time, zipfile
path, abi, dsh = sys.argv[1], sys.argv[2], sys.argv[3]
h = hashlib.sha256()
with open(path, "rb") as f:
    for b in iter(lambda: f.read(1 << 20), b""):
        h.update(b)
sha = h.hexdigest()
version = time.strftime("%Y.%m.%d", time.gmtime()) + "-" + sha[:8]
meta = {
    "version": version,
    "abi": abi,
    "engineVersion": dsh,
    "builtAt": int(time.time()),
    "contentSha256": sha,
}
with zipfile.ZipFile(path, "a", zipfile.ZIP_DEFLATED) as z:
    z.writestr("BUILD.json", json.dumps(meta, indent=2, ensure_ascii=False) + "\n")
print(version)
PY

# 5) 校验 + 落地
verify_zip "$DEDUPED"
cp "$DEDUPED" "$OUT"
META="${OUT%.zip}.json"
python3 - "$OUT" "$META" <<'PY'
import hashlib, json, os, sys, zipfile
path, meta_path = sys.argv[1], sys.argv[2]
h = hashlib.sha256()
with open(path, "rb") as f:
    for b in iter(lambda: f.read(1 << 20), b""):
        h.update(b)
with zipfile.ZipFile(path) as z:
    build = json.loads(z.read("BUILD.json").decode("utf-8"))
    unpacked = sum(i.file_size for i in z.infolist())
meta = {
    "version": build["version"],
    "abi": build["abi"],
    "engineVersion": build["engineVersion"],
    "builtAt": build["builtAt"],
    "sha256": h.hexdigest(),
    "size": os.path.getsize(path),
    "unpackedBytes": unpacked,
}
open(meta_path, "w").write(json.dumps(meta, indent=2) + "\n")
print(f"runtime: {meta['version']} {meta['sha256'][:12]}… {meta['size']/1048576:.1f} MB (zip)")
PY

echo "done:         $OUT"
echo "meta:         $META"
