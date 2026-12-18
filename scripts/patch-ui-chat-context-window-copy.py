#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""上下文超限时给用户看得懂的可操作提示（单一真源，issue #108 第二项）。

## 为什么需要

issue #108（大会话 40.4 MB / 3349 turn，同一句「在吗」小会话一次过、大会话
5 次全 TRANSPORT）的「期望」里第二条：

    请求体超限时明确提示（例如「上下文过大」+ 建议新建会话），
    而不是 5 次重试全 TRANSPORT。

现状分两层，只有一层是缺的：

  · **分类与重试**上游本来就对。dsh-llm-deepseek 的 providerError() 用
    isContextWindowExceededError() 认出 context_length_exceeded / max context
    length / too large for context 等措辞，归成 CONTEXT_WINDOW_EXCEEDED；而该码
    **不在** DEFAULT_RETRYABLE_CODES（EMPTY_RESPONSE / RATE_LIMIT / SERVER /
    TIMEOUT / TRANSPORT），所以明确 4xx 超限时本来就不会重试 5 次。

  · **给用户看的文案**才是真缺口。dsh-client-ui-chat 的 failureMessage() 只给
    ACCOUNT_SIGNED_OUT / INTERRUPTED / ACCOUNT_SIGN_IN_REQUIRED / QUOTA /
    ACCOUNT_QUOTA / AUTH 配了本地化文案，其余一律 return message —— 于是
    CONTEXT_WINDOW_EXCEEDED 把服务端英文原文原样丢给用户，没有「新建会话」这类
    能照做的建议。

## 修法（只改展示层）

1. failureMessage() 增一个分支：
       if (code === "CONTEXT_WINDOW_EXCEEDED") return t("message.failure.contextWindowExceeded");
2. 每张**实际存在**的 locale 表各加一条同 key 的本地化文案。

**不动错误码、不动 cause、不动重试策略、不动任何控制流** —— 只决定界面显示哪句话。
所以重试行为与 2026-11 的 TRANSPORT 第一层补丁完全保持原样。

## 保守边界（用户选定方案 A）

只在**已经确证**是上下文超限时才换文案。服务端直接掐断 TCP（无 4xx/5xx）时，客户端
物理上分不清「网络抖」与「体太大」；那种情况**不猜**，维持现有 TRANSPORT 文案
（第一层补丁已把请求体字节数拼进去，40.2 MB 这类信息仍在）。
把网络抖动误判成超限的代价，是用户拿到错误结论且无法自我纠正 —— 比少给一句建议更糟。

## 两种现存形态（都在真实产物里核过，各恰好命中 1 处）

1）beta.36 runtime（紧凑、反引号、key 与值之间无空格）：failureMessage 里 QUOTA 分支与
   AUTH 三元写在同一行、无空白；locale 表在同一对象字面量内，key 与值之间只隔一个冒号。

2）旧 runtime（展开、双引号、缩进三制表符、冒号后有空格）：QUOTA 分支与 AUTH 三元各占
   一行；locale 表逐行，行首三个制表符。

旧 runtime 的两个包语言数不同：rt-x86_64-current 只有 zh/en 两张表，
rt-arm64-20261112 有 8 张。所以 locale 处理必须按**实际命中**走，
不能假定 8 张都在 —— 硬塞不存在的语言等于凭空造 key。

## 输入

与其它 patch-*.py 一致：
  · 目录形态（已解压 runtime 根）从环境变量 DSH_PATCH_TARGET 读，**不接受 argv 路径**；
  · zip 形态用 --zip <path>，全量重写成临时文件再 os.replace（原件可回退）。

