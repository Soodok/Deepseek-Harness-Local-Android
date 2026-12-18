#!/usr/bin/env python3
"""首页（按请求实时渲染的 index.html）加 cache-control: no-store（单一真源）。

## 为什么

对应私人反馈库 reports.db 的 80fd70d6a5c9（冷启首屏白屏）。引擎
`@deepseek-ai/dsh-host-frontend-static` 的首页是**每次请求现场渲染**的：
`renderIndex(await readFile(distIndex, "utf8"))` 把 dist/index.html 读进来、
按结构化注入行改写后返回。dist/index.html 里的 bundle URL 带 rev（由文件元信息
哈希得出），这份 shell 的内容天然随构建而变。但首页响应**没有任何缓存指令**
（新形态只给 `content-type`），于是任何中间层 / WebView 都可以把这份 shell
长期缓存住 —— 缓存住这份 shell 就等于缓存住一组即将失效的 URL：旧 shell 指向
新资源、或新 shell 指向旧资源，首屏脚本对不上，表现就是冷启白屏。

静态资源相反：它们本身带 rev 文件名，内容不可变，原本就有 `no-cache` + 弱
ETag（可走 304 复用）。所以**只给首页加 no-store，静态资源分支一字不动**。
一刀切给所有响应都加 no-store 会顺手砍掉静态资源的缓存能力（多设备首屏反而
更慢），因此不能用「MIME 是不是 HTML」来判首页。

## 两种现存形态（都在真实产物里核过，各恰好命中 1 处）

1）beta.36 runtime（Response 形态，.scratch/dl/runtime-v1.6.0-beta.36-arm64.zip）
   index 分支：
   ```js
   body = renderIndex(await readFile(distIndex, "utf8"));
   headers = { "content-type": HTML_MIME };
   ```
   → 把 headers 对象带上 `"cache-control": "no-store"`。静态分支的
   `cache`（no-cache + etag）完全不动。

2）旧 runtime（res.writeHead 形态，_runtime_bak/rt-x86_64-current.zip）
   ```js
   let body;
   let type;
   try {
     if (target === distRoot || target === distIndex) {
       if (!authorizeIndex()) return;
       body = await renderIndex();
       type = HTML_MIME;
     } else { ... }
   ...
   res.writeHead(200, { "content-type": type });
   ```
   → 加一个**显式标记** `indexResponse`，只在 index 分支置 true，最终
   writeHead 只对 index 响应附带 no-store。
   为什么不用 `type === HTML_MIME`：MIME 表里 `".html": HTML_MIME`，
   静态的其它 .html 文件会被顺带打上 no-store —— 那就破坏了静态资源契约。

## 输入

与其它 patch-*.py 一致：
  · 目录形态（已解压 runtime 根）从环境变量 DSH_PATCH_TARGET 读，**不接受 argv 路径**；
  · zip 形态用 `--zip <path>`，全量重写成临时文件再 os.replace（原件可回退）。

幂等：打过就跳过（叶标记 MARKER）。必须**恰好命中一处**：命中 0 或 >1 都
raise SystemExit 并打印每个锚点的计数与近邻线索 —— 这条补丁漏打等于白屏没修，
不允许静默 WARN 跳过。
"""
from __future__ import annotations

import os
import shutil
import sys
import zipfile

MARKER = "[dsh-android: frontend-static no-store]"

PKG_REL = "lib/node_modules/@deepseek-ai/dsh-host-frontend-static/lib/index.js"

# ── 形态 1：beta.36 runtime（Response + headers 对象）──────────────────────
# 锚点整行替换；只动 index 分支，静态分支的 cache={no-cache,etag} 不碰。
NEW_EDITS = [
    (
        "index-headers-no-store",
        '\t\t\theaders = { "content-type": HTML_MIME };',
        "\t\t\t/* " + MARKER + " 首页按请求实时渲染且引用带 rev 的 bundle，\n"
        "\t\t\t   缓存住这份 shell 就等于缓存住一组会失效的 URL。\n"
        "\t\t\t   静态资源分支不动：那里有 no-cache + 弱 ETag，可 304 复用。 */\n"
        '\t\t\theaders = {\n'
        '\t\t\t\t"content-type": HTML_MIME,\n'
        '\t\t\t\t"cache-control": "no-store"\n'
        "\t\t\t};",
    ),
]

NEW_PATCHED_SIGS = (
    'headers = {\n\t\t\t\t"content-type": HTML_MIME,\n'
    '\t\t\t\t"cache-control": "no-store"',
)

