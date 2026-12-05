/*
 * 自带内核（Gecko）下的原生桥。
 *
 * WebView 里这四件事靠 addJavascriptInterface 同步返回结果；Gecko 没有这个 API，
 * 官方替代是 WebExtension + 原生 Port（异步）。这里保留**同名同签名**的全局对象，
 * 让页面侧代码一行都不用改 —— 代价是返回值只能是乐观预估：
 *
 *   saveBase64 → 立刻返回 ""（空串＝已受理）。真实失败由原生侧弹 Toast 告知用户。
 *   copyText   → 立刻返回 true。
 *   open/share → 立刻返回 true；失败时页面原本的「回落下载」分支不会再触发
 *                —— 这是语义差异，若插件依赖 false 降级需改成回调式。
 *   setState   → 纯上报，无返回值，行为完全一致。
 *
 * ⚠️ 内容脚本不能直接 connectNative（那是扩展页面的 API），
 *    消息统一经 runtime.sendMessage 交给 background.js 转发。
 */
(() => {
  if (window.__dshBridgeInstalled) return;
  window.__dshBridgeInstalled = true;

  // 直接连原生（与 DSHA 的 low 变体同一写法）：
  // 先试 content 直连，失败再退回 background 转发。
  let nativePort = null;
  try {
    nativePort = browser.runtime.connectNative('dsh');
    nativePort.onMessage.addListener(() => {});
  } catch (e) {
    nativePort = null;
  }

  function post(message) {
    if (nativePort) {
      try { nativePort.postMessage(message); return; } catch (e) { /* 落到下面 */ }
    }
    try {
      browser.runtime.sendMessage(message);
    } catch (e) {
      // 扩展没生效（页面被其它宿主打开）时静默降级：桥存在但什么也不做
    }
  }

  // 注入探针：content script 真跑起来的话标题会多一个前缀，
  // 宿主侧靠 onTitleChange 就能判「注入成功/未注入」，不依赖任何日志通道。
  setTimeout(() => {
    try { document.title = 'BRIDGE-OK · ' + document.title; } catch (e) {}
    // 再验一层：后台页是否活着（收到 pong 就把标题换成 BG-OK）。
    try {
      browser.runtime.sendMessage('ping').then(
        () => { document.title = 'BG-OK · ' + document.title; },
        () => { document.title = 'BG-DEAD · ' + document.title; },
      );
    } catch (e) {
      try { document.title = 'BG-THROW · ' + document.title; } catch (_) {}
    }
  }, 2500);

  window.DshAndroidDownloader = window.DshAndroidDownloader || {
    saveBase64: function (mimeType, base64, fileName) {
      post({ type: 'download', mime: mimeType || '', data: base64 || '', name: fileName || '' });
      return '';
    },
  };

  window.DshAndroidClipboard = window.DshAndroidClipboard || {
    copyText: function (text) {
      post({ type: 'copy', text: text == null ? '' : String(text) });
      return true;
    },
  };

  window.DshAndroidOpen = window.DshAndroidOpen || {
    open: function (absolutePath, mime) {
      post({ type: 'open', path: absolutePath || '', mime: mime || '', action: 'open' });
      return true;
    },
    share: function (absolutePath, mime) {
      post({ type: 'open', path: absolutePath || '', mime: mime || '', action: 'share' });
      return true;
    },
  };

  window.DshAndroidBack = window.DshAndroidBack || {
    setState: function (payload) {
      post({ type: 'backState', payload: payload == null ? '' : String(payload) });
    },
  };

  console.log('[DSH-BRIDGE] content script installed, url=' + location.href);

  // 自检：确认四处桥都挂上、且消息真能到原生（GeckoSession 143 没有 evaluateJS，
  // 宿主侧读不到页面全局，只能由页面自己上报）。
  post({
    type: 'hello',
    hasDownloader: typeof window.DshAndroidDownloader?.saveBase64 === 'function',
    hasClipboard: typeof window.DshAndroidClipboard?.copyText === 'function',
    hasOpen: typeof window.DshAndroidOpen?.open === 'function',
    hasBack: typeof window.DshAndroidBack?.setState === 'function',
    url: location.href,
  });
  try { window.DshAndroidClipboard.copyText('dsh-bridge-probe'); } catch (e) {}
})();
