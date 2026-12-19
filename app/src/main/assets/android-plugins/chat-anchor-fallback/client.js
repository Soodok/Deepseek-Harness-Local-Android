/**
 * [dsh-android] 锚定浮层的定位兜底（issue #119）。
 *
 * ## 现场
 *
 * Android 上每条消息操作行最后那个「用量」图标点了没反应：能点（无障碍树
 * clickable=true、ACTION_CLICK 返回 ok），但屏幕上什么都不出现。桌面版同一个
 * 按钮正常弹出「本轮用量」小卡片，所以是**平台特定**。
 *
 * ## 根因
 *
 * 引擎 0.2.2-rc.3 把浮层定位从「JS 量测 + 内联坐标」改成了**纯 CSS 锚点定位**：
 *
 *   · trigger 外层 span 带 `style="anchor-name: --dsh-stat-xxx"`；
 *   · 面板带 `style="position-anchor: --dsh-stat-xxx"`；
 *   · CSS 里写 `top:max(12px, var(--dsh-frame-overlay-top,12px));`
 *     `bottom:max(12px, calc(anchor(top) + 8px));` `left:max(12px, anchor(left));`
 *     `position-area:none;` `position-try-fallbacks:...`。
 *   （源码依据：@deepseek-ai/dsh-client-ui-chat 的 stat-dialog.module.css +
 *    `useStatDialog()`，见 rc.3 的 client.js。）
 *
 * **CSS anchor positioning 是 Chrome 125+ 才有的功能**。Android 的 WebView 普遍
 * 落后：issue #107 那位用户的 `com.huawei.webview` 是 **114.0.5.302**，不少机型
 * 更低。老内核里 `anchor()` / `position-area` / `position-try-fallbacks` /
 * `position-anchor` 全部无效 —— 面板拿不到任何**相对 trigger** 的坐标，只剩
 * 一条 `position:fixed`，于是它要么贴在视口角落、要么被祖先的层叠/裁剪吃掉，
 * 用户看到的就是「点了没反应」。rc.1 用的是 JS 量测（`useAnchoredPosition`），
 * 所以这是一处**升级带来的老内核回归**。
 *
 * ## 为什么修在这里，而不是改上游前端
 *
 * 上游 bundle 由引擎版本决定，改它下次升级必被覆盖；而且这是**老内核兼容**
 * 问题，正确做法是能力检测后补兜底，而不是改掉新内核的行为。
 *
 * 所以这个插件只在 `CSS.supports('position-anchor: --x') === false` 时启用：
 * 监听 body 新增的锚定浮层，用 trigger 的 `getBoundingClientRect()` 算一个
 * 视口内、贴着 trigger 的坐标，写进**内联 !important**（内联 !important 在
 * 层叠里高于任何作者样式表的 !important，因此也能压过 mobile-layout 插件
 * 给「统计胶囊详情」写的固定定位规则 —— 那套规则按文本关键词匹配，
 * 会把每轮用量面板一起命中）。现代窄屏用视口固定的统计面板，避免 CSS 锚点跟随消息滚走。
 *
 * ## 判据
 *
 *   · 识别浮层：body 直属、`[role="dialog"]`、非 `aria-modal="true"`（模态框
 *     自己居中，不靠锚点）；且此刻存在 `[aria-haspopup="dialog"][aria-expanded="true"]`
 *     的 trigger。没有 trigger 就不动 —— 宁可不动，也不要乱摆别人的浮层。
 *   · 位置：优先放在 trigger **上方**（消息在页面底部，上方空间大），放不下
 *     就放下方；水平跟着 trigger 左缘，越界就往里收；宽高都夹在视口内。
 *   · 生命周期：浮层出现即摆一次，开着期间滚动/resize 重摆；trigger 收起
 *     （aria-expanded 变 false）或浮层移除时停止。
 *
 * @module dsh-android-chat-anchor-fallback
 */

