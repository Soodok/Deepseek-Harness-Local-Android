/*
 * 页面世界里的四个桥对象（由 content.js 注入）。
 *
 * 为什么必须单独一个文件：WebExtension 的内容脚本跑在**隔离作用域**，
 * 它写的 window.xxx 页面自己的脚本看不见 —— 桥「装上了」但页面用不到。
 * WebView 的 addJavascriptInterface 是直接挂到页面 window 上的，所以标准包
 * 从没暴露过这个问题；换 Gecko 之后必须显式往页面世界注入一次。
 *
 * 与内容脚本之间走 window.postMessage（DSHA 的 blob.js 用的是同一手法，
 * 只是它还额外传了一个 MessagePort 用来做逐块确认）。
 */
(() => {
  if (window.__dshPageBridgeInstalled) return;
  window.__dshPageBridgeInstalled = true;

  const CHANNEL = "dsh-bridge-page";
  function post(message) {
    window.postMessage({ __dshBridge: CHANNEL, message: message }, "*");
  }

  // 与 WebView 版同名同签名。返回值只能是乐观预估：真实结果由原生侧反馈。
  window.DshAndroidDownloader = {
    saveBase64: function (mimeType, base64, fileName) {
      post({ type: "download", mime: mimeType || "", data: base64 || "", name: fileName || "" });
      return "";
    },
  };

  window.DshAndroidClipboard = {
    copyText: function (text) {
      post({ type: "copy", text: text == null ? "" : String(text) });
      return true;
    },
  };

  window.DshAndroidOpen = {
    open: function (absolutePath, mime) {
      post({ type: "open", path: absolutePath || "", mime: mime || "", action: "open" });
      return true;
    },
    share: function (absolutePath, mime) {
      post({ type: "open", path: absolutePath || "", mime: mime || "", action: "share" });
      return true;
    },
  };

  window.DshAndroidBack = {
    setState: function (payload) {
      post({ type: "backState", payload: payload == null ? "" : String(payload) });
    },
  };

  // 上报「页面世界注入成功」。这是唯一能证明桥对页面可用的信号 ——
  // 内容脚本自己看不到页面全局（隔离作用域），只能由页面世界自报。
  post({ type: "pageReady", url: location.href });

  // 原生 → 页面：返回键先问「页面自己有没有开着浮层」。
  // 只处理网页已展示的最上层对话框/菜单；普通历史回退交给原生。
  // 页面不做任何 DOM 删除 —— React 持有的节点不能硬拔。
  function visible(el) {
    return el && el.getClientRects().length && getComputedStyle(el).visibility !== "hidden";
  }

  function sendEscape(target) {
    (target || document.activeElement || document.body).dispatchEvent(
      new KeyboardEvent("keydown", { key: "Escape", code: "Escape", bubbles: true, cancelable: true })
    );
  }

  function pageBack() {
    // 1) 页面自己开的对话框 / 菜单：送 Escape，让组件自己关。
    const layers = Array.from(document.querySelectorAll(
      '[role="dialog"], [aria-modal="true"], [role="menu"], [data-trigger-menu], dialog[open]'
    )).filter(visible);
    const top = layers[layers.length - 1];
    if (top) {
      const focus = document.activeElement;
      sendEscape(top.contains(focus) ? focus : top);
      return true;
    }

    // ★侧栏不在这里处理 —— 这里曾经有一条「窄屏展开时发合成 Ctrl+Alt+B」
    //   的分支，实测是假的：探针报 expandedBefore=false、expandedAfter=false，
    //   合成 keydown 没能折叠侧栏。它返回 true 只会把返回键吞掉、什么也不发生，
    //   比不处理更糟。真机结论是：展开侧栏后按返回键，App 直接退出。
    //   要修这一条得先弄清 DSH 快捷键为何不认合成事件（isTrusted 过滤？
    //   还是 recorder 需要真实手势），那是独立的一轮工作。
    return false;
  }

  window.addEventListener("message", event => {
    if (event.source !== window) return;
    const data = event.data;
    if (!data || data.__dshBridge !== "dsh-bridge-page" || !data.fromNative) return;
    const message = data.fromNative;
    if (message.type !== "back") return;
    let handled = false;
    try { handled = pageBack(); } catch (e) { handled = false; }
    // 必须答复：原生在等这个结果才决定回退历史还是停住。
    post({ type: "back", id: message.id, handled: handled });
  });
})();