# ── 形态 2：旧 runtime（body/type + 最终 res.writeHead）────────────────────
# 三处联动，但只是**一个语义位点**（index 响应标记）。每处都必须恰好命中 1 次。
OLD_EDITS = [
    (
        "declare-index-flag",
        "\tlet body;\n\tlet type;",
        "\tlet body;\n\tlet type;\n"
        "\t/* " + MARKER + " 只有 index 分支置 true；静态资源不进 no-store。 */\n"
        "\tlet indexResponse = false;",
    ),
    (
        "mark-index-branch",
        "\t\t\ttype = HTML_MIME;",
        "\t\t\ttype = HTML_MIME;\n\t\t\tindexResponse = true;",
    ),
    (
        "writehead-index-only",
        '\tres.writeHead(200, { "content-type": type });',
        '\tres.writeHead(200, indexResponse ? { "content-type": type, '
        '"cache-control": "no-store" } : { "content-type": type });',
    ),
]

OLD_PATCHED_SIGS = (
    "let indexResponse = false",
    "indexResponse = true;",
    'res.writeHead(200, indexResponse ?',
)


def _shape_table():
    """(形态名, 编辑列表, 补丁后签名)。读取模块全局 —— 便于探针在内存里改坏做负对照。"""
    return (
        ("beta.36", NEW_EDITS, NEW_PATCHED_SIGS),
        ("legacy", OLD_EDITS, OLD_PATCHED_SIGS),
    )


def _nearby(text: str, limit: int = 8) -> str:
    """列出含 content-type / HTML_MIME / writeHead 的行，便于定位上游漂移。"""
    rows = []
    for no, line in enumerate(text.split("\n"), 1):
        if any(k in line for k in ("content-type", "HTML_MIME", "writeHead(200", "let type")):
            rows.append("%5d | %s" % (no, line.strip()))
            if len(rows) >= limit:
                break
    return "\n".join("    " + r for r in rows) if rows else "    (没有任何 content-type / HTML_MIME 行)"


def _diag(text: str, title: str) -> str:
    lines = ["错误：%s" % title, "  文件大小：%d 字节" % len(text), "  锚点计数："]
    for name, edits, _sigs in _shape_table():
        for label, anchor, _repl in edits:
            first = anchor.split("\n")[0].strip()
            lines.append("    [%-7s] %-24s %-52s -> %d"
                         % (name, label, first, text.count(anchor)))
    lines.append("  近邻线索：")
    lines.append(_nearby(text))
    return "\n".join(lines)


def patch_text(text: str):
    """对 index.js 文本打首页 no-store 补丁。返回 (新文本, 已做动作列表)。

    幂等：MARKER 在就跳过（但要校验补丁后签名，防止「半打状态」蒙混过关）。
    必须恰好命中一处：0 或 >1 都 SystemExit（带逐锚点计数）。
    """
    # 1) 已打过：先确认补丁后签名真的在，避免「标记在、代码没改」的半打状态。
    if MARKER in text:
        for name, _edits, sigs in _shape_table():
            if all(s in text for s in sigs):
                return text, ["already-patched(%s)" % name]
        raise SystemExit(_diag(
            text,
            "文件里已有补丁标记 " + MARKER + "，但找不到任何形态的补丁后签名 —— "
            "文件处于半打状态（或补丁版本不一致），需人工确认",
        ))

    # 2) 逐形态数锚点：全部恰好 1 次才算命中。
    #    先收集「全部命中」的形态，再看有没有「部分命中」—— 顺序无关紧要但必须先
    #    定案全命中：部分命中只是证据不足，不该抢在确定的形态前面报错。
    hits = []
    partial = []
    for name, edits, _sigs in _shape_table():
        counts = [text.count(anchor) for _label, anchor, _repl in edits]
        if all(c == 1 for c in counts):
            hits.append((name, edits))
        elif any(c > 0 for c in counts):
            partial.append((name, counts))
    if not hits and partial:
        raise SystemExit(_diag(
            text,
            "锚点只命中了一部分（%s）—— 上游形态变了？"
            % ", ".join("%s%s" % (n, c) for n, c in partial),
        ))
    if not hits:
        raise SystemExit(_diag(
            text,
            "两种形态的锚点都没有命中 —— 这个 index.js 不是已知的 "
            "dsh-host-frontend-static 形态，补丁拒绝空跑",
        ))
    if len(hits) > 1:
        raise SystemExit(_diag(
            text,
            "两种形态的锚点同时全部命中（%s）—— 上游把两种形态合并了？"
            % ", ".join(h[0] for h in hits),
        ))

    # 3) 应用：同一形态内逐条替换（已校验每条恰好 1 次，故不会误伤别处）。
    name, edits = hits[0]
    out = text
    applied = []
    for label, anchor, repl in edits:
        out = out.replace(anchor, repl, 1)
        applied.append(label)
    applied.append("shape=%s" % name)
    return out, applied


