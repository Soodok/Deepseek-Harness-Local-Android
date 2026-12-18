#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""issue #142：WebView 误报 offline 后连接永久 park，必须手点重连（单一真源）。

## 现场（issue #142）

- 转屏 / 引擎重启后偶发卡在「连接异常，点击立即重连」，日志只有一次
  `connection lost, retry #1`，之后没有任何重试动作。
- 根因：`web` 端 `dsh-client-connection` 的 `watchBrowserNetwork()` 只监听
  `online`/`offline` 事件改写 `networkAvailable`；`ConnectionController.loop()` 在
  `!networkAvailable && !immediateRetry` 时 `await waitForAbort(retryDelay.signal)`
  **无限等待**。WebView 转屏 / 页面重建 / 从后台恢复时可能误报 `offline` 且之后
  不再派发 `online`，于是 loop 永久停在 `disconnected`，所有 RPC 挂死。
- 手点「恢复连接」有效是因为 `reconnect()` 把 `immediateRetry` 置 true 越过 park
  立刻重试一次 —— 但 park 本身没修，下次断线仍会卡住。

## 修法（用户给出的第 1+2 条，最小侵入，不改接线与协议）

1) `watchBrowserNetwork()` 在 `pageshow` / `visibilitychange`（可见时）对账一次
   `navigator.onLine`：为 true 且当前不可见状态不是 hidden 时等价于收到一次
   `online`（`setNetworkAvailable(true)`）。卸载时移除这两个监听。
2) park 的 `waitForAbort` 加 15s 超时：到点若仍离线且 loop 在跑，置
   `immediateRetry=true` 后继续循环，形成「每 15s 探一次」的有界重试，不再无限挂死。
   （`reconnect()` / `setNetworkAvailable()` 触发的 abort 仍优先，行为不变。）

## 两种现存形态（都在真实产物里核过，锚点各恰好命中 1 处）

1) 紧凑形态（0.3.0-rc.1 / 0.2.2-rc.5，beta.36 zip、583 APK runtime）：
   `watchBrowserNetwork` 单行、反引号、无空格。
2) 展开形态（旧 runtime：_runtime_bak/rt-x86_64-current.zip 与 rt-arm64-20261112.zip）：
   多行、双引号、三制表符缩进。

## 输入

  · 目录形态从环境变量 DSH_PATCH_TARGET 读根，不接受 argv 路径；
  · zip 形态 --zip <path>：逐成员复制后**关闭原句柄**再 os.replace（Windows 句柄语义）。

