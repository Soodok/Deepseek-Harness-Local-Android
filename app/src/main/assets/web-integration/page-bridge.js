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

    return false;
  }

  // 找出按钮所属的「左侧栏列」：贴左边（left≈0）、占满高度、但不是整屏宽。
  // 收起的图标栏约 125px，展开约 600px 或更宽；会话页可能整个没有侧栏。
  // 只凭「[data-sidebar-collapsed] 属性不在」会误判 —— 那个属性只在
  // 侧栏存在时才被写入。
  function sidebarColumnFor(btn) {
    let node = btn.parentElement;
    for (let i = 0; i < 10 && node; i++) {
      const r = node.getBoundingClientRect();
      if (r.left <= 8 && r.height >= 400 && r.width > 0 && r.width < window.innerWidth - 100) return r;
      node = node.parentElement;
    }
    return null;
  }

  // 折叠按钮只认「长在左侧栏列里」的那一个：header 里也有一个同名按钮，
  // 它挂在主区、属于整屏宽，不能拿来当作「侧栏正展开」的证据。
  function findSidebarToggle() {
    const cands = [];
    const byShortcut = Array.from(document.querySelectorAll("button[aria-keyshortcuts]")).filter(btn => {
      const v = (btn.getAttribute("aria-keyshortcuts") || "").toLowerCase();
      return v.indexOf("b") >= 0 && v.indexOf("alt") >= 0 &&
        (v.indexOf("ctrl") >= 0 || v.indexOf("control") >= 0 || v.indexOf("primary") >= 0);
    }).filter(visible);
    cands.push.apply(cands, byShortcut);
    cands.push.apply(cands, Array.from(document.querySelectorAll("button"))
      .filter(btn => /toggle/i.test(btn.className || "") && visible(btn)));
    for (const btn of cands) {
      const col = sidebarColumnFor(btn);
      if (col) return { btn: btn, col: col };
    }
    return null;
  }

  // 2) 窄屏下展开的侧栏：点 DSH 自己的折叠按钮，而不是合成快捷键。
  //    合成 KeyboardEvent 实测无效（DSH 的快捷键捕获层不认它）；
  //    但那个按钮的 onClick 就是 toggleSidebar() 本身 —— 触发 click
  //    与用户真按走的是同一条 React 路径。点击后必须**回读状态**再答复，
  //    没有真的收起就如实回 false，让原生继续回退历史，绝不吞掉返回键。
  function collapseSidebar(done) {
    const found = findSidebarToggle();
    if (!found) { done(false); return; }              // 这个页面没有侧栏
    if (found.col.width < 150) { done(false); return; }  // 侧栏本来就收着
    try { found.btn.click(); } catch (e) { done(false); return; }
    // getBoundingClientRect 返回的是快照，必须重新量一次：
    // 真的收起（退回图标栏）才算处理，否则如实回 false。
    setTimeout(() => {
      const now = findSidebarToggle();
      done(now !== null && now.col.width < 150);
    }, 250);
  }

  window.addEventListener("message", event => {
    if (event.source !== window) return;
    const data = event.data;
    if (!data || data.__dshBridge !== "dsh-bridge-page" || !data.fromNative) return;
    const message = data.fromNative;
    if (message.type === "inbox") {
      // 分享到 DSH 的文件（Gecko 路径无 MainActivity.deliverInboxFiles，经桥投递）
      try {
        const t = message.text || "";
        const el = document.querySelector('textarea, [contenteditable="true"], input[type="text"]');
        if (el) {
          el.focus();
          if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {
            const start = el.selectionStart ?? el.value.length;
            const end = el.selectionEnd ?? el.value.length;
            const ins = (el.value && start > 0 ? "\n" : "") + t;
            el.setRangeText(ins, start, end, 'end');
            el.dispatchEvent(new Event('input', { bubbles: true }));
          } else {
            document.execCommand('insertText', false, t);
          }
        }
      } catch (e) {}
      return;
    }
    if (message.type !== "back") return;
    const reply = handled => post({ type: "back", id: message.id, handled: handled });

    let dialogHandled = false;
    try { dialogHandled = pageBack(); } catch (e) { dialogHandled = false; }
    if (dialogHandled) { reply(true); return; }
    // 窄屏（手机/竖屏平板）：展开的侧栏先收起。
    if (window.innerWidth < 1024) collapseSidebar(reply);
    else reply(false);
  });
})();