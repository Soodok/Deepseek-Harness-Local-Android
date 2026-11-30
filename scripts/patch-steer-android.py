#!/usr/bin/env python3
"""插话（steer）在 Android 端的两处引擎侧修复（单一真源）。

对应私人反馈库 reports.db 的 82c93406（HONOR BKQ-AN90 / 1.6.0-beta.31 / vC407）：
「移动端插话失效：消息进不了会话」。反馈者自己扒出了四层阻断，其中两层在引擎：

  A. 会话控制器（dsh-api-session-controller/lib/index.js）
     ```
     if (request.action.kind === "steer" &&
         (target !== "next-turn" || agent.status !== "running")) throw ...
     ```
     而 `agent.steer()` 写入的恰恰是 **next-step**（见 dsh-agent-loop：
     `steer(input) { this.send(input, "next-step", true); }`）。
     于是引擎自己的语义对不上：「插话」只能插 next-turn，而插话的落点就是 next-step。

  B. 会话 UI（dsh-client-ui-conversation/lib/client.js）
     `steerQueue()` 只遍历 `inbox["next-turn"]`，next-step 里的行永远轮不到；
     且 `session/steer-unavailable` 被直接 `return` 吞掉 —— 用户看不到任何提示，
     表现就是「消息发出去了，AI 像没看见」。

## 修法

A. 去掉 `target !== "next-turn"` 这一条，保留 `agent.status !== "running"`：
   插话本来只对「正在跑的回合」有意义，这个守卫是正确语义，不能一起删。
B. 遍历 next-turn + next-step 两个队列；`steer-unavailable` 改为**提示一次**，
   `queue-item-not-found` 仍静默收敛（那是「这一行已被 agent 取走」，属正常竞态）。

两条都是**文本级替换**，不引入新依赖、不改控制流以外的结构。幂等：打过就跳过。

输入自动识别：目录（runtime 已解压）或 .zip（本地改包），与其它 patch-*.py 一致。
"""
from __future__ import annotations

import os
import shutil
import sys
import zipfile

MARKER = "[dsh-android: steer]"

SC_DIR = os.path.join("node_modules", "@deepseek-ai", "dsh-api-session-controller")
SC_MEMBER = "lib/index.js"
CONV_DIR = os.path.join("node_modules", "@deepseek-ai", "dsh-client-ui-conversation")
CONV_MEMBER = "lib/client.js"

# ── A. 会话控制器 ────────────────────────────────────────────────────────
SC_ANCHOR = (
    'if (request.action.kind === "steer" && (target !== "next-turn" || '
    'agent.status !== "running")) throw new RemoteError("session/steer-unavailable", '
    '"current turn no longer accepts steering", { itemId: request.itemId });'
)

SC_PATCHED = (
    "// " + MARKER + " 插话的落点本来就是 next-step（agent.steer 写的就是它），\n"
    "\t\t// 旧守卫只放行 next-turn，等于把引擎自己的插话语义挡死。\n"
    "\t\t// 保留 status !== running：插话只对正在跑的回合有意义。\n"
    "\t\tif (request.action.kind === \"steer\" && agent.status !== \"running\") "
    "throw new RemoteError(\"session/steer-unavailable\", "
    "\"current turn no longer accepts steering\", { itemId: request.itemId });"
)