幂等：已打（见 MARKER）直接跳过；认不出形态或锚点不是 1 次 → SystemExit（不静默跳过）。
"""
from __future__ import annotations

import os
import sys
import zipfile

for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding='utf-8', errors='replace')
    except Exception:
        pass

MARKER = '[dsh-android: connection network recover]'
FULL_MEMBER = 'lib/node_modules/@deepseek-ai/dsh-client-connection/lib/client.browser.js'
BT = chr(96)

# ── 紧凑形态锚点（0.3.0-rc.1 / 0.2.2-rc.5）─────────────────────────────────
COMPACT_WBN_OLD = (
    'browser.addEventListener(' + BT + 'online' + BT + ',online);'
    'browser.addEventListener(' + BT + 'offline' + BT + ',offline);'
    'return()=>{browser.removeEventListener(' + BT + 'online' + BT + ',online);'
    'browser.removeEventListener(' + BT + 'offline' + BT + ',offline)}}'
)
COMPACT_WBN_NEW = (
    'const netReconcile=()=>{try{if(browser.navigator?.onLine===true&&'
    '(typeof document===`undefined`||document.visibilityState!==`hidden`))'
    'controller.setNetworkAvailable(true)}catch(netReconcileError){}};'
    'browser.addEventListener(' + BT + 'online' + BT + ',online);'
    'browser.addEventListener(' + BT + 'offline' + BT + ',offline);'
    'browser.addEventListener(' + BT + 'pageshow' + BT + ',netReconcile);'
    'browser.addEventListener(' + BT + 'visibilitychange' + BT + ',netReconcile);'
    'return()=>{browser.removeEventListener(' + BT + 'online' + BT + ',online);'
    'browser.removeEventListener(' + BT + 'offline' + BT + ',offline);'
    'browser.removeEventListener(' + BT + 'pageshow' + BT + ',netReconcile);'
    'browser.removeEventListener(' + BT + 'visibilitychange' + BT + ',netReconcile)}}'
)

COMPACT_PARK_OLD = (
    'emitState(' + BT + 'disconnected' + BT + ');await waitForAbort(retryDelay.signal);'
    'if(this.retryDelay===retryDelay)this.retryDelay=null;'
    'if(!this.isRunning())return;retry=true;continue}'
)
COMPACT_PARK_NEW = (
    'emitState(' + BT + 'disconnected' + BT + ');'
    'await Promise.race([waitForAbort(retryDelay.signal),sleep(15000,retryDelay.signal)]);'
    'if(this.retryDelay===retryDelay)this.retryDelay=null;'
    'if(!this.isRunning())return;'
    'if(!this.networkAvailable&&!retryDelay.signal.aborted)this.immediateRetry=true;'
    'retry=true;continue}'
)

# ── 展开形态锚点（旧 runtime）────────────────────────────────────────────
PRETTY_WBN_OLD = (
    '\t\t\tbrowser.addEventListener("online", online);\n'
    '\t\t\tbrowser.addEventListener("offline", offline);\n'
    '\t\t\treturn () => {\n'
    '\t\t\t\tbrowser.removeEventListener("online", online);\n'
    '\t\t\t\tbrowser.removeEventListener("offline", offline);\n'
    '\t\t\t};\n\t\t}'
)
PRETTY_WBN_NEW = (
    '\t\t\t/* ' + MARKER + ' 误报 offline 后不再有 online 事件：pageshow / 可见时对账。 */\n'
    '\t\t\tconst netReconcile = () => {\n'
    '\t\t\t\ttry {\n'
    '\t\t\t\t\tif (browser.navigator?.onLine === true &&\n'
    '\t\t\t\t\t\t(typeof document === "undefined" || document.visibilityState !== "hidden")) {\n'
    '\t\t\t\t\t\tcontroller.setNetworkAvailable(true);\n\t\t\t\t\t}\n'
    '\t\t\t\t} catch (e) {}\n\t\t\t};\n'
    '\t\t\tbrowser.addEventListener("online", online);\n'
    '\t\t\tbrowser.addEventListener("offline", offline);\n'
    '\t\t\tbrowser.addEventListener("pageshow", netReconcile);\n'
    '\t\t\tbrowser.addEventListener("visibilitychange", netReconcile);\n'
    '\t\t\treturn () => {\n'
    '\t\t\t\tbrowser.removeEventListener("online", online);\n'
    '\t\t\t\tbrowser.removeEventListener("offline", offline);\n'
    '\t\t\t\tbrowser.removeEventListener("pageshow", netReconcile);\n'
    '\t\t\t\tbrowser.removeEventListener("visibilitychange", netReconcile);\n'
    '\t\t\t};\n\t\t}'
)

PRETTY_PARK_OLD = (
    '\t\t\t\t\t\tthis.emitState("disconnected");\n'
    '\t\t\t\t\t\tawait waitForAbort(retryDelay.signal);\n'
    '\t\t\t\t\t\tif (this.retryDelay === retryDelay) this.retryDelay = null;\n'
    '\t\t\t\t\t\tif (!this.isRunning()) return;\n'
    '\t\t\t\t\t\tretry = true;\n\t\t\t\t\t\tcontinue;\n\t\t\t\t\t}'
)
PRETTY_PARK_NEW = (
    '\t\t\t\t\t\tthis.emitState("disconnected");\n'
    '\t\t\t\t\t\t/* ' + MARKER + ' park 加 15s 超时：到点仍离线则探一次。 */\n'
    '\t\t\t\t\t\tawait Promise.race([waitForAbort(retryDelay.signal), sleep(15000, retryDelay.signal)]);\n'
    '\t\t\t\t\t\tif (this.retryDelay === retryDelay) this.retryDelay = null;\n'
    '\t\t\t\t\t\tif (!this.isRunning()) return;\n'
    '\t\t\t\t\t\tif (!this.networkAvailable && !retryDelay.signal.aborted) this.immediateRetry = true;\n'
    '\t\t\t\t\t\tretry = true;\n\t\t\t\t\t\tcontinue;\n\t\t\t\t\t}'
)


def _once(text, anchor, replacement, label):
    hits = text.count(anchor)
    if hits != 1:
        raise SystemExit(
            '错误：%s 锚点命中 %d 次（期望 1）—— 上游形态变了？\n  片段：%r' % (label, hits, anchor[:80])
        )
    return text.replace(anchor, replacement, 1)


def patch_compact(text):
    applied = []
    text = _once(text, COMPACT_WBN_OLD, COMPACT_WBN_NEW, 'compact watchBrowserNetwork')
    applied.append('watch-browser-network(compact)')
    text = _once(text, COMPACT_PARK_OLD, COMPACT_PARK_NEW, 'compact park')
    applied.append('park-timeout(compact)')
    return text, applied


def patch_pretty(text):
    applied = []
    text = _once(text, PRETTY_WBN_OLD, PRETTY_WBN_NEW, 'pretty watchBrowserNetwork')
    applied.append('watch-browser-network(pretty)')
    text = _once(text, PRETTY_PARK_OLD, PRETTY_PARK_NEW, 'pretty park')
    applied.append('park-timeout(pretty)')
    return text, applied


def patch_text(text):
    if MARKER in text:
        return text, ['already-patched']
    if 'pageshow' in text and 'netReconcile' in text:
        return text, ['already-patched']
    compact_hits = text.count(COMPACT_WBN_OLD)
    pretty_hits = text.count(PRETTY_WBN_OLD)
    if compact_hits == 1 and pretty_hits == 0:
        return patch_compact(text)
    if pretty_hits == 1 and compact_hits == 0:
        return patch_pretty(text)
    raise SystemExit(
        '错误：认不出 client.browser.js 的 watchBrowserNetwork 形态'
        '（compact=%d, pretty=%d）。上游变了？先核对真实产物。' % (compact_hits, pretty_hits)
    )


def patch_dir(root):
    target = os.path.join(root, FULL_MEMBER.replace('/', os.sep))
    if not os.path.isfile(target):
        raise SystemExit('错误：找不到 ' + target)
    text = open(target, encoding='utf-8', newline='').read()
    patched, applied = patch_text(text)
    if applied == ['already-patched']:
        print('skip: already patched (%s)' % MARKER)
        return
    open(target, 'w', encoding='utf-8', newline='').write(patched)
    print('%s patched: %s' % (MARKER, ', '.join(applied)))


def patch_zip(zip_path):
    tmp = zip_path + '.netrec-tmp'
    with zipfile.ZipFile(zip_path) as z:
        if FULL_MEMBER not in z.namelist():
            raise SystemExit('错误：zip 里找不到 ' + FULL_MEMBER)
        text = z.read(FULL_MEMBER).decode('utf-8')
        patched, applied = patch_text(text)
        if applied == ['already-patched']:
            print('skip: already patched (%s)' % MARKER)
            return
        with zipfile.ZipFile(tmp, 'w', zipfile.ZIP_DEFLATED) as out:
            for info in z.infolist():
                data = z.read(info.filename)
                if info.filename == FULL_MEMBER:
                    data = patched.encode('utf-8')
                out.writestr(info, data)
    os.replace(tmp, zip_path)
    print('%s patched %s: %s' % (MARKER, os.path.basename(zip_path), ', '.join(applied)))


def main(argv):
    if len(argv) >= 2 and argv[0] == '--zip':
        patch_zip(argv[1])
        return 0
    if argv:
        raise SystemExit('错误：不接受 argv 路径（目录形态只从 DSH_PATCH_TARGET 读）')
    root = os.environ.get('DSH_PATCH_TARGET')
    if not root:
        raise SystemExit('错误：缺 DSH_PATCH_TARGET')
    patch_dir(root)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))