window.__ModuleLoader__.load({
  id: "dsh-android-chat-anchor-fallback",
  factory: (require) => {
    var module = { exports: {} };
    var exports = module.exports;

    /** 只用 DOM，不依赖引擎服务；空数组也必须显式声明（cordis 契约）。 */
    var inject = [];

    var name = "dsh-android-chat-anchor-fallback";

    /** 视口边距，与上游 PANEL_MARGIN 一致。 */
    var MARGIN = 12;

    /** 浮层与 trigger 之间的间距，与上游 PANEL_GAP 一致。 */
    var GAP = 8;

    /** 兜底浮层的层叠高度：高于上游 1100，低于 toast 的极端值。 */
    var Z_INDEX = 1200;

    /** 我们摆过的浮层标记，便于诊断与去重。 */
    var MARK = "data-dsh-anchor-fallback";

    /**
     * 当前内核支不支持 CSS 锚点定位。
     *
     * 判据就是那条**实际被用到的**属性：`position-anchor`。只探 `anchor()`
     * 之类的函数没有意义 —— 真正决定上游那套 CSS 能否解析的就是它。
     *
     * @returns {boolean} true = 新内核，上游自己摆得对，本插件不介入。
     */
    function supportsAnchor() {
      try {
        return typeof CSS !== "undefined" && typeof CSS.supports === "function" &&
          CSS.supports("position-anchor: --x");
      } catch (e) {
        return false;
      }
    }

    /**
     * 找到当前展开中的「锚定浮层 trigger」。
     *
     * 只认 `aria-haspopup="dialog"` + `aria-expanded="true"` 这一对：菜单类
     * 按钮（aria-haspopup=menu）与按钮自己的展开态不属于这一族，动了会错位。
     *
     * @returns {Element|null} 展开中的 trigger；没有则 null。
     */
    function openTrigger() {
      var list = document.querySelectorAll('[aria-haspopup="dialog"][aria-expanded="true"]');
      return list.length === 0 ? null : list[list.length - 1];
    }

    /**
     * 判断一个刚出现的节点是不是我们要接管的锚定浮层。
     *
     * @param {Node} node 新插入 body 的节点。
     * @returns {boolean} true = 需要兜底定位。
     */
    function isCandidate(node) {
      if (!node || node.nodeType !== 1) return false;
      if (!node.getAttribute || node.getAttribute("role") !== "dialog") return false;
      // 模态框自己居中（上游用 flex 定位），不依赖锚点，别动它。
      if (node.getAttribute("aria-modal") === "true") return false;
      return true;
    }

    /**
     * 把浮层摆到 trigger 旁边，写内联 !important。
     *
     * @param {Element} panel 浮层节点。
     * @param {Element} trigger 展开中的 trigger。
     */
    function place(panel, trigger) {
      var rect = trigger.getBoundingClientRect();
      var vw = window.innerWidth || document.documentElement.clientWidth || 0;
      var vh = window.innerHeight || document.documentElement.clientHeight || 0;
      if (!(vw > 0 && vh > 0)) return;

      // 宽度先定下来再量高度：max-content 在老内核上宽度会飘，量出来的高度不可信。
      var width = Math.max(0, Math.min(440, vw - MARGIN * 2));
      var style = panel.style;
      style.setProperty("position", "fixed", "important");
      style.setProperty("right", "auto", "important");
      style.setProperty("bottom", "auto", "important");
      style.setProperty("margin", "0", "important");
      style.setProperty("box-sizing", "border-box", "important");
      style.setProperty("width", width + "px", "important");
      style.setProperty("max-width", (vw - MARGIN * 2) + "px", "important");
      style.setProperty("max-height", (vh - MARGIN * 2) + "px", "important");
      style.setProperty("z-index", String(Z_INDEX), "important");

      var height = panel.offsetHeight || 0;
      var spaceAbove = rect.top - GAP - MARGIN;
      var spaceBelow = vh - rect.bottom - GAP - MARGIN;

      var top;
      if (height <= spaceAbove || spaceAbove >= spaceBelow) {
        // 上方放得下（或上方空间更大）：底边贴着 trigger 上沿。
        top = rect.top - GAP - height;
      } else {
        top = rect.bottom + GAP;
      }
      // 夹进视口。放不下时就近对齐，宁可盖住一点也不能跑到屏幕外。
      top = Math.max(MARGIN, Math.min(top, vh - MARGIN - height));

      var left = rect.left;
      left = Math.max(MARGIN, Math.min(left, vw - MARGIN - width));

      style.setProperty("top", Math.round(top) + "px", "important");
      style.setProperty("left", Math.round(left) + "px", "important");
      panel.setAttribute(MARK, "");

      // 开着期间内容可能变高（详情行异步出现），下一帧再校正一次。
      requestFrame(function () {
        if (!panel.isConnected) return;
        var grown = panel.offsetHeight || 0;
        if (grown <= height) return;
        var again = Math.max(MARGIN, Math.min(rect.top - GAP - grown, vh - MARGIN - grown));
        style.setProperty("top", Math.round(again) + "px", "important");
      });
    }

    /** requestAnimationFrame 的兜底（极老内核/后台标签页里可能不存在）。 */
    function requestFrame(fn) {
      if (typeof window.requestAnimationFrame === "function") {
        window.requestAnimationFrame(fn);
        return;
      }
      window.setTimeout(fn, 16);
    }

    /**
     * 诊断日志（a9df8321ce1d）：弹层每次打开写一行，**不改任何行为**。
     *
     * 新内核上本插件空转，用户反馈「面板跟着滚动 / 一闪而过」时日志里没有任何
     * 定位数据可查。这里记录：三个上游 CSS 用到的属性各自是否被支持、WebView
     * 版本、trigger 与弹层的矩形、弹层是否落在视口内。延迟两帧再量，等上游
     * 的定位样式生效。任何异常都吞掉 —— 诊断绝不能影响弹层本身。
     *
     * @param {Element} panel 刚出现的浮层。
     * @param {string} mode "fallback"（本插件摆位）或 "idle"（上游自己摆）。
     */
    function diagnose(panel, mode) {
      try {
        requestFrame(function () {
          requestFrame(function () {
            try {
              if (!panel.isConnected) return;
              var trigger = openTrigger();
              var vw = window.innerWidth || 0;
              var vh = window.innerHeight || 0;
              function rect(el) {
                if (!el) return null;
                var r = el.getBoundingClientRect();
                return [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)];
              }
              function sup(decl) {
                try { return CSS.supports(decl); } catch (e) { return false; }
              }
              var pr = panel.getBoundingClientRect();
              var inView = pr.bottom > 0 && pr.right > 0 && pr.top < vh && pr.left < vw;
              var m = /(?:Chrome|CriOS)\/([\d.]+)/.exec(navigator.userAgent || "");
              console.info("[android-anchor-fallback] diag " + JSON.stringify({
                mode: mode,
                webview: m ? m[1] : "unknown",
                supports: {
                  positionAnchor: sup("position-anchor: --x"),
                  positionArea: sup("position-area: top"),
                  positionTryFallbacks: sup("position-try-fallbacks: flip-block"),
                },
                viewport: [vw, vh],
                trigger: rect(trigger),
                panel: rect(panel),
                panelInView: inView,
                panelPosition: window.getComputedStyle(panel).position,
                scrollY: Math.round(window.scrollY || 0),
              }));
            } catch (e) { /* 诊断失败不影响任何行为 */ }
          });
        });
      } catch (e) { /* 同上 */ }
    }

    /**
     * 这块浮层是不是「消息流内的本轮用量」？
     *
     * 判据只用**结构**，不用文案：引擎给消息尾部用量面板的详情表打了
     * data-turn-usage-details（见 dsh-client-ui-chat 的 TurnUsagePanel），
     * 该属性与面板在同一棵子树里。
     *
     * 为什么不用 mobile-layout 那套文本关键词：/tok|用量/ 会同时命中会话级胶囊，
     * 那三个固定在状态带下方是上游有意为之，接管了反而更不对劲。
     *
     * @param {Element} node 刚插入 body 的节点。
     * @returns {boolean} true = 需要本插件摆位。
     */
    function isInStreamPanel(node) {
      try {
        return node.querySelector("[data-turn-usage-details]") !== null;
      } catch (e) {
        return false;
      }
    }
    /**
     * 新内核路径：默认只观察，但**消息流内的「本轮用量」面板要接管**。
     *
     * 为什么新内核里也要管这一个（反馈 a9df8321ce1d）：
     *
     * 上游这四个弹层都是 portal 到 body + `position: fixed`，位置却由**滚动内容里**
     * 的 trigger 用 CSS 锚点算出来（`bottom: calc(anchor(top) + 8px)`）。于是面板
     * 坐标 = trigger 每帧的视口矩形，trigger 随聊天上滚、面板跟着上滚，最终整块
     * 滚出视口 —— 用户看到的就是「面板跟着聊天一起滚动、滚出去就没了」。
     *
     * 更麻烦的是内置的 mobile-layout 插件会按**文本关键词**（`/tok|用量|usage|上下文`）
     * 把 `[role="dialog"]` 打上 `data-dshm-stats-dialog`，再用 `!important` 把它拽到
     * 状态带下方固定。打标发生在 `scheduleLayoutSync`（120ms 节流）之后，所以面板
     * 先正确出现、随后**跳到屏幕上方**——正是「点图标像没反应 / 一闪而过」。
     *
     * 这里的接管范围刻意只有**消息流内那一块**（含 `[data-turn-usage-details]` 的面板）。
     * 会话级胶囊（Token 用量 / 会话统计 / 上下文）固定到状态带下方是 mobile-layout
     * 的**有意设计**，不是缺陷，不动它。
     *
     * 摆位复用老内核那条已经验证过的路径（`place()` + 滚动重摆），因为它写的是
     * 内联 `!important`：内联重要声明在层叠里优先级高于样式表里的 `!important`，
     * 所以能压住 mobile-layout 那条规则，页面上不会出现「先摆对再被拽走」的跳动。
     *
     * @returns {Function} 卸载。
     */
    function installWatchdog() {
      // 只把「消息流内的本轮用量」交给摆位路径，其余浮层连碰都不碰。
      return install(function (node) {
        if (!isCandidate(node)) return false;
        var inStream = isInStreamPanel(node);
        if (!inStream) diagnose(node, "idle");   // 仍然记录：出问题时日志里有坐标
        return inStream;
      });
    }

    /**
     * 安装兜底。返回卸载函数。
     *
     * @returns {Function} 卸载。
     */
    function install(shouldAdopt) {
      var want = shouldAdopt || isCandidate;
      /** 正在跟的浮层与其 trigger。 */
      var current = null;

      /** 重摆当前浮层（滚动 / resize / 内容变化时）。 */
      function reposition() {
        if (!current) return;
        var panel = current.panel;
        var trigger = current.trigger;
        if (!panel.isConnected) {
          stop();
          return;
        }
        if (trigger.getAttribute("aria-expanded") !== "true") {
          stop();
          return;
        }
        // 用**adopt 时快照下来的** trigger 摆位，不重新取 openTrigger()：
        // 同一种面板可能同时开两个（会话级胶囊 + 消息内「本轮用量」），
        // openTrigger() 只给文档里最后一个展开的，重取会摆到别人的按钮旁边。
        place(panel, trigger);
      }

      /** 停止跟踪。 */
      function stop() {
        if (!current) return;
        window.removeEventListener("scroll", reposition, true);
        window.removeEventListener("resize", reposition);
        current = null;
      }

      /**
       * 在多个「展开中的 dialog trigger」里挑出与这块面板配套的那一个。
       *
       * 为什么不能只取最后一个：四种统计弹层用的是同一族 trigger
       * （`aria-haspopup="dialog"` + `aria-expanded="true"`），同时开两个时
       * 最后一个展开的未必是这块面板的按钮。
       *
       * 判据用**上游自己的锚点几何**：面板在 adopt 这一刻还由 CSS 锚点摆得正确
       * （mobile-layout 的打标要等 120ms 节流之后才发生），所以「面板底边 ≈
       * trigger 上沿 − GAP」这个关系能直接认出配套的按钮。几何都不像时退回
       * 最后一个展开的（保持旧行为，不因为挑不出来就摆错）。
       *
       * @param {Element} panel 刚出现的浮层。
       * @returns {Element|null} 配套的 trigger。
       */
      function triggerFor(panel) {
        var list = document.querySelectorAll('[aria-haspopup="dialog"][aria-expanded="true"]');
        if (list.length === 0) return null;
        if (list.length === 1) return list[0];
        var pr = panel.getBoundingClientRect();
        var best = null;
        var bestScore = Infinity;
        for (var i = 0; i < list.length; i += 1) {
          var r = list[i].getBoundingClientRect();
          // 垂直关系权重最高：锚点算出来的面板就贴在 trigger 上沿（或下沿）外侧。
          var above = Math.abs(pr.bottom - (r.top - GAP));
          var below = Math.abs(pr.top - (r.bottom + GAP));
          var vertical = Math.min(above, below);
          // 水平方向只需要「大致同列」，不要求精确对齐（面板可能被夹到边距内）。
          var horizontal = Math.abs(pr.left - r.left) / 4;
          var score = vertical + horizontal;
          if (score < bestScore) {
            bestScore = score;
            best = list[i];
          }
        }
        return best || list[list.length - 1];
      }

      /** 新浮层出现：接管并摆位。 */
      function adopt(node) {
        if (!want(node)) return;
        var trigger = triggerFor(node);
        // 没有展开中的 trigger 说明不是「点了某个按钮弹出来的浮层」，
        // 不动它 —— 乱摆别人的对话框比不摆更糟。
        if (!trigger) return;
        stop();
        current = { panel: node, trigger: trigger };
        place(node, trigger);
        diagnose(node, "fallback");
        window.addEventListener("scroll", reposition, true);
        window.addEventListener("resize", reposition);
      }

      var observer = new MutationObserver(function (records) {
        for (var i = 0; i < records.length; i += 1) {
          var added = records[i].addedNodes || [];
          for (var j = 0; j < added.length; j += 1) adopt(added[j]);
          var removed = records[i].removedNodes || [];
          for (var k = 0; k < removed.length; k += 1) {
            if (current && removed[k] === current.panel) stop();
          }
        }
      });
      observer.observe(document.body, { childList: true });

      return function dispose() {
        stop();
        observer.disconnect();
      };
    }

    /**
     * 插件入口。
     *
     * @param {Object} ctx cordis 上下文（只用 effect）。
     */
    function apply(ctx) {
      if (supportsAnchor()) {
        // Both upstream stat seats portal to body and set the same anchor-name prefix.
        var style = document.createElement("style");
        var seat = 'body > [role="dialog"]:not([aria-modal="true"])[style*="--dsh-stat-"]';
        var rules = '{--stat-top:clamp(12px,max(var(--dsh-frame-overlay-top,12px),' +
          'calc(var(--dshm-stats-top,0px) + var(--dshm-stats-height,0px) + 8px)),45dvh);' +
          'position:fixed!important;position-anchor:auto!important;position-try-fallbacks:none!important;' +
          'inset:var(--stat-top) 12px auto!important;margin:0 auto!important;' +
          'width:min(440px,calc(100vw - 24px))!important;max-height:calc(100dvh - var(--stat-top) - 12px)!important;' +
          'overflow-y:auto!important;z-index:' + Z_INDEX + '!important}';
        style.textContent = '@media(max-width:767px){html ' + seat + rules + '}' +
          'html[data-dshm-mode="mobile"] ' + seat + rules;
        document.head.appendChild(style);
        if (ctx && typeof ctx.effect === "function") ctx.effect(function () {
          return function () { style.remove(); };
        });
        // 会话统计沿用上方窄屏样式。消息流内的
        // 「本轮用量」必须接管 —— 它绑在滚动内容里的 trigger 上，会跟着滚出
        // 视口，还会被 mobile-layout 的 !important 拽到状态带下方。
        if (typeof console !== "undefined") {
          console.info(
            "[android-anchor-fallback] CSS anchor positioning available; " +
            "watchdog for in-stream usage panel only",
          );
        }
        var stopWatch = installWatchdog();
        if (ctx && typeof ctx.effect === "function") {
          ctx.effect(function () {
            return stopWatch;
          });
        }
        return;
      }
      if (typeof console !== "undefined") {
        console.info("[android-anchor-fallback] legacy WebView (no position-anchor); anchoring dialogs by script");
      }
      var dispose = install();
      if (ctx && typeof ctx.effect === "function") {
        ctx.effect(function () {
          return dispose;
        });
      }
    }

    exports.apply = apply;
    exports.inject = inject;
    exports.name = name;
    return module.exports;
  },
});