# ── B. 会话 UI ───────────────────────────────────────────────────────────
#
# ⚠️ 两套形态都要支持（2026-11-30 CI 连续三次红就栽在这）：
#   · 未压缩形态（rc.2 / v1.5.0 运行时里就是它，20064 行）—— 锚点带空格与双引号；
#   · 压缩形态（**npm 发布的 rc.3 起** rolldown 打成单文件，26 行 / 685KB）——
#     锚点没有空格，模板字面量用反引号。
# 只写未压缩形态时，压缩产物上计数 = 0 → 立刻 SystemExit，runtime-build 的
# Step 5 全红，滚动运行时永远发不出去（用户拿不到任何修复）。
#
# 三处都要改，不只是 steerQueue：
#   ① steerQueue 只遍历 next-turn；
#   ② steerQueue 把 steer-unavailable 静默 return；
#   ③ updateQueue **自己也吞掉同一个错误码** —— 更上游的一层：UI 的 applyAction
#      靠 try/catch 弹提示，这里先 return 会让 catch 永不触发。
CONV_QUEUE = {
    "pretty": (
        'const queued = session.projections.faceOf("inbox").getSnapshot()?.["next-turn"] ?? [];',
        "// " + MARKER + " 插话要覆盖 next-step：那才是 steer 的落点。\n"
        "\t\t\tconst inbox = session.projections.faceOf(\"inbox\").getSnapshot() ?? {};\n"
        "\t\t\tconst queued = [...(inbox[\"next-turn\"] ?? []), ...(inbox[\"next-step\"] ?? [])];",
    ),
    "min": (
        "const queued=session.projections.faceOf(`inbox`).getSnapshot()?.[`next-turn`]??[];",
        "/* " + MARKER + " steer 要覆盖 next-step，那才是它的落点 */"
        "const inbox=session.projections.faceOf(`inbox`).getSnapshot()??{};"
        "const queued=[...(inbox[`next-turn`]??[]),...(inbox[`next-step`]??[])];",
    ),
}

CONV_NOTICE = {
    "pretty": (
        'if (result.error.code === "session/steer-unavailable" || '
        'result.error.code === "session/queue-item-not-found") return;',
        "// " + MARKER + " 只有「这一行已被 agent 取走」才静默收敛；\n"
        "\t\t\t\t// steer-unavailable 必须让用户看到一次 —— 原来的静默 return\n"
        "\t\t\t\t// 就是「消息发出去了、AI 像没看见」的直接成因。\n"
        "\t\t\t\tif (result.error.code === \"session/queue-item-not-found\") return;",
    ),
    "min": (
        "if(result.error.code===`session/steer-unavailable`||"
        "result.error.code===`session/queue-item-not-found`)return;",
        "/* " + MARKER + " 只对 queue-item-not-found 静默 */"
        "if(result.error.code===`session/queue-item-not-found`)return;",
    ),
}

CONV_UPDATE_QUEUE = {
    "pretty": (
        'if (action.kind === "steer" && (result.error.code === "session/steer-unavailable" || '
        'result.error.code === "session/queue-item-not-found")) return;',
        "// " + MARKER + " updateQueue 不能把 steer 的失败也吞掉：UI 靠 catch 弹提示，\n"
        "\t\t\t\t// 这里先 return 会让 catch 永不触发（表现同「点了没反应」）。\n"
        "\t\t\t\tif (action.kind === \"steer\" && result.error.code === "
        "\"session/queue-item-not-found\") return;",
    ),
    "min": (
        "if(action.kind===`steer`&&(result.error.code===`session/steer-unavailable`||"
        "result.error.code===`session/queue-item-not-found`))return;",
        "/* " + MARKER + " updateQueue 不能吞 steer 失败 */"
        "if(action.kind===`steer`&&result.error.code===`session/queue-item-not-found`)return;",
    ),
}


def _apply_spec(text: str, spec: dict, label: str):
    """按 pretty / min 两种形态各试一次，必须恰好命中一处。返回 (新文本, 形态名)。"""
    hits = [(form, a, r) for form, (a, r) in spec.items() if text.count(a) == 1]
    if len(hits) == 1:
        form, anchor, replacement = hits[0]
        return text.replace(anchor, replacement, 1), form
    if len(hits) > 1:
        raise SystemExit(
            "错误：%s 在两种形态里都命中（%s）—— 上游形态变了？"
            % (label, ", ".join(h[0] for h in hits))
        )
    return text, None

def patch_sc(text: str) -> tuple[str, list[str]]:
    if MARKER in text and "agent.status !== \"running\") throw new RemoteError(\"session/steer-unavailable\"" in text:
        return text, ["already-patched"]
    count = text.count(SC_ANCHOR)
    if count != 1:
        raise SystemExit(
            f"错误：会话控制器的 steer 守卫出现 {count} 次（期望 1）—— 上游形态变了？"
        )
    return text.replace(SC_ANCHOR, SC_PATCHED, 1), ["steer-allow-next-step"]


