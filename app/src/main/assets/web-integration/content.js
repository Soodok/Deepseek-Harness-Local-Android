/*
 * 自带内核（Gecko）下的原生桥 —— 内容脚本侧。
 *
 * 职责分两层，缺一层桥就「装上了但用不了」：
 *  1. 把 page-bridge.js 注入**页面世界**，让页面的 window 上真的出现
 *     DshAndroidDownloader / Clipboard / Open / Back（WebView 里这些对象
 *     是 addJavascriptInterface 直接挂上去的，Gecko 没有等价 API）。
 *  2. 收到页面用 postMessage 发来的调用，转进原生 Port。
 *
 * 注意：内容脚本自己不能 connectNative 之外的 window 共享 —— 它与页面是两个
 * 作用域，只能靠 DOM 事件（postMessage）通信。
 */
(() => {
  if (window.__dshBridgeInstalled) return;
  window.__dshBridgeInstalled = true;

  let nativePort = null;
  try {
    nativePort = browser.runtime.connectNative("dsh");
    // 原生 → 页面：目前只有一种消息（返回键先问页面要不要自己吃掉）。
    nativePort.onMessage.addListener(message => {
      if (!message) return;
      if (message.type !== "back" && message.type !== "inbox") return;
      window.postMessage({ __dshBridge: "dsh-bridge-page", fromNative: message }, "*");
    });
  } catch (e) {
    nativePort = null;
  }

  function postToNative(message) {
    if (nativePort) {
      try { nativePort.postMessage(message); return; } catch (e) { /* 落到下面 */ }
    }
    try { browser.runtime.sendMessage(message); } catch (e) { /* 静默降级 */ }
  }

  // 把页面世界的桥注入进去。CSP 若拦下 moz-extension 脚本，这里会失败 ——
  // 宿主侧读不到页面全局，所以用标题上的标记来判（见下面的 STEP 探针）。
  function injectPageBridge() {
    const target = document.head || document.documentElement;
    if (!target) return false;
    const script = document.createElement("script");
    script.src = browser.runtime.getURL("page-bridge.js");
    script.onload = () => script.remove();
    target.appendChild(script);
    return true;
  }

  if (!injectPageBridge()) {
    // document_start 时 <head> 可能还没建出来：等根元素出现再注入。
    const observer = new MutationObserver(() => {
      if (injectPageBridge()) observer.disconnect();
    });
    observer.observe(document, { childList: true, subtree: true });
  }

  // 页面 → 内容脚本 → 原生。
  window.addEventListener("message", event => {
    if (event.source !== window) return;
    const data = event.data;
    if (!data || data.__dshBridge !== "dsh-bridge-page") return;
    // 页面 → 原生。back 答复也走这条，原生按 id 对上原来那一次请求。
    if (data.message) postToNative(data.message);
  });

  // 自检：报「内容脚本已活」以及「页面世界是否真的拿到了四个对象」。
  // 后者要等注入脚本执行完才能看，所以延迟一拍再发。
  setTimeout(() => {
    // 只报「内容脚本活着」。页面世界那一层由 page-bridge.js 自己发 pageReady 证明 ——
    // 曾经在这里报 hasDownloader，而隔离作用域必然读到 false，日志里就成了
    // 「bridge ready: downloader=false」这种自相矛盾的假信号。
    postToNative({ type: "hello", contentScript: true, url: location.href });
  }, 0);
})();