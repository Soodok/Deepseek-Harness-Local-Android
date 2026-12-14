#!/usr/bin/env python3
"""client-modules 启动队列「HTML did not preload」的诊断增强（单一真源）。

对应私人反馈库 80fd70d6a5c9：页面白屏时，用户能看到的唯一线索就是

    client-modules: HTML did not preload @deepseek-ai/dsh-client-modules/client.js

这句话只说明「启动队列里没有这个 id」，却把三种**完全不同**的成因混成一句：

  ① <script src> 标签根本没被渲染进 HTML —— 注入行丢了 / 模板没写进去；
  ② 标签在，但请求 404 或被 Service Worker 拦截 —— 响应没到，脚本没执行；
  ③ 请求成功、脚本执行报错 —— 队列里注册了，但 id 对不上或注册被吞。

三者的处置完全不同，而现场只剩这一行报错。反馈者建议：把 script 标签存在性
与 performance 资源条目状态一起拼进消息。

## 修法

把 bootInjections() 里那句 throw 换成「先取证、再抛错」：

  · script tags    —— 遍历 document.querySelectorAll('script[src]')，收集 src 里含
                     plugins 或 client.js 的标签（最多列 3 条）；一条都没有时写 none；
  · performance    —— performance.getEntriesByType('resource') 里 name 含 client.js 的
                     条目，附 responseStatus（没有则 unknown）与取整 duration；
  · service worker —— navigator.serviceWorker.controller 是否存在
                     （controlling / none / unsupported）。

## 为什么这段代码这么小心

那句 throw 位于 bootInjections() 的**模板字符串** `const queue = ...` 内部。
模板由引擎在 Node 侧求值后原样写进 HTML，所以：

  · 新增代码里**不得出现反引号** —— 会提前结束外层模板；
  · 除 throw 行上既有的模块 id 插值外，**不得新增模板插值序列** —— 外层模板会在
    构建期求值它，浏览器侧的变量名写进去就等于 ReferenceError；
  · 所有探针必须 try/catch —— 取证失败只能降级消息，不能改变「抛错」这一行为本身。

补丁是纯文本替换：不改控制流、不引依赖、不动模板边界。幂等：打过即跳过。
未知形态（锚点计数 != 1）显式失败（SystemExit），不静默跳过。

输入约定与其它 patch-*.py 一致：

  DSH_PATCH_TARGET=<runtime 根目录> python3 scripts/patch-client-modules-diagnostics.py
  python3 scripts/patch-client-modules-diagnostics.py --zip <runtime.zip> [--backup-dir <dir>]

已接线：scripts/collect-termux-runtime.sh 在 polyfill 与 no-store 之后调用本脚本
（失败语义为 WARN —— 诊断只是可观测性改进，打不上退化为原消息，不该让构建红）。
产物层还有一道 verify（scripts/build-runtime.sh 的 verify_zip）检查
`[diagnostics: script tags: ` 是否真的进了包，避免「接线被删了但构建仍全绿」。
"""
from __future__ import annotations

import os
import re
import shutil
import sys
import zipfile

# Windows/Git Bash 下裸 python 的 stdout 是 cp1252：中文提示会在 print 上抛
# UnicodeEncodeError，把「补丁其实已经写盘」伪装成失败（实测 exit 1 但 zip 已改好）。
# 与 scripts/patch-frontend-static-no-store.py 同一处置：先切 utf-8。
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

MARKER = "[dsh-android: client-modules-diagnostics]"

PKG_DIR = os.path.join("node_modules", "@deepseek-ai", "dsh-client-modules")
MEMBER = "lib/index.js"

# 上游原文（务必与真实产物逐字一致：两个 arm64 运行时 zip 里该行只有一个）。
ANCHOR = (
    '    if(registration===undefined)throw new Error('
    '"client-modules: HTML did not preload ${CLIENT_MODULES_ID}/client.js")'
)

