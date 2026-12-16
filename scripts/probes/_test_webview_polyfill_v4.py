#!/usr/bin/env python3
"""v1.4.19 · issue #40：polyfill v4 语义测试（WebView 96 模拟环境）。

原文件只 print 一行说明，CI 的 _test_*.py 循环因此把它当 PASS（空壳假绿，审查
2026-12-15）。真正的断言在配套 .mjs（Node vm 沙箱里跑 polyfill 语义），这里改为
透传执行它：node 不存在或 .mjs 失败都非零退出。
"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
MJS = os.path.join(HERE, "_test_webview_polyfill_v4.mjs")

def main() -> int:
    if not os.path.isfile(MJS):
        print("FAIL: missing " + MJS)
        return 1
    node = shutil.which("node")
    if not node:
        print("FAIL: node not found; install Node 24 to run polyfill probe")
        return 1
    return subprocess.call([node, MJS])

if __name__ == "__main__":
    sys.exit(main())
