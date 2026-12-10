#!/usr/bin/env python3
"""设置页扩展计数回填的代次守卫（取自主线 0519bdf7）。

## 为什么需要这个探针

`SettingsActivity.refreshExtEntry()` 把 `ExtensionManager.activeCount()` 挪到后台线程算，
算完再 `runOnUiThread` 回填 TextView。连续进出设置页时，**上一轮的后台线程可能在下一轮
的占位之后才完成**，于是把新一轮的占位覆盖成上一轮的数字。

值本身往往相同（扩展数没变），但语义上不该跨轮。主线用代次计数修掉：进入时
`++extCountGeneration`，回填前比对，不等则直接返回。

## 判据

只做**结构性**校验，不冒充行为验证：

1. `extCountGeneration` 字段存在且为 `Int`；
2. 在 `refreshExtEntry` **函数体内**、后台线程**之前**自增并捕获；
3. 回填**之前**比对代次，不等时 `return@runOnUiThread`；
4. 比对早于回填赋值（只 grep 存在是不够的 —— 写在赋值之后等于没判断）。

锚点全部限定在 `refreshExtEntry` 的花括号范围内。文件里另有多处 `Thread({`
（如 :215 lan-stop），全局匹配会指错行 —— 本探针第一版就因此误判，特此记下。

## 已知边界

- 竞态本身需真机上「连续进出 + 扩展数变化 + 旧线程后完成」三者同时成立，本探针不覆盖。
- 没有单元测试：触发条件依赖线程调度，JVM 单测无法稳定复现。
- 只对当前实现形态有效；若改成协程或 Join，探针需同步更新。

## 用法

    python scripts/probes/_test_ext_count_generation.py
"""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "app/src/main/java/app/dsh/mobile/SettingsActivity.kt"


def function_span(lines, header):
    """返回 header 所在函数的 (起始行, 结束行)，1 基，闭区间。"""
    start = None
    for i, ln in enumerate(lines, 1):
        if header in ln:
            start = i
            break
    if start is None:
        return None
    depth = 0
    opened = False
    for i in range(start, len(lines) + 1):
        depth += lines[i - 1].count("{") - lines[i - 1].count("}")
        if "{" in lines[i - 1]:
            opened = True
        if opened and depth <= 0:
            return (start, i)
    return (start, len(lines))


def main() -> int:
    if not SRC.is_file():
        print(f"FAIL: {SRC} 不存在")
        return 1
    text = SRC.read_text(encoding="utf-8")
    lines = text.splitlines()

    span = function_span(lines, "private fun refreshExtEntry()")
    if span is None:
        print("FAIL: 找不到 refreshExtEntry()")
        return 1
    lo, hi = span

    failures = []

    if "private var extCountGeneration = 0" not in text:
        failures.append("缺少 extCountGeneration 字段（或类型不是 Int）")

    inc = [i for i in range(lo, hi + 1) if "++extCountGeneration" in lines[i - 1]]
    thread = [i for i in range(lo, hi + 1) if "Thread({" in lines[i - 1]]
    guard = [i for i in range(lo, hi + 1) if "generation != extCountGeneration" in lines[i - 1]]
    assign = [
        i for i in range(lo, hi + 1)
        if "R.id.valExt" in lines[i - 1] and ".text =" in lines[i - 1]
    ]

    if not inc:
        failures.append(f"refreshExtEntry({lo}-{hi}) 内缺少 ++extCountGeneration")
    elif not thread:
        failures.append("函数内找不到 Thread({ 后台线程起点")
    elif not (inc[0] < thread[0]):
        failures.append(f"代次自增({inc[0]}) 不在后台线程({thread[0]}) 之前")

    if not guard:
        failures.append("缺少代次比对 generation != extCountGeneration")
    elif "return@runOnUiThread" not in text:
        failures.append("比对命中但缺少 return@runOnUiThread")

    if not assign:
        failures.append("找不到 valExt 的回填赋值")
    elif guard and not (guard[0] < assign[0]):
        failures.append(
            f"代次比对({guard[0]}) 在回填({assign[0]}) 之后 —— 先赋值再判断等于没判断"
        )

    if failures:
        print("FAIL:")
        for f in failures:
            print("  -", f)
        return 1

    print(f"OK refreshExtEntry({lo}-{hi})：自增({inc[0]}) < 线程({thread[0]})，"
          f"守卫({guard[0]}) < 回填({assign[0]})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
