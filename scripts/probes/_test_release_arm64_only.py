#!/usr/bin/env python3
"""发布页只发 arm64（离线守卫，2026-12-04 用户决策）。

## 背景
用户决策：x86_64 只用于电脑模拟器，手机用户看不出该下哪个，下错会报
INSTALL_FAILED_NO_MATCHING_ABIS，因此 x86_64 也不进发布页 ——
发布页只剩 arm64-v8a 的 full / noruntime 两个包。

## 这条探针守什么
debug 与 x86_64 都**仍然构建**（build-apk 用它们做资产/ABI/签名校验），
只是不发布。所以判据不是「构建矩阵里没有 x86_64」，而是：

1. 三个发布作业在上传前**物理剔除** x86_64 与 debug；
   只改 files glob 的话，发布说明的表和 update-index 仍会列出下不到的包。
2. 三个作业的「APK 齐全」那一步已收窄到 arm64，且带**反向断言**
   （x86_64 不该还在发布目录里）。
3. files glob 里仍然只有 release 变体（不许把 debug 加回来）。
4. build-apk 仍构建 x86_64 —— 「只停发布」不能变成「停构建」。

## 边界（刻意不检查）
运行时 zip 的归档步骤仍按两个 ABI 循环（release/runtime-<abi>.zip）。
那是给 noruntime 首启下载用的运行时资产，不是 APK；x86_64 的运行时只服务
模拟器自测，保留它与「发布页不给用户 x86_64 APK」不冲突。这条边界写在这里，
免得以后有人看到 x86_64 就以为是漏改。

运行：python scripts/probes/_test_release_arm64_only.py
"""
from __future__ import annotations

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
WF = os.path.join(ROOT, ".github/workflows/android-build.yml")

failures: list[str] = []


def check(name: str, cond: bool, detail: str = "") -> None:
    if cond:
        print(f"  PASS  {name}")
    else:
        print(f"  FAIL  {name}{(' — ' + detail) if detail else ''}")
        failures.append(name)


def job_block(wf: str, job: str) -> str:
    """截出某个作业的文本（到下一个同缩进的作业名为止）。"""
    m = re.search(rf"^  {re.escape(job)}:\s*$", wf, re.M)
    if not m:
        return ""
    start = m.end()
    nxt = re.search(r"^  [a-z][a-z0-9-]*:\s*$", wf[start:], re.M)
    return wf[start : start + nxt.start()] if nxt else wf[start:]


def step_blocks(job: str) -> list[tuple[str, str]]:
    """把作业切成 (步骤名, 步骤正文)。"""
    out: list[tuple[str, str]] = []
    parts = re.split(r"^      - name:\s*", job, flags=re.M)
    for part in parts[1:]:
        name = part.split("\n", 1)[0].strip()
        out.append((name, part))
    return out


def main() -> int:
    if not os.path.isfile(WF):
        print(f"FAIL: 缺少 workflow {WF}")
        return 1
    wf = open(WF, encoding="utf-8").read()

    for job_name in ("publish-preview", "publish-release", "publish-edge"):
        block = job_block(wf, job_name)
        if not block:
            check(f"{job_name} 作业存在", False)
            continue
        check(f"{job_name} 作业存在", True)

        # 1) 物理剔除 x86_64 与 debug
        check(
            f"{job_name} 剔除 x86_64 产物",
            bool(re.search(r"rm -f .*apk/\*-x86_64-\*\.apk", block)),
            "缺 rm -f apk/*-x86_64-*.apk",
        )
        check(
            f"{job_name} 剔除 debug 产物",
            bool(re.search(r"rm -f .*apk/\*-debug\*\.apk", block)),
            "缺 rm -f apk/*-debug*.apk",
        )

        # 2) 「APK 齐全」那一步收窄到 arm64，并带反向断言
        apk_steps = [(n, b) for n, b in step_blocks(block) if "齐全" in n]
        check(f"{job_name} 有 APK 齐全检查步骤", bool(apk_steps))
        for name, body in apk_steps:
            check(
                f"{job_name} 齐全检查不按两个 ABI 循环",
                "for abi in arm64-v8a x86_64" not in body,
                f"步骤「{name}」仍在循环两个 ABI",
            )
            check(
                f"{job_name} 齐全检查指向 arm64",
                "arm64-v8a" in body,
                f"步骤「{name}」没提 arm64-v8a",
            )
        check(
            f"{job_name} 带 x86_64 反向断言",
            bool(re.search(r"!\s*ls apk/\*-x86_64-\*\.apk", block)),
            "缺『x86_64 不该留在发布目录』的反向断言",
        )

        # 3) files glob 只收 release 变体
        # publish-edge 只下载 *-noruntime 工件（pattern: dsh-android-apk-*-noruntime），
        # apk/ 里没有 full 形态的 *-release.apk；要求两个 glob 都出现会让
        # softprops/action-gh-release 因 unmatched pattern 失败（47591ad1 实测）。
        # preview/release 仍要求 full + noruntime 两个 glob 都在。
        files_part = block[block.find("files:") :] if "files:" in block else ""
        needs_full = job_name != "publish-edge"
        has_glob = "apk/*-release-noruntime.apk" in files_part and (
            not needs_full or "apk/*-release.apk" in files_part
        )
        check(
            f"{job_name} files 只收 release 变体",
            has_glob,
            "files 段缺 release glob",
        )
        check(
            f"{job_name} files 不含通配 apk/*.apk",
            "apk/*.apk" not in files_part,
            "files 段仍有 apk/*.apk（会把 debug/x86_64 一起收进去）",
        )

    # 4) 构建矩阵仍保留 x86_64
    build = job_block(wf, "build-apk")
    check(
        "build-apk 仍构建 x86_64（只停发布，不停构建）",
        "abi: x86_64" in build,
        "构建矩阵里丢了 x86_64 —— 那会让『只停发布』变成『停构建』",
    )

    print()
    if failures:
        print(f"{len(failures)} 项未通过：")
        for f in failures:
            print(f"  - {f}")
        return 1
    print("all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
