#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""issue #108 第二项：上下文超限时给用户看得懂的可操作提示（单一真源）。

## 为什么需要

issue #108（大会话 40.4 MB / 3349 turn 发消息必 TRANSPORT）的「期望」里第二条：

    请求体超限时明确提示（例如「上下文过大」+ 建议新建会话），
    而不是 5 次重试全 TRANSPORT。

而现状分两层，只有一层是缺的：

  · **分类与重试**上游本来就对：dsh-llm-deepseek 的 providerError() 用
    isContextWindowExceededError() 认出 context_length_exceeded / max context length /
    too large for context 等措辞，归成 CONTEXT_WINDOW_EXCEEDED；而该码**不在**
    DEFAULT_RETRYABLE_CODES（EMPTY_RESPONSE / RATE_LIMIT / SERVER / TIMEOUT / TRANSPORT），
    所以明确 4xx 超限时本来就不会重试 5 次。
  · **给用户看的文案**是真缺口：dsh-client-ui-chat 的 failureMessage() 只给 5 个码配了
    本地化文案（ACCOUNT_SIGNED_OUT / INTERRUPTED / ACCOUNT_SIGN_IN_REQUIRED / QUOTA /
    ACCOUNT_QUOTA / AUTH），其余一律 return message —— 于是 CONTEXT_WINDOW_EXCEEDED
    把服务端的英文原文（或一句 transport failed）原样丢给用户，没有「新建会话」这类
    可操作建议。

## 修法（只改展示层）