def patch_conv(text: str) -> tuple[str, list[str]]:
    # 三处各打一遍。每处独立判「是否已打」：不能只看 MARKER ——
    # 上一条修好之后，若只打了队列，提示那条仍会漏（等价于修了一半）。
    applied = []
    for spec, label in (
        (CONV_QUEUE, "steer-covers-next-step"),
        (CONV_NOTICE, "steer-failure-notice"),
        (CONV_UPDATE_QUEUE, "update-queue-notice"),
    ):
        new_text, form = _apply_spec(text, spec, label)
        if form is None:
            # 锚点已不存在：只可能是「本形态已被替换过」。若连标记都没有，
            # 说明上游改了代码结构 —— 必须报错而不是静默跳过。
            if MARKER not in text:
                raise SystemExit(
                    "错误：%s 的锚点未命中（上游形态变了？）" % label
                )
            applied.append(label + "=already")
        else:
            text = new_text
            applied.append(label + "=" + form)
    return text, applied


def _patch_file(path: str, fn) -> None:
    with open(path, "r", encoding="utf-8") as f:
        text = f.read()
    updated, applied = fn(text)
    if updated == text:
        print(f"  {os.path.basename(path)}: 已是补丁形态（{', '.join(applied)}）")
        return
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(updated)
    print(f"  {os.path.basename(path)}: 已打补丁 -> {', '.join(applied)}")


def patch_dir(root: str) -> None:
    sc = os.path.join(root, "lib", SC_DIR, SC_MEMBER)
    conv = os.path.join(root, "lib", CONV_DIR, CONV_MEMBER)
    for path, fn in ((sc, patch_sc), (conv, patch_conv)):
        if not os.path.isfile(path):
            raise SystemExit(f"错误：找不到 {path}")
        _patch_file(path, fn)


def patch_zip(zip_path: str, backup_dir: str | None) -> None:
    members = [
        ("lib/" + SC_DIR.replace(os.sep, "/") + "/" + SC_MEMBER, patch_sc),
        ("lib/" + CONV_DIR.replace(os.sep, "/") + "/" + CONV_MEMBER, patch_conv),
    ]
    with zipfile.ZipFile(zip_path, "r") as z:
        texts = {}
        for member, fn in members:
            try:
                raw = z.read(member)
            except KeyError:
                # 前端 UI 包可能不随运行时发布（只随引擎包）；缺了只报跳过，不算失败。
                print(f"  跳过：zip 内没有 {member}")
                continue
            updated, applied = fn(raw.decode("utf-8"))
            if updated != raw.decode("utf-8"):
                texts[member] = (updated, applied)
                print(f"  {os.path.basename(member)}: 已打补丁 -> {', '.join(applied)}")
            else:
                print(f"  {os.path.basename(member)}: 已是补丁形态（{', '.join(applied)}）")
        if not texts:
            return
        if backup_dir:
            os.makedirs(backup_dir, exist_ok=True)
            shutil.copy2(zip_path, os.path.join(backup_dir, os.path.basename(zip_path)))
            print(f"  备份 -> {backup_dir}")
        tmp = zip_path + ".tmp"
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as out:
            for info in z.infolist():
                if info.filename in texts:
                    out.writestr(info, texts[info.filename][0].encode("utf-8"))
                else:
                    out.writestr(info, z.read(info.filename))
    os.replace(tmp, zip_path)


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__)
        return 2
    backup_dir = None
    targets = []
    i = 1
    while i < len(argv):
        arg = argv[i]
        if arg == "--backup-dir":
            i += 1
            backup_dir = argv[i]
        else:
            targets.append(arg)
        i += 1
    for target in targets:
        print(f"steer @ {target}")
        if os.path.isdir(target):
            patch_dir(target)
        elif os.path.isfile(target) and target.lower().endswith(".zip"):
            patch_zip(target, backup_dir)
        else:
            raise SystemExit(f"错误：既不是目录也不是 zip -> {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
