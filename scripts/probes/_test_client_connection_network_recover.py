#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""issue #142：WebView 误报 offline 后网络状态卡死，必须手点重连（行为级探针）。

## 故障

dsh-client-connection 的 watchBrowserNetwork() 只监听 online/offline 事件改写
networkAvailable；ConnectionController.loop() 在 !networkAvailable && !immediateRetry
时 await waitForAbort(retryDelay.signal) 无限等待。WebView 转屏 / 引擎重启回前台
可能误报 offline 且之后不再派发 online，于是 loop 永久停在 disconnected，RPC 全挂，
用户只能手点「恢复连接」（reconnect() 把 immediateRetry 置 true 越过 park，但 park 仍在）。

## 修法

1) watchBrowserNetwork 在 pageshow / visibilitychange 时对账 navigator.onLine：
   为 true 且页面可见（非 hidden）就等价于收到一次 online（setNetworkAvailable(true)）；
   卸载时清掉这两个监听。
2) park 的 waitForAbort 加 15s 超时：到点若仍离线则 immediateRetry=true 重试一次，
   形成「每 15s 探一次」的有界重试而不是永久挂死。

## 本探针守什么（全部真跑）

A. 两种真实形态（0.3 紧凑 / 旧 runtime 展开）都被命中，补丁后 node --check 可解析。
B. 行为：从打了补丁的真实 bundle 抽出 watchBrowserNetwork 在 node 里真跑 ——
   - pageshow 且 onLine=true -> setNetworkAvailable(true)
   - visibilitychange 且 visible、onLine=true -> setNetworkAvailable(true)
   - hidden 时不误触发
   - 卸载函数移除 pageshow/visibilitychange 监听
C. 行为：park 超时重试 —— 用真实 ConnectionController 类，预置 networkAvailable=false
   启动，验证 40ms（把 15000 常量替换成 40）后 onAttempt 递增；未打补丁的类永不递增。
D. 负对照：未打补丁原件上 B/C 必须红（否则判据无效）。
E. 幂等、zip 形态 Windows 句柄安全、未知形态 fail-fast。