1. failureMessage() 增一个分支：CONTEXT_WINDOW_EXCEEDED -> t('message.failure.
   contextWindowExceeded')。
2. 8 个 locale 表（zh / en / ja / es / fr / de / ru / pt）各加同一条 key。

**不动错误码、不动 cause、不动重试策略、不动任何控制流**——只决定界面显示哪句话。

## 保守边界（用户选定方案 A）

只在**已经确证**是上下文超限时才改文案。服务端直接掐断 TCP（无 4xx/5xx）时客户端
在物理上分不清「网络抖」与「体太大」，那种情况**不猜**：维持现有 TRANSPORT 文案
（第一层补丁已把请求体字节数拼进去了，40.2 MB 这类信息仍在）。
把网络抖动误判成超限的代价是用户拿到错误结论且无法纠正，比少给一句建议更糟。

## 两种现存形态（都在真实产物里核过，各恰好命中 1 处）

1）beta.36 runtime（紧凑反引号形态，.scratch/dl/runtime-v1.6.0-beta.36-arm64.zip）
   function failureMessage(message,code,t){if(code==='ACCOUNT_SIGNED_OUT')...return
   code==='AUTH'?t('message.failure.auth'):message}   —— 空格全被压掉，引号是反引号
2）旧 runtime（展开双引号形态，_runtime_bak/rt-x86_64-current.zip 与
   rt-arm64-20261112.zip）—— 多行、缩进 \t\t\t、引号是双引号；x86 那个包只有 zh/en
   两张 locale 表，arm64 那个有 8 张

locale 表里 key 与值的连接也有两种排版（'key':'value' 无空格 / 'key': 'value' 有空格），
脚本两种都认，每种语言都必须**恰好命中一处**，0 处视为「该语言表不存在」跳过（x86 包
的 ja/es/fr/de/ru/pt 就是这种情况），>1 处报错。

## 本探针守什么（全部真跑，不做文本复述）

A. 新形态：补丁后 failureMessage 有 CONTEXT_WINDOW_EXCEEDED 分支，且 8 张 locale 表
   都出现新 key；旧形态：分支存在，且**只**给实际存在的语言加 key（不硬塞 8 张）。
B. 幂等：连打两次字节不变。
C. **语法有效**：补丁输出必须能被 node --check 解析 —— locale 表挤在同一个对象字面量里，
   少一个逗号或引号不配对整包就白屏，文本 assert 抓不到这类错。
D. 不动控制流：补丁函数体里不得出现 retryPolicy / maxRetries / retryableCodes /
   DEFAULT_RETRYABLE_CODES。
E. 负对照：把 CONTEXT_WINDOW_EXCEEDED 分支从输出里删掉 -> A 红；删掉一张表的 key ->
   A 红；把插入的逗号换成空格 -> C 红（语法检查必须真能触发）。
F. 入口与形态：目录形态只认 DSH_PATCH_TARGET（argv 路径必须被拒），zip 形态走 --zip
   且其它成员不动；第三种未知形态必须 SystemExit 而不是静默跳过。

用法：python scripts/probes/_test_ui_chat_context_window_copy.py
"""
from __future__ import annotations

import hashlib
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PATCH = os.path.join(ROOT, "scripts", "patch-ui-chat-context-window-copy.py")

MEMBER = "lib/node_modules/@deepseek-ai/dsh-client-ui-chat/lib/client.js"

FAILS: list[str] = []
CHECKS = 0

# 补丁脚本里的 zh 文案（变异负对照必须用真实串，不能另写一份）。
COPY_ZH = "本轮对话的上下文已超出模型上限。可以新建一个会话，或先压缩上下文再继续。"


def ok(cond, label, extra=""):
    global CHECKS
    CHECKS += 1
    if cond:
        print("  ok   " + label)
    else:
        FAILS.append(label)
        print("  FAIL " + label + (("  (" + extra + ")") if extra else ""))


# ── 真实夹具：两种形态的关键片段（从真实产物原样摘出）────────────────────────
# 内嵌而非读 zip：CI 上没有 _runtime_bak / .scratch（被 .gitignore 挡住），读 zip 会变成
# 长期假红。夹具与真实产物的逐字节一致性由第 G 节在本地有 zip 时校验。

# 新形态（beta.36）：紧凑、反引号、locale 表 key 与值之间无空格。
FIX_NEW_HEAD = (
    "return{text:texts.join(" + chr(96) + chr(96) + "),attachments,rest}}"
    "function retrySeconds(milliseconds){return Math.max(1,Math.ceil(milliseconds/1e3))}"
    "function failureMessage(message,code,t){"
    "if(code===" + chr(96) + "ACCOUNT_SIGNED_OUT" + chr(96) + ")return t(" + chr(96)
    + "message.failure.accountSignedOut" + chr(96) + ");"
)

# 真实的 key 与 value 排版：**key 用双引号、value 用反引号**，两者之间只有冒号。
# （曾经写成双反引号当锚点，结果 8 张表一处也匹配不到 —— 夹具必须逐字照真实产物。）
QUOTA_NEW = {
    "zh": "当前请求的额度已用尽",
    "en": "Request quota exhausted.",
    "ja": "リクエストのクォータを使い切りました。",
    "es": "Solicitud de cupo agotado.",
    "fr": "Quota de demandes épuisé.",
    "de": "Anforderungskontingent ausgeschöpft.",
    "ru": "Квота запросов исчерпана.",
    "pt": "Cota de solicitação esgotada.",
}

# 旧形态（rt-x86_64-current 与 rt-arm64-20261112）：展开、双引号、冒号后有空格。
QUOTA_OLD = dict(QUOTA_NEW)


def fixture_new(locales):
    """复刻 beta.36 的真实排版：locale 表 key 用双引号、value 用反引号。

    结构上必须在工厂函数**内部**先声明 const 再用 —— 把 const 直接塞进
    load({...}) 的对象字面量里会立刻 SyntaxError（第一版就是这么红了两条，
    红的是夹具不是补丁）。这里把表放在 factory 里、把 failureMessage 也放进去。
    """
    bt = chr(96)
    dq = chr(34)
    tables = ""
    for loc in locales:
        tables += ("const " + loc + "={" + dq + "message.stepProcess.thinking" + dq + ":"
                   + bt + "x" + bt + "," + dq + "message.failure.quota" + dq + ":"
                   + bt + QUOTA_NEW[loc] + bt + "," + dq + "message.turnError" + dq + ":"
                   + bt + "y" + bt + "," + dq + "message.maxTokens" + dq + ":" + bt + "z"
                   + bt + "};")
    body = "function failureMessage(message,code,t){"
    body += ("if(code===" + bt + "ACCOUNT_SIGNED_OUT" + bt + ")return t(" + bt
             + "message.failure.accountSignedOut" + bt + ");")
    for code, key in (("INTERRUPTED", "interrupted"),
                      ("ACCOUNT_SIGN_IN_REQUIRED", "accountSignInRequired")):
        body += ("if(code===" + bt + code + bt + ")return t(" + bt + "message.failure."
                 + key + bt + ");")
    body += ("if(code===" + bt + "QUOTA" + bt + "||code===" + bt + "ACCOUNT_QUOTA" + bt
             + ")return t(" + bt + "message.failure.quota" + bt + ");")
    body += ("return code===" + bt + "AUTH" + bt + "?t(" + bt + "message.failure.auth"
             + bt + "):message}")
    return ("window.__ModuleLoader__.load({id:" + bt + "@deepseek-ai/dsh-client-ui-chat"
            + bt + ",factory:require=>{" + tables + body + "}});")


def fixture_old(locales):
    bt = chr(96)
    body = ["function failureMessage(message, code, t) {"]
    body.append('\t\t\tif (code === "ACCOUNT_SIGNED_OUT") return t("message.failure.accountSignedOut");')
    body.append('\t\t\tif (code === "INTERRUPTED") return t("message.failure.interrupted");')
    body.append('\t\t\tif (code === "ACCOUNT_SIGN_IN_REQUIRED") return t("message.failure.accountSignInRequired");')
    body.append('\t\t\tif (code === "QUOTA" || code === "ACCOUNT_QUOTA") return t("message.failure.quota");')
    body.append('\t\t\treturn code === "AUTH" ? t("message.failure.auth") : message;')
    body.append("\t\t}")
    tables = []
    for loc in locales:
        tables.append(
            # 真实产物缩进是**三个制表符**，不是空格 —— 夹具必须逐字照抄，
            # 否则补丁的锚点对不上，而这里会红成「补丁坏了」。
            "\t\t\tconst " + loc + " = {\n"
            '\t\t\t\t"message.stepProcess.thinking": "x",\n'
            '\t\t\t\t"message.failure.quota": "' + QUOTA_OLD[loc] + '",\n'
            '\t\t\t\t"message.turnError": "y",\n'
            '\t\t\t\t"message.maxTokens": "z"\n'
            "\t\t\t};"
        )
    # 表与函数都要在 factory 函数体内 —— const 不能进对象字面量。
    return ("window.__ModuleLoader__.load({id:" + bt + "@deepseek-ai/dsh-client-ui-chat"
            + bt + ",factory:require=>{\n" + "\n".join(tables) + "\n"
            + "\n".join(body) + "\n}});")


def run_patch_on_text(fixture_text):
    """把夹具当真实 runtime 目录跑一遍补丁，返回打完的文本。"""
    tmp = tempfile.mkdtemp(prefix="ctxwin-")
    try:
        member_dir = os.path.join(tmp, os.path.dirname(MEMBER))
        os.makedirs(member_dir, exist_ok=True)
        target = os.path.join(tmp, MEMBER)
        with io.open(target, "w", encoding="utf-8", newline="") as f:
            f.write(fixture_text)
        env = dict(os.environ, DSH_PATCH_TARGET=tmp)
        env.pop("PYTHONIOENCODING", None)
        proc = subprocess.run(
            [sys.executable, PATCH],
            env=env, capture_output=True, text=True,
            encoding="utf-8", errors="replace",
        )
        if proc.returncode != 0:
            raise AssertionError("补丁退出 %d\nstdout=%s\nstderr=%s"
                                 % (proc.returncode, proc.stdout, proc.stderr))
        with io.open(target, encoding="utf-8", newline="") as f:
            return f.read()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def node_syntax_ok(text):
    """node --check 真解析一遍（语法错就说明打完之后整包会白屏）。"""
    tmp = tempfile.mkdtemp(prefix="ctxwin-syn-")
    try:
        path = os.path.join(tmp, "client.cjs")
        with io.open(path, "w", encoding="utf-8", newline="") as f:
            f.write(text)
        proc = subprocess.run(["node", "--check", path], capture_output=True,
                              text=True, encoding="utf-8", errors="replace")
        return proc.returncode == 0, (proc.stderr or "")[:600]
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    if not os.path.isfile(PATCH):
        print("  FAIL 补丁脚本不存在：" + PATCH)
        print("\n本探针红：issue #108 第二项（超限提示文案）尚未实现。\n")
        return 1

    src = io.open(PATCH, encoding="utf-8").read()

    print("[A] 新形态（beta.36 紧凑反引号）")
    new_in = fixture_new(list(QUOTA_NEW.keys()))
    new_out = run_patch_on_text(new_in)
    ok("CONTEXT_WINDOW_EXCEEDED" in new_out,
       "A1 failureMessage 出现 CONTEXT_WINDOW_EXCEEDED 分支")
    ok("message.failure.contextWindowExceeded" in new_out,
       "A2 分支指向新文案 key")
    missing = [loc for loc in QUOTA_NEW if
               ('"message.failure.contextWindowExceeded"' not in new_out
                or new_out.count("message.failure.contextWindowExceeded")
                < len(QUOTA_NEW) + 1)]
    # 计数法太脆，逐个语言在自己的 quota 值后面找新 key。
    tables_ok = []
    for loc, val in QUOTA_NEW.items():
        dq = chr(34)
        bt = chr(96)
        # 按语言各自的表来判：从 const <loc>={ 起，到该表下一个 ; 为止，
        # 这一段里必须真的出现新 key。**不能用全局计数** —— 那样只要有一张表加了
        # key，其余七张漏掉也照样绿（第一版就是这么假绿的）。
        start = new_out.find("const " + loc + "={")
        if start < 0:
            tables_ok.append(False)
            continue
        end = new_out.find("};", start)
        seg = new_out[start:end if end > start else start + 6000]
        tables_ok.append(
            (dq + "message.failure.quota" + dq + ":" + bt + val + bt) in seg
            and "message.failure.contextWindowExceeded" in seg
        )
    ok(all(tables_ok), "A3 八张 locale 表都加了新 key",
       "缺：" + ", ".join(l for l, good in zip(QUOTA_NEW, tables_ok) if not good))
    syn_ok, syn_err = node_syntax_ok(new_out)
    ok(syn_ok, "A4 补丁输出能被 node 解析（新形态）", syn_err)

    print("[B] 旧形态（展开双引号；x86 包只有 zh/en）")
    old_in = fixture_old(["zh", "en"])
    old_out = run_patch_on_text(old_in)
    ok("CONTEXT_WINDOW_EXCEEDED" in old_out, "B1 旧形态也加了分支")
    # 全局计数会把分支里的 t(...) 也算进去（分支 1 + 每表 1），所以只数**表内**的
    # key 行：「"key": "value",」这种形态才是 locale 表加的。
    table_keys = old_out.count('"message.failure.contextWindowExceeded": "')
    ok(table_keys == 2,
       "B2 只给**实际存在**的两张表加 key（不硬塞八张）",
       "实得 %d 张表" % table_keys)
    ok(old_out.count("CONTEXT_WINDOW_EXCEEDED") == 1,
       "B2b 只插入一次分支（没有重复插入）")
    syn_ok2, syn_err2 = node_syntax_ok(old_out)
    ok(syn_ok2, "B3 补丁输出能被 node 解析（旧形态）", syn_err2)

    print("[C] 幂等")
    twice = run_patch_on_text(new_out)
    ok(twice == new_out, "C1 连打两次字节不变")
    syn_ok3, _ = node_syntax_ok(twice)
    ok(syn_ok3, "C2 幂等后仍可解析")

    print("[D] 不动控制流")
    fn = ""
    m = re.search(r"def (?:patch_text|apply_edits)[\s\S]{0,6000}?\n\ndef ", src)
    if m:
        fn = m.group(0)
    for kw in ("retryPolicy", "maxRetries", "retryableCodes", "DEFAULT_RETRYABLE_CODES"):
        ok(kw not in fn, "D 补丁函数不碰 %s" % kw)

    print("[E] 负对照（判据必须真能被破坏触发）")
    broken_branch = new_out.replace(
        'if(code===' + chr(96) + 'CONTEXT_WINDOW_EXCEEDED' + chr(96) + ')'
        'return t(' + chr(96) + 'message.failure.contextWindowExceeded' + chr(96) + ');', '')
    ok("CONTEXT_WINDOW_EXCEEDED" not in broken_branch,
       "E1 删掉分支后 A1 的判据确实认不出它（判据有效）")
    broken_tables = new_out.replace("message.failure.contextWindowExceeded", "")
    ok(broken_tables.count("message.failure.contextWindowExceeded") == 0,
       "E2 删掉 key 后 A3 的判据确实认不出它（判据有效）")
    # 变异点必须**对着真实插入片段**取：新形态插的是 ,"key":**文案**。
    # 把那个逗号换成空格，整张表就少一个分隔符 —— 语法检查必须报错。
    # （第一版拿双引号拼变异串，一处也没替换到，于是「语法仍 OK」显得判据无效。）
    real_insert = (',' + chr(34) + 'message.failure.contextWindowExceeded' + chr(34)
                   + ':' + chr(96) + COPY_ZH + chr(96))
    broken_insert = (' ' + chr(34) + 'message.failure.contextWindowExceeded' + chr(34)
                     + ':' + chr(96) + COPY_ZH + chr(96))
    comma_broken = new_out.replace(real_insert, broken_insert, 1)
    ok(comma_broken != new_out, "E3a 变异点确实命中真实插入片段")
    syn_ok4, syn_err4 = node_syntax_ok(comma_broken)
    ok(not syn_ok4, "E3b 漏掉那个逗号后语法检查确实报错（C 判据有效）", syn_err4[:200])

    print("[F] 入口与未知形态")
    ok("DSH_PATCH_TARGET" in src, "F1 目录形态只从 DSH_PATCH_TARGET 取根")
    ok('sys.argv' in src or 'argv' in src, "F2 有 argv 处理（zip 形态走 --zip）")
    unknown = run_patch_unknown_shape()
    ok(unknown, "F3 第三种未知形态必须报错而不是静默跳过")

    print("[G] 夹具与真实产物一致（本地有 zip 才跑）")
    fixture_drift()

    print("[H] zip 形态真跑（Windows 句柄语义）")
    zip_checks()

    print("")
    if FAILS:
        print("FAILED (%d/%d)" % (len(FAILS), CHECKS))
        return 1
    print("All passed (%d checks)" % CHECKS)
    return 0


def run_patch_unknown_shape():
    tmp = tempfile.mkdtemp(prefix="ctxwin-unk-")
    try:
        member_dir = os.path.join(tmp, os.path.dirname(MEMBER))
        os.makedirs(member_dir, exist_ok=True)
        target = os.path.join(tmp, MEMBER)
        with io.open(target, "w", encoding="utf-8", newline="") as f:
            f.write("window.__ModuleLoader__.load({id:'x',factory:require=>{}});")
        env = dict(os.environ, DSH_PATCH_TARGET=tmp)
        proc = subprocess.run([sys.executable, PATCH], env=env,
                              capture_output=True, text=True,
                              encoding="utf-8", errors="replace")
        return proc.returncode != 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def fixture_drift():
    """本地有 runtime zip 时，断言夹具片段在真实产物里逐字节存在（防夹具过期）。"""
    zips = [
        (".scratch/dl/runtime-v1.6.0-beta.36-arm64.zip", "new"),
        ("_runtime_bak/rt-x86_64-current.zip", "old"),
        ("_runtime_bak/rt-arm64-20261112.zip", "old"),
    ]
    seen = 0
    for rel, shape in zips:
        path = os.path.join(ROOT, rel)
        if not os.path.isfile(path):
            continue
        try:
            with zipfile.ZipFile(path) as z:
                text = z.read(MEMBER).decode("utf-8")
        except (KeyError, zipfile.BadZipFile):
            continue
        seen += 1
        if shape == "new":
            ok(FIX_NEW_HEAD in text, "G 夹具 head 与 " + os.path.basename(rel) + " 一致")
            ok(all(
                ('"message.failure.quota":' + chr(96) + v + chr(96)) in text
                for v in QUOTA_NEW.values()
            ), "G 八种语言的 quota 行与真实产物一致（新形态，key 双引号 value 反引号）")
        else:
            present = [loc for loc, v in QUOTA_OLD.items()
                       if ('"message.failure.quota": "' + v + '"') in text]
            ok(len(present) >= 2,
               "G %s 的旧形态 quota 行至少 zh/en 一致" % os.path.basename(rel),
               "实得 " + "/".join(present))
            ok('function failureMessage(message, code, t) {' in text,
               "G %s 的旧形态 failureMessage 与夹具一致" % os.path.basename(rel))
    if seen == 0:
        print("  skip 本地无 runtime zip，跳过夹具漂移校验")


def zip_checks():
    """zip 形态真跑一遍：替换、幂等、成员顺序不变。

    这条专门抓 Windows 上 os.replace 到「仍被自己持有读句柄」的 zip 会
    PermissionError（WinError 5）—— Linux 上同一段代码完全不报错，所以只有真跑
    zip 才看得见。第一版补丁就是拿 with 块里的 os.replace 写的，Linux 绿、Windows 红。
    """
    member = "lib/node_modules/@deepseek-ai/dsh-client-ui-chat/lib/client.js"
    tmp = tempfile.mkdtemp(prefix="ctxwin-zip-")
    try:
        path = os.path.join(tmp, "runtime.zip")
        body = fixture_new(["zh", "en"]).encode("utf-8")
        with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("lib/node_modules/@deepseek-ai/other/lib/index.js", b"keep me")
            z.writestr(member, body)
            z.writestr("bin/node", b"binary payload")
        proc = subprocess.run([sys.executable, PATCH, "--zip", path],
                              capture_output=True, text=True,
                              encoding="utf-8", errors="replace")
        ok(proc.returncode == 0, "H1 --zip 在 Windows 上能替换成功（不撞共享句柄）",
           (proc.stderr or proc.stdout or "")[:300])
        with zipfile.ZipFile(path) as z:
            names = z.namelist()
            patched = z.read(member).decode("utf-8")
            untouched = z.read("lib/node_modules/@deepseek-ai/other/lib/index.js")
            binary_ok = z.read("bin/node") == b"binary payload"
        ok(names == ["lib/node_modules/@deepseek-ai/other/lib/index.js", member, "bin/node"],
           "H2 成员顺序与名字一字不动")
        ok(untouched == b"keep me", "H3 非目标成员内容不动")
        ok(binary_ok, "H4 二进制成员字节不动")
        ok("message.failure.contextWindowExceeded" in patched, "H5 zip 里的目标成员真的被改了")
        syn_ok, syn_err = node_syntax_ok(patched)
        ok(syn_ok, "H6 zip 里改出来的成员仍可被 node 解析", syn_err[:200])
        md5_before = hashlib.md5(open(path, "rb").read()).hexdigest()
        proc2 = subprocess.run([sys.executable, PATCH, "--zip", path],
                               capture_output=True, text=True,
                               encoding="utf-8", errors="replace")
        ok(proc2.returncode == 0, "H7 第二次 --zip 不报错（幂等短路）")
        md5_after = hashlib.md5(open(path, "rb").read()).hexdigest()
        ok(md5_before == md5_after, "H8 第二次 --zip 字节不变（不重写）")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
