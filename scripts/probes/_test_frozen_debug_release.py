#!/usr/bin/env python3
"""v1.4.76 debug 包冻结守卫（离线部分，2026-12-04 用户决策）。

## 背景
发布渠道不再外发 debug 签名包，唯一保留的是 v1.4.76。那个 Release 既是
「历史 debug 样本」，也是排查 debuggable-only 问题的复现基线 —— 一旦被删
或被覆盖，就永久失去可比对的产物。

## 这条探针守什么
1. 冻结清单（docs/release-notes/v1.4.76-debug-frozen.md）里的资产名/大小/sha256
   与 workflow 里 `guard-frozen-release` 作业的期望值**逐项一致**。
   改一处忘改另一处，两边立刻对不上。
2. 三个发布作业的 `files:` 仍然只收 release 变体 —— 防有人「顺手」把 debug 加回去
   （那会把冻结的意义和挑选成本一起还回来）。
3. CI 守卫作业存在且挂在 push/schedule 触发上。

## 不做的事
不联网校验线上 Release（那是 `guard-frozen-release` 作业的活，需要 token）。
本探针只保证「仓库里写的期望值彼此自洽」。

运行：python scripts/probes/_test_frozen_debug_release.py
"""
from __future__ import annotations

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DOC = os.path.join(ROOT, "docs/release-notes/v1.4.76-debug-frozen.md")
WF = os.path.join(ROOT, ".github/workflows/android-build.yml")

failures: list[str] = []


def check(name: str, cond: bool, detail: str = "") -> None:
    if cond:
        print(f"  PASS  {name}")
    else:
        print(f"  FAIL  {name}{(' — ' + detail) if detail else ''}")
        failures.append(name)


def main() -> int:
    if not os.path.isfile(DOC):
        print(f"FAIL: 缺少冻结清单 {DOC}")
        return 1
    if not os.path.isfile(WF):
        print(f"FAIL: 缺少 workflow {WF}")
        return 1

    doc = open(DOC, encoding="utf-8").read()
    wf = open(WF, encoding="utf-8").read()

    # ── 1. 文档里的 (资产名, 大小, sha) 表 ──────────────────────────────
    doc_rows = re.findall(
        r"\|\s*`([^`]+.apk)`\s*\|\s*([0-9]+)\s*\|\s*`([0-9a-f]{64})`\s*\|", doc
    )
    check("冻结清单解析出 8 个 APK 行", len(doc_rows) == 8, f"got {len(doc_rows)}")
    doc_map = {name: (int(size), sha) for name, size, sha in doc_rows}

    # ── 2. workflow 守卫作业里的期望值 ───────────────────────────────────
    guard = re.search(
        r"^\s*guard-frozen-release:\s*(.*?)(?:^\s*# ---|^\s*build-monitor:)",
        wf, re.S | re.M,
    )
    check("workflow 存在 guard-frozen-release 作业", bool(guard))
    gtext = guard.group(1) if guard else ""

    for name, (size, sha) in sorted(doc_map.items()):
        check(f"守卫作业含 {name}", name in gtext)
        check(f"守卫作业含 {name} 的 sha256", sha in gtext)

    # ── 3. 三个发布作业只收 release 变体 ─────────────────────────────────────
    for job in ("publish-preview", "publish-release", "publish-edge"):
        # 作业头是两个空格缩进的 `<name>:`，到下一个同样缩进的作业头为止
        blk = re.search(
            rf"^  {job}:\s*(.*?)(?=^  [a-z-]+:\s*$|\Z)",
            wf, re.S | re.M,
        )
        check(f"{job} 作业存在", bool(blk))
        if not blk:
            continue
        b = blk.group(1)
        check(f"{job} 的 files 含 release 变体", "*-release.apk" in b or "-release.apk" in b)
        # 关键：不能再出现裸的 apk/*.apk 通配（那会把 debug 一起带上）
        check(f"{job} 的 files 不含裸 apk/*.apk 通配", "apk/*.apk" not in b)

    # ── 4. 守卫作业挂在 push main + schedule ─────────────────────────────
    check(
        "守卫作业挂了 push(main) 或 schedule 触发",
        bool(re.search(r"refs/heads/main", gtext)) or bool(re.search(r"schedule", gtext)),
    )

    print()
    if failures:
        print(f"{len(failures)} check(s) failed")
        return 1
    print("all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())