def _patch_one(path: str):
    with open(path, "r", encoding="utf-8") as fh:
        text = fh.read()
    updated, applied = patch_text(text)
    if updated == text:
        print("  %s: 已是补丁形态（%s）" % (os.path.basename(path), ", ".join(applied)))
        return False
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(updated)
    print("  %s: 已打补丁 -> %s" % (os.path.basename(path), ", ".join(applied)))
    return True


def patch_dir(root: str) -> None:
    path = os.path.join(root, *PKG_REL.split("/"))
    if not os.path.isfile(path):
        # 分级：**包本身不在**与**包在但锚点漂移**不是一回事。
        #
        # 历史上 dsh-apiproxy 整包消失过（见 collect-termux-runtime.sh 的注释），
        # 那种情况下这条补丁本来就无事可做；此时 fail-fast 会让构建永远红、
        # 而且重跑也救不回来，反而掩盖真正的失败原因。
        # 包在而锚点对不上才是「上游形态变了」，那必须红。
        print("WARN: 找不到 %s（该 runtime 没有这个引擎包，跳过本条补丁）" % path)
        return
    _patch_one(path)


def patch_zip(zip_path: str, backup_dir: str | None = None) -> None:
    if not os.path.isfile(zip_path):
        raise SystemExit("错误：zip 不存在 -> %s" % zip_path)
    with zipfile.ZipFile(zip_path, "r") as z:
        try:
            raw = z.read(PKG_REL)
        except KeyError:
            # 与 patch_dir 同一策略：包不在 = 这条补丁无事可做（WARN）；
            # 包在而锚点对不上 = 上游形态变了（由 patch_text 内部 SystemExit）。
            print("WARN: zip 内没有 %s（该 runtime 没有这个引擎包，跳过本条补丁）" % PKG_REL)
            return
        text = raw.decode("utf-8")
        updated, applied = patch_text(text)
        if updated == text:
            print("  %s: 已是补丁形态（%s）" % (zip_path, ", ".join(applied)))
            return
        if backup_dir:
            os.makedirs(backup_dir, exist_ok=True)
            shutil.copy2(zip_path, os.path.join(backup_dir, os.path.basename(zip_path)))
            print("  备份 -> %s" % backup_dir)
        tmp = zip_path + ".tmp"
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as out:
            for info in z.infolist():
                data = z.read(info.filename)
                if info.filename == PKG_REL:
                    data = updated.encode("utf-8")
                out.writestr(info, data)
    os.replace(tmp, zip_path)
    print("  %s: 已打补丁 -> %s" % (zip_path, ", ".join(applied)))


def main(argv: list[str]) -> int:
    # Windows 控制台默认 cp1252：下面这些中文诊断/成功行本身会抛
    # UnicodeEncodeError，把一个「补丁已经成功写盘」的流程伪装成失败
    # （实测在 Git Bash 下用裸 python 调用时 exit 1）。先切 utf-8。
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass
    backup_dir = None
    args = list(argv[1:])
    if args[:1] == ["--backup-dir"] and len(args) >= 2:
        backup_dir = args[1]
        args = args[2:]
    if args[:1] == ["--zip"]:
        if len(args) != 2:
            sys.exit("usage: patch-frontend-static-no-store.py --zip <runtime.zip>")
        print("frontend-static no-store @ %s" % args[1])
        patch_zip(args[1], backup_dir)
        return 0
    raw = os.environ.get("DSH_PATCH_TARGET", "")
    if not raw:
        sys.exit("rejected: DSH_PATCH_TARGET not set by caller")
    if args:
        sys.exit(
            "rejected: 目录形态不接受 argv 路径（用 DSH_PATCH_TARGET）；"
            "zip 形态请用 --zip <path>。收到：%r" % args
        )
    root = os.path.realpath(raw)
    print("frontend-static no-store @ %s" % root)
    patch_dir(root)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
