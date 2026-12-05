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
})();