# 补丁体：整段替换那句 throw。全部用 var + 普通字符串拼接（ES5 级），
# 以便在较老的 Android WebView 里也能解析。
REPLACEMENT = "\n".join([
    "    if(registration===undefined){",
    "      /* " + MARKER + " 白屏时唯一线索就是这句 throw：",
    "         它只说明「队列里没有这个 id」，区分不了三种成因 ——",
    "         ① <script src> 根本没进 HTML；② 标签在但 404 / 被 Service Worker 拦截；",
    "         ③ 请求成功但脚本执行报错。下面把三样现场证据拼进消息，取证失败只降级。",
    "         硬约束：本段在外层模板字符串内 —— 不得出现反引号，也不得新增模板插值序列。 */",
    '      var diagProbe=function(run,label){try{return run()}catch(error){try{return label+"probe-failed("+String(error&&error.message?error.message:error)+")"}catch(inner){return label+"probe-failed"}}}',
    '      var diagClip=function(value){var text=String(value);if(text.length<=160)return text;return text.slice(0,157)+"..."}',
    '      var diagJoin=function(items){if(items.length===0)return "none";var out="";for(var n=0;n<items.length;n++){out+=(n===0?"":" | ")+items[n]}return out}',
    '      var diagScriptTags=diagProbe(function(){',
    '        var nodes=document.querySelectorAll("script[src]")',
    '        var srcs=[]',
    '        for(var n=0;n<nodes.length;n++){',
    '          var src=nodes[n].getAttribute("src")',
    '          if(typeof src!=="string")continue',
    '          if(src.indexOf("client.js")===-1&&src.indexOf("plugins")===-1)continue',
    '          if(srcs.length<3)srcs.push(diagClip(src))',
    '        }',
    '        return diagJoin(srcs)',
    '      },"script-tags ")',
    '      var diagPerformance=diagProbe(function(){',
    '        var entries=performance.getEntriesByType("resource")',
    '        var rows=[]',
    '        for(var n=0;n<entries.length;n++){',
    '          var name=String(entries[n].name||"")',
    '          if(name.indexOf("client.js")===-1)continue',
    '          var status=entries[n].responseStatus',
    '          var duration=Math.round(entries[n].duration||0)',
    '          if(rows.length<3)rows.push(diagClip(name)+" [responseStatus: "+(status===undefined||status===null?"unknown":String(status))+", duration: "+String(duration)+"ms]")',
    '        }',
    '        return diagJoin(rows)',
    '      },"performance ")',
    '      var diagServiceWorker=diagProbe(function(){',
    '        if(typeof navigator==="undefined"||navigator===null)return "unsupported"',
    '        if(!navigator.serviceWorker)return "unsupported"',
    '        return navigator.serviceWorker.controller?"controlling":"none"',
    '      },"service-worker ")',
    '      throw new Error("client-modules: HTML did not preload ${CLIENT_MODULES_ID}/client.js"'
    '+" [diagnostics: script tags: "+diagScriptTags+"; performance: "+diagPerformance'
    '+"; service worker: "+diagServiceWorker+"]")',
    "    }",
])

# 允许的模板插值：仅「模块 id」既有的两种写法（外层模板求值它是安全的）。
ALLOWED_INTERPOLATIONS = (
    "${CLIENT_MODULES_ID}",
    "${JSON.stringify(CLIENT_MODULES_ID)}",
)


def template_hazards(block: str) -> list[str]:
    """检查一段将嵌进外层模板的代码有没有「模板里嵌模板」风险。

    返回问题清单：空 = 安全。反引号或非白名单插值都会提前结束/污染外层模板。
    """
    problems = []
    if chr(96) in block:
        problems.append("反引号")
    for match in re.finditer(r"\${", block):
        start = match.start()
        if any(block.startswith(allowed, start) for allowed in ALLOWED_INTERPOLATIONS):
            continue
        snippet = block[start:start + 24].splitlines()[0]
        problems.append("非法模板插值 " + snippet)
    return problems