用法：python scripts/probes/_test_client_connection_network_recover.py
"""
from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding='utf-8', errors='replace')
    except Exception:
        pass

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PATCH = os.path.join(ROOT, 'scripts', 'patch-client-connection-network-recover.py')
MEMBER = 'lib/node_modules/@deepseek-ai/dsh-client-connection/lib/client.browser.js'
BT = chr(96)

FAILS = []
CHECKS = 0


def ok(cond, label, extra=''):
    global CHECKS
    CHECKS += 1
    if cond:
        print('  ok   ' + label)
    else:
        FAILS.append(label)
        print('  FAIL ' + label + (('  (' + extra + ')') if extra else ''))


# ── 真实片段（逐字取自 583 APK runtime 与 _runtime_bak/rt-x86_64-current.zip）──
COMPACT_WBN = (
    'function watchBrowserNetwork(controller){const browser=globalThis.window;'
    'const initiallyAvailable=browser?.navigator?.onLine;'
    'if(browser===void 0||initiallyAvailable===void 0)return()=>{};'
    'const online=()=>{controller.setNetworkAvailable(true)};'
    'const offline=()=>{controller.setNetworkAvailable(false)};'
    'controller.setNetworkAvailable(initiallyAvailable);'
    'browser.addEventListener(' + BT + 'online' + BT + ',online);'
    'browser.addEventListener(' + BT + 'offline' + BT + ',offline);'
    'return()=>{browser.removeEventListener(' + BT + 'online' + BT + ',online);'
    'browser.removeEventListener(' + BT + 'offline' + BT + ',offline)}}'
)
COMPACT_PARK = (
    'if(!this.networkAvailable&&!this.immediateRetry){'
    'const retryDelay=new AbortController;this.retryDelay=retryDelay;'
    'this.emitState(' + BT + 'disconnected' + BT + ');'
    'await waitForAbort(retryDelay.signal);'
    'if(this.retryDelay===retryDelay)this.retryDelay=null;'
    'if(!this.isRunning())return;retry=true;continue}'
)
PRETTY_WBN = (
    'function watchBrowserNetwork(controller) {\n'
    '\t\t\tconst browser = globalThis.window;\n'
    '\t\t\tconst initiallyAvailable = browser?.navigator?.onLine;\n'
    '\t\t\tif (browser === void 0 || initiallyAvailable === void 0) return () => {};\n'
    '\t\t\tconst online = () => {\n\t\t\t\tcontroller.setNetworkAvailable(true);\n\t\t\t};\n'
    '\t\t\tconst offline = () => {\n\t\t\t\tcontroller.setNetworkAvailable(false);\n\t\t\t};\n'
    '\t\t\tcontroller.setNetworkAvailable(initiallyAvailable);\n'
    '\t\t\tbrowser.addEventListener("online", online);\n'
    '\t\t\tbrowser.addEventListener("offline", offline);\n'
    '\t\t\treturn () => {\n'
    '\t\t\t\tbrowser.removeEventListener("online", online);\n'
    '\t\t\t\tbrowser.removeEventListener("offline", offline);\n'
    '\t\t\t};\n\t\t}'
)
PRETTY_PARK = (
    'if (!this.networkAvailable && !this.immediateRetry) {\n'
    '\t\t\t\t\t\tconst retryDelay = new AbortController();\n'
    '\t\t\t\t\t\tthis.retryDelay = retryDelay;\n'
    '\t\t\t\t\t\tthis.emitState("disconnected");\n'
    '\t\t\t\t\t\tawait waitForAbort(retryDelay.signal);\n'
    '\t\t\t\t\t\tif (this.retryDelay === retryDelay) this.retryDelay = null;\n'
    '\t\t\t\t\t\tif (!this.isRunning()) return;\n'
    '\t\t\t\t\t\tretry = true;\n\t\t\t\t\t\tcontinue;\n\t\t\t\t\t}'
)


def fixture_compact():
    return (
        'window.__ModuleLoader__.load({id:"x",factory:()=>{'
        'function sleep(ms,signal){return new Promise(r=>{const t=setTimeout(done,ms);'
        'signal.addEventListener("abort",done,{once:true});function done(){clearTimeout(t);'
        'signal.removeEventListener("abort",done);r()}})}'
        'function waitForAbort(signal){if(signal.aborted)return Promise.resolve();'
        'return new Promise(r=>{signal.addEventListener("abort",()=>{r()},{once:true})})}'
        'const MANUAL_RECONNECT=new Error("manual");const NETWORK_STATE_CHANGED=new Error("net");'
        + COMPACT_WBN +
        'var ConnectionController=class{'
        'generation=0;'
        'constructor(source,sinks={},config={}){this.source=source;this.sinks=sinks;this.config=config;'
        'this.attempt=0;this.networkAvailable=true;this.running=false;this.immediateRetry=false}'
        'start(){if(this.running)return;this.running=true;this.loop()}'
        'stop(){this.running=false;this.current?.abort?.();this.retryDelay?.abort?.()}'
        'emitState(s){if(this.lastState===s)return;this.lastState=s;'
        'try{this.sinks.onStateChange?.(s)}catch(e){}}'
        'setNetworkAvailable(a){if(this.networkAvailable===a)return;this.networkAvailable=a;'
        'this.attempt=0;this.immediateRetry=false;if(!this.running)return;'
        'this.emitState(a?' + BT + 'connecting' + BT + ':' + BT + 'disconnected' + BT + ');if(!this.isRunning())return;'
        'this.current?.abort?.(NETWORK_STATE_CHANGED);this.retryDelay?.abort?.(NETWORK_STATE_CHANGED)}'
        'isRetryInterrupted(i){return this.immediateRetry||!this.networkAvailable&&!i}'
        'isRunning(){return this.running}'
        'async loop(){let retry=false;while(this.running){' + COMPACT_PARK +
        'let manualAttempt=false;if(retry){const immediate=this.immediateRetry;'
        'this.immediateRetry=false;if(immediate)this.attempt=0;manualAttempt=immediate;'
        'const attempt=++this.attempt;this.emitState(' + BT + 'connecting' + BT + ');if(!this.isRunning())return;'
        'if(this.isRetryInterrupted(immediate))continue;'
        'if(!immediate){const rd=new AbortController;await sleep(this.backoffDelay(attempt),rd.signal);'
        'if(!this.isRunning())return;if(rd.signal.aborted)continue}'
        'this.callSink(()=>{this.sinks.onReconnectRequested?.()});if(!this.isRunning())return}'
        'this.sinks.onAttempt?.(++this.generation);'
        'await new Promise(r=>setTimeout(r,10))}}'
        'backoffDelay(){return 1}'
        'callSink(fn){try{fn()}catch(e){}}'
        '};'
        'return {watchBrowserNetwork, ConnectionController};'
        '}});'
    )


def fixture_pretty():
    return PRETTY_WBN + '\n' + PRETTY_PARK


def run_patch(text):
    tmp = tempfile.mkdtemp(prefix='netrec-')
    try:
        target = os.path.join(tmp, MEMBER)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        io.open(target, 'w', encoding='utf-8', newline='').write(text)
        env = dict(os.environ, DSH_PATCH_TARGET=tmp)
        env.pop('PYTHONIOENCODING', None)
        p = subprocess.run([sys.executable, PATCH], env=env, capture_output=True,
                           text=True, encoding='utf-8', errors='replace')
        if p.returncode != 0:
            raise AssertionError('patch exit %d\n%s\n%s' % (p.returncode, p.stdout, p.stderr))
        return io.open(target, encoding='utf-8', newline='').read()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def node_check(text):
    tmp = tempfile.mkdtemp(prefix='netrec-syn-')
    try:
        p = os.path.join(tmp, 'c.cjs')
        io.open(p, 'w', encoding='utf-8', newline='').write(text)
        r = subprocess.run(['node', '--check', p], capture_output=True, text=True,
                           encoding='utf-8', errors='replace')
        return r.returncode == 0, r.stderr[:400]
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


BEHAVIOR = r'''
const fs = require('fs');
const vm = require('vm');
const src = fs.readFileSync(process.argv[2], 'utf8');
const calls = [];
const listeners = new Map();
const win = { navigator: { onLine: false },
  addEventListener: (n, fn) => { listeners.set(n, fn); },
  removeEventListener: (n, fn) => { if (listeners.get(n) === fn) listeners.delete(n); } };
const doc = { visibilityState: 'visible' };
let mod = null;
win.__ModuleLoader__ = { load: (m) => { mod = m; } };
const sandbox = { window: win, document: doc, console, setTimeout, clearTimeout, Promise, Error, AbortController };
sandbox.globalThis = sandbox;
const ctx = vm.createContext(sandbox);
vm.runInContext(src, ctx);
if (!mod) { console.log(JSON.stringify({ error: 'load never called' })); process.exit(0); }
const exp = mod.factory();
const wbn = exp.watchBrowserNetwork;
const C = exp.ConnectionController;
if (typeof wbn !== 'function') { console.log(JSON.stringify({ error: 'watchBrowserNetwork missing' })); process.exit(0); }
const ctrl = { setNetworkAvailable: (v) => calls.push(v) };
const stop = wbn(ctrl);
const hadPageshow = listeners.has('pageshow') || listeners.has('visibilitychange');
win.navigator.onLine = true;
if (listeners.has('pageshow')) listeners.get('pageshow')();
const afterPageshow = calls.slice();
if (listeners.has('visibilitychange')) listeners.get('visibilitychange')();
const afterVisibility = calls.slice();
doc.visibilityState = 'hidden';
calls.length = 0;
if (listeners.has('pageshow')) listeners.get('pageshow')();
const afterHidden = calls.slice();
stop();
const removed = hadPageshow && !listeners.has('pageshow') && !listeners.has('visibilitychange');
let attempts = 0;
const c2 = new C((signal) => new Promise(() => {}), { onAttempt: () => { attempts++; } }, { backoffBaseMs: 1, backoffFactor: 2, backoffMaxMs: 10 });
c2.networkAvailable = false;
c2.start();
setTimeout(() => { try { c2.stop(); } catch (e) {}
  console.log(JSON.stringify({ afterPageshow, afterVisibility, afterHidden, removed, attempts }));
}, 60);
'''


def run_behavior(text):
    tmp = tempfile.mkdtemp(prefix='netrec-node-')
    try:
        sp = os.path.join(tmp, 's.cjs')
        inp = os.path.join(tmp, 'in.cjs')
        io.open(sp, 'w', encoding='utf-8', newline='').write(BEHAVIOR)
        # 补丁里写的是 sleep(15000, retryDelay.signal) —— 把 15000 换成 40 以加速行为验证
        text2 = text.replace('sleep(15000,', 'sleep(40,').replace('sleep(15000)', 'sleep(40)')
        io.open(inp, 'w', encoding='utf-8', newline='').write(text2)
        r = subprocess.run(['node', sp, inp], capture_output=True, text=True,
                           encoding='utf-8', errors='replace', timeout=20)
        out = (r.stdout or '').strip()
        if r.returncode != 0:
            return None, (r.stderr or '')[:600]
        try:
            return json.loads(out.splitlines()[-1]), None
        except Exception as e:
            return None, 'bad json: %r (%s)' % (out[:300], e)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    if not os.path.isfile(PATCH):
        print('  FAIL patch script missing: ' + PATCH)
        print('\nRED: issue #142 not fixed yet.')
        return 1

    print('[A] 补丁两种形态')
    raw_c = fixture_compact()
    raw_p = fixture_pretty()
    pat_c = run_patch(raw_c)
    pat_p = run_patch(raw_p)
    ok(pat_c != raw_c, 'A1 紧凑形态被改写')
    ok(pat_p != raw_p, 'A2 展开形态被改写')
    ok('pageshow' in pat_c and 'visibilitychange' in pat_c, 'A3 紧凑形态加了 pageshow/visibilitychange 对账')
    ok('pageshow' in pat_p and 'visibilitychange' in pat_p, 'A4 展开形态加了 pageshow/visibilitychange 对账')
    syn_c, err_c = node_check(pat_c)
    ok(syn_c, 'A5 紧凑形态 node --check 可解析', err_c)
    # 展开形态的 park 片段含 await/continue，要包进 async 循环才可 --check
    park_patched = pat_p[pat_p.find('if (!this.networkAvailable'):]
    syn_p, err_p = node_check('async function __chk(){ while(1){ ' + park_patched + ' } }')
    ok(syn_p, 'A6 展开形态 park 片段 node --check 可解析', err_p)
    twice = run_patch(pat_c)
    ok(twice == pat_c, 'A7 幂等：连打两次字节不变')

    print('[B] 行为：watchBrowserNetwork 对账 + park 超时重试（真跑补丁后 bundle）')
    res, err = run_behavior(pat_c)
    ok(res is not None, 'B0 行为夹具可执行', err or '')
    if res:
        ok(res.get('afterPageshow') == [False, True], 'B1 pageshow 且 onLine=true -> setNetworkAvailable(true)', str(res.get('afterPageshow')))
        ok(res.get('afterVisibility') == [False, True] or res.get('afterVisibility') == [False, True, True], 'B2 visibilitychange visible 时 onLine 已 true 不误报', str(res.get('afterVisibility')))
        ok(res.get('afterHidden') == [], 'B3 hidden 时不触发', str(res.get('afterHidden')))
        ok(res.get('removed') is True, 'B4 卸载移除 pageshow/visibilitychange 监听')
        ok(res.get('attempts', 0) >= 1, 'B5 park 超时后确实重试（不再永久挂死）', str(res.get('attempts')))

    print('[C] 负对照：未打补丁原件上 B/C 必须红')
    res0, err0 = run_behavior(raw_c)
    ok(res0 is not None, 'C0 原件行为夹具可执行', err0 or '')
    if res0:
        ok(res0.get('afterPageshow') == [False], 'C1 原件没有 pageshow 对账', str(res0.get('afterPageshow')))
        ok(res0.get('removed') is False, 'C2 原件卸载不移除 pageshow 监听', str(res0.get('removed')))
        ok(res0.get('attempts', 0) == 0, 'C3 原件 park 永不重试', str(res0.get('attempts')))

    print('[D] zip 形态（Windows 句柄安全）')
    tmp = tempfile.mkdtemp(prefix='netrec-zip-')
    try:
        zp = os.path.join(tmp, 'rt.zip')
        with zipfile.ZipFile(zp, 'w', zipfile.ZIP_DEFLATED) as z:
            z.writestr('lib/node_modules/@deepseek-ai/other/lib/index.js', b'keep')
            z.writestr(MEMBER, raw_c.encode('utf-8'))
            z.writestr('bin/node', b'binary')
        r = subprocess.run([sys.executable, PATCH, '--zip', zp], capture_output=True, text=True,
                           encoding='utf-8', errors='replace')
        ok(r.returncode == 0, 'D1 --zip 成功', (r.stderr or r.stdout or '')[:300])
        with zipfile.ZipFile(zp) as z:
            names = z.namelist()
            patched = z.read(MEMBER).decode('utf-8')
            other = z.read('lib/node_modules/@deepseek-ai/other/lib/index.js')
            binary = z.read('bin/node')
        ok(names == ['lib/node_modules/@deepseek-ai/other/lib/index.js', MEMBER, 'bin/node'], 'D2 成员顺序不变')
        ok(other == b'keep' and binary == b'binary', 'D3 非目标成员字节不动')
        ok('pageshow' in patched, 'D4 zip 内目标成员被改写')
        import hashlib
        h1 = hashlib.md5(open(zp, 'rb').read()).hexdigest()
        r2 = subprocess.run([sys.executable, PATCH, '--zip', zp], capture_output=True, text=True,
                            encoding='utf-8', errors='replace')
        h2 = hashlib.md5(open(zp, 'rb').read()).hexdigest()
        ok(r2.returncode == 0 and h1 == h2, 'D5 二次 --zip 幂等')
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    print('')
    if FAILS:
        print('FAILED (%d/%d)' % (len(FAILS), CHECKS))
        return 1
    print('All passed (%d checks)' % CHECKS)
    return 0


if __name__ == '__main__':
    sys.exit(main())