幂等：打过就跳过（叶标记 MARKER）。锚点命中 0 处且形态也认不出 → SystemExit（不静默跳过）；
命中 >1 → SystemExit（拒绝猜）。locale 表 0 处视为「该语言不存在」跳过，>1 处报错。
"""
from __future__ import annotations

import os
import sys
import zipfile

for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

MARKER = "[dsh-android: ui-chat context-window copy]"

# runtime 里的真实相对路径（目录形态与 zip 形态**同一个**）。
# 写成 os.path.join 会带上反斜杠，zip 成员名用的是正斜杠，故此处直接写字面量。
FULL_MEMBER = "lib/node_modules/@deepseek-ai/dsh-client-ui-chat/lib/client.js"

CODE = "CONTEXT_WINDOW_EXCEEDED"
KEY = "message.failure.contextWindowExceeded"

# 各语言文案。两边都是「说清是什么 + 告诉用户能做什么」，不带品牌或内部术语。
# 刻意不提具体字节阈值：真实上限随模型与版本变化，写死会过期。
COPY = {
    "zh": "本轮对话的上下文已超出模型上限。可以新建一个会话，或先压缩上下文再继续。",
    "en": "This conversation's context exceeds the model limit. Start a new conversation, or compact the context, then continue.",
    "ja": "この会話のコンテキストがモデルの上限を超えています。新しい会話を開始するか、コンテキストを圧縮してから続けてください。",
    "es": "El contexto de esta conversación supera el límite del modelo. Inicia una conversación nueva o compacta el contexto y luego continúa.",
    "fr": "Le contexte de cette conversation dépasse la limite du modèle. Démarrez une nouvelle conversation ou compactez le contexte, puis continuez.",
    "de": "Der Kontext dieser Unterhaltung überschreitet das Modelllimit. Starte eine neue Unterhaltung oder komprimiere den Kontext und fahre dann fort.",
    "ru": "Контекст этого диалога превышает лимит модели. Начните новый диалог или сожмите контекст, затем продолжайте.",
    "pt": "O contexto desta conversa excede o limite do modelo. Inicie uma conversa nova ou compacte o contexto e continue.",
}

BT = chr(96)

# ── 形态 1：beta.36 runtime（紧凑反引号）───────────────────────────────────
NEW_FM_OLD = (
    "if(code===" + BT + "QUOTA" + BT + "||code===" + BT + "ACCOUNT_QUOTA" + BT
    + ")return t(" + BT + "message.failure.quota" + BT + ");"
    "return code===" + BT + "AUTH" + BT + "?t(" + BT + "message.failure.auth" + BT + "):message}"
)
NEW_FM_NEW = (
    "if(code===" + BT + "QUOTA" + BT + "||code===" + BT + "ACCOUNT_QUOTA" + BT
    + ")return t(" + BT + "message.failure.quota" + BT + ");"
    # 只加这一个分支；AUTH 兜底与 return message 一字不动。
    "if(code===" + BT + CODE + BT + ")return t(" + BT + KEY + BT + ");"
    "return code===" + BT + "AUTH" + BT + "?t(" + BT + "message.failure.auth" + BT + "):message}"
)

# ── 形态 2：旧 runtime（展开双引号）─────────────────────────────────────
OLD_FM_OLD = (
    '\t\t\tif (code === "QUOTA" || code === "ACCOUNT_QUOTA") '
    'return t("message.failure.quota");'
    "\n"
    '\t\t\treturn code === "AUTH" ? t("message.failure.auth") : message;'
)
OLD_FM_NEW = (
    '\t\t\tif (code === "QUOTA" || code === "ACCOUNT_QUOTA") '
    'return t("message.failure.quota");'
    "\n"
    '\t\t\tif (code === "' + CODE + '") return t("' + KEY + '");'
    "\n"
    '\t\t\treturn code === "AUTH" ? t("message.failure.auth") : message;'
)

# 两种形态的 locale 行（值取自真实产物）
LOCALE_QUOTA = {
    "zh": "当前请求的额度已用尽",
    "en": "Request quota exhausted.",
    "ja": "リクエストのクォータを使い切りました。",
    "es": "Solicitud de cupo agotado.",
    "fr": "Quota de demandes épuisé.",
    "de": "Anforderungskontingent ausgeschöpft.",
    "ru": "Квота запросов исчерпана.",
    "pt": "Cota de solicitação esgotada.",
}


def _new_quota_line(locale: str) -> str:
    """beta.36 真实排版：**key 用双引号、value 用反引号**，中间只有一个冒号。

    曾按「双反引号」写锚点，8 张表一处也匹配不到 —— 那会让补丁在真实产物上直接
    SystemExit，而只看补丁源码的断言照样全绿。
    """
    return '"message.failure.quota":' + BT + LOCALE_QUOTA[locale] + BT


def _old_quota_line(locale: str) -> str:
    return '\t\t\t"message.failure.quota": "' + LOCALE_QUOTA[locale] + '",'


def patch_new_shape(text: str) -> tuple[str, list[str]]:
    applied: list[str] = []
    if text.count(NEW_FM_OLD) != 1:
        raise SystemExit(
            "错误：failureMessage 尾部锚点在 beta.36 形态里命中 %d 次（期望 1）。\n"
            "  上游改了这个函数？先看真实产物再决定。" % text.count(NEW_FM_OLD)
        )
    text = text.replace(NEW_FM_OLD, NEW_FM_NEW, 1)
    applied.append("failure-branch(new)")

    for locale in LOCALE_QUOTA:
        anchor = _new_quota_line(locale)
        hits = text.count(anchor)
        if hits == 0:
            continue  # 该语言表不存在（x86 包只有 zh/en）
        if hits != 1:
            raise SystemExit(
                "错误：%s 的 quota 行在 beta.36 形态里命中 %d 次（期望 1）。"
                % (locale, hits)
            )
        text = text.replace(
            anchor, anchor + ',"' + KEY + '":' + BT + COPY[locale] + BT, 1
        )
        applied.append("locale-" + locale + "(new)")
    if not any(a.startswith("locale-") for a in applied):
        raise SystemExit("错误：beta.36 形态里一张 locale 表都没找到 —— 产物形态变了")
    return text, applied


def patch_old_shape(text: str) -> tuple[str, list[str]]:
    applied: list[str] = []
    if text.count(OLD_FM_OLD) != 1:
        raise SystemExit(
            "错误：failureMessage 尾部锚点在旧形态里命中 %d 次（期望 1）。\n"
            "  上游改了这个函数？先看真实产物再决定。" % text.count(OLD_FM_OLD)
        )
    text = text.replace(OLD_FM_OLD, OLD_FM_NEW, 1)
    applied.append("failure-branch(old)")

    for locale in LOCALE_QUOTA:
        anchor = _old_quota_line(locale)
        hits = text.count(anchor)
        if hits == 0:
            continue  # 该语言表不存在
        if hits != 1:
            raise SystemExit(
                "错误：%s 的 quota 行在旧形态里命中 %d 次（期望 1 或 0）。" % (locale, hits)
            )
        text = text.replace(
            anchor,
            anchor + '\n\t\t\t"' + KEY + '": "' + COPY[locale] + '",',
            1,
        )
        applied.append("locale-" + locale + "(old)")
    if not any(a.startswith("locale-") for a in applied):
        raise SystemExit("错误：旧形态里一张 locale 表都没找到 —— 产物形态变了")
    return text, applied


def patch_text(text: str) -> tuple[str, list[str]]:
    """按真实产物形态分派。认不出形态就红，不猜。"""
    if KEY in text:
        return text, ["already-patched"]
    if NEW_FM_OLD in text:
        return patch_new_shape(text)
    if OLD_FM_OLD in text:
        return patch_old_shape(text)
    raise SystemExit(
        "错误：认不出 dsh-client-ui-chat 的 failureMessage 形态（两种锚点都 0 命中）。\n"
        "  beta.36 形态：QUOTA 分支与 AUTH 三元同行、无空白、反引号。\n"
        "  旧产形态：两者各占一行、缩进三制表符、双引号。\n"
        "  两者都不在说明上游改了函数或包被换成别的构建，先核对真实产物。"
    )


def patch_dir(root: str) -> None:
    target = os.path.join(root, FULL_MEMBER.replace("/", os.sep))
    if not os.path.isfile(target):
        raise SystemExit("错误：找不到 %s" % target)
    with open(target, "r", encoding="utf-8", newline="") as f:
        text = f.read()
    patched, applied = patch_text(text)
    if applied == ["already-patched"]:
        print("skip: already patched (%s)" % MARKER)
        return
    with open(target, "w", encoding="utf-8", newline="") as f:
        f.write(patched)
    print("%s patched: %s" % (MARKER, ", ".join(applied)))


def patch_zip(zip_path: str) -> None:
    tmp = zip_path + ".ctxwin-tmp"
    # 重写与替换必须分开，且**先关掉原 zip**：Windows 上 os.replace 到仍被自己
    # 持有句柄的文件会 PermissionError（WinError 5），Linux 不会 —— 只在 CI 与
    # 本机分别跑才发现。读句柄在 with 块结束时关闭，所以 replace 必须写在块外。
    with zipfile.ZipFile(zip_path) as z:
        member = FULL_MEMBER
        if member not in z.namelist():
            raise SystemExit("错误：zip 里找不到 %s" % member)
        text = z.read(member).decode("utf-8")
        patched, applied = patch_text(text)
        if applied == ["already-patched"]:
            print("skip: already patched (%s)" % MARKER)
            return
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as out:
            # 逐成员复制：保留原名、顺序与权限，只替换目标那一个。
            for info in z.infolist():
                data = z.read(info.filename)
                if info.filename == member:
                    data = patched.encode("utf-8")
                out.writestr(info, data)
    os.replace(tmp, zip_path)
    print("%s patched %s: %s"
          % (MARKER, os.path.basename(zip_path), ", ".join(applied)))


def main(argv: list[str]) -> int:
    if len(argv) >= 2 and argv[0] == "--zip":
        patch_zip(argv[1])
        return 0
    if argv:
        raise SystemExit(
            "错误：不接受 argv 路径（只从 DSH_PATCH_TARGET 读目录根）。\n"
            "  目录形态：DSH_PATCH_TARGET=<runtime 根> python3 %s\n"
            "  zip 形态：python3 %s --zip <runtime.zip>"
            % (os.path.basename(__file__), os.path.basename(__file__))
        )
    root = os.environ.get("DSH_PATCH_TARGET")
    if not root:
        raise SystemExit("错误：缺 DSH_PATCH_TARGET（已解压的 runtime 根目录）")
    patch_dir(root)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