def patch_text(text: str) -> tuple[str, list[str]]:
    """对索引文件全文打补丁。返回 (新文本, 应用记录)。未知形态直接 SystemExit。"""
    hazards = template_hazards(REPLACEMENT)
    if hazards:
        raise SystemExit(
            "错误：补丁体本身含模板嵌入风险（%s）—— REPLACEMENT 必须保持纯字符串拼接"
            % "；".join(hazards)
        )
    if MARKER in text:
        if "var diagScriptTags=" not in text or " [diagnostics: script tags: " not in text:
            raise SystemExit(
                "错误：文件里已有补丁标记，但诊断代码不完整（只打了一半？）—— 请人工核对"
            )
        return text, ["already-patched"]
    count = text.count(ANCHOR)
    if count != 1:
        raise SystemExit(
            "错误：诊断锚点在 %d 处命中（期望恰好 1 处）—— 上游形态变了？" % count
        )
    updated = text.replace(ANCHOR, REPLACEMENT, 1)
    if updated.count(chr(96)) != text.count(chr(96)):
        raise SystemExit("错误：打补丁后反引号数量变了 —— 模板边界被破坏")
    return updated, ["throw-enriched"]

def patch_file(path: str) -> None:
    with open(path, "r", encoding="utf-8") as f:
        text = f.read()
    updated, applied = patch_text(text)
    if updated == text:
        print("  %s: 已是补丁形态（%s）" % (os.path.basename(path), ", ".join(applied)))
        return
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(updated)
    print("  %s: 已打补丁 -> %s" % (os.path.basename(path), ", ".join(applied)))


def patch_dir(root: str) -> None:
    path = os.path.join(root, "lib", PKG_DIR, MEMBER)
    if not os.path.isfile(path):
        raise SystemExit("错误：找不到 %s" % path)
    patch_file(path)


ZIP_MEMBER = "lib/" + PKG_DIR.replace(os.sep, "/") + "/" + MEMBER


def patch_zip(zip_path: str, backup_dir: str | None) -> None:
    with zipfile.ZipFile(zip_path, "r") as z:
        try:
            raw = z.read(ZIP_MEMBER)
        except KeyError:
            raise SystemExit("错误：zip 内无 %s" % ZIP_MEMBER)
        text = raw.decode("utf-8")
        updated, applied = patch_text(text)
        if updated == text:
            print("  %s: 已是补丁形态（%s）" % (os.path.basename(zip_path), ", ".join(applied)))
            return
        if backup_dir:
            os.makedirs(backup_dir, exist_ok=True)
            shutil.copy2(zip_path, os.path.join(backup_dir, os.path.basename(zip_path)))
            print("  备份 -> %s" % backup_dir)
        tmp = zip_path + ".tmp"
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as out:
            for info in z.infolist():
                if info.filename == ZIP_MEMBER:
                    out.writestr(info, updated.encode("utf-8"))
                else:
                    out.writestr(info, z.read(info.filename))
    os.replace(tmp, zip_path)
    print("  %s: 已打补丁 -> %s" % (os.path.basename(zip_path), ", ".join(applied)))


def main(argv: list[str]) -> int:
    args = argv[1:]
    backup_dir = None
    targets = []
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == "--backup-dir":
            i += 1
            if i >= len(args):
                raise SystemExit("错误：--backup-dir 缺少路径")
            backup_dir = args[i]
        else:
            targets.append(arg)
        i += 1

    zip_path = None
    rest = [t for t in targets]
    if "--zip" in rest:
        idx = rest.index("--zip")
        if idx + 1 >= len(rest):
            raise SystemExit("用法：patch-client-modules-diagnostics.py --zip <runtime.zip>")
        zip_path = rest[idx + 1]
        rest = rest[:idx] + rest[idx + 2:]

    if zip_path:
        if rest:
            raise SystemExit("错误：--zip 模式下不接受额外位置参数 -> %s" % ", ".join(rest))
        print("client-modules-diagnostics @ zip %s" % zip_path)
        patch_zip(zip_path, backup_dir)
        return 0

    env_target = os.environ.get("DSH_PATCH_TARGET", "")
    if rest and not env_target:
        raise SystemExit(
            "rejected: 目录模式只认 DSH_PATCH_TARGET（调用方 export），不接受命令行路径 -> %s"
            % ", ".join(rest)
        )
    if not env_target:
        raise SystemExit("rejected: DSH_PATCH_TARGET not set by caller")
    root = os.path.realpath(env_target)
    print("client-modules-diagnostics @ %s" % root)
    patch_dir(root)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
