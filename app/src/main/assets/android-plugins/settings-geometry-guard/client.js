/**
 * [dsh-android] 设置弹窗几何纠偏（issue #122）。
 *
 * ## 现场
 *
 * vivo y300pro / Android 15 / WebView 126 上，打开插件设置页后**点其中某一项**，
 * 整个页面变成「只剩顶部状态栏背后一条、底部全被切掉」。
 *
 * ## 为什么修在这里，而不是改内置插件 tgz
 *
 * 内置 mobile-layout 是**用户态插件**：tgz 原样随 APK 分发，用户可自行升级/卸载。
 * 改它一个字节就会让 bundle.json 的 sha256 与 `_test_mobile_layout_version.py`
 * 同时红，而且下次 `pack-mobile-layout.sh` 取到新版本就覆盖。所以这里做的是
 * **纠偏层**：只在几何明显不对时复位，不接管、不改设计。
 *
 * ## 两个已知误伤来源（都来自 mobile-layout 的文本正则判据）
 *
 * 1. `tagStatsDialog()` 用 `/tok|用量|usage|上下文|context/i` 扫 `[role="dialog"]`
 *    的 textContent，命中就给节点打 `data-dshm-stats-dialog`；随后 CSS 用
 *    `!important` 把它钉成 `position:fixed; top:calc(... + 8px); max-height:55vh`
 *    —— 「只剩顶部一条」正是这条规则的表现。插件的用量看板/登录弹窗文案里
 *    天然带「用量 / Token」，于是被误标。
 * 2. 插件自己的设置页全屏规则按 `html[data-dshm-mode="mobile"]` 生效，而原生
 *    预设下 `effectiveMode()` 返回 MODE_DEFAULT，规则落空、只剩「悬浮小窗」分支。
 *
 * ## 判据（只用结构，不用文案）
 *
 * - 设置弹窗：官方稳定契约 `[data-shortcut-modal="settings"]`（0.2.2-rc.1+）。
 * - 误标节点：带 `data-dshm-stats-dialog` 且**位于设置弹窗子树内**，或自己带
 *   `data-shortcut-modal`，或页签导航可点项 ≥ 3（设置页特征）。
 *   真正的会话级统计带（`[data-dshm-stats]`）绝不触碰。
 * - 几何判定保守到只在手机几何下生效：视口宽 < 768，且弹窗高度 < 视口 60%
 *   或顶端贴在 8px 内（说明它被当成了「悬浮小窗」）。
 *
 * ## 时序
 *
 * 打标发生在 mobile-layout 的 scheduleLayoutSync（120ms 节流）之后，所以测量
 * 必须**至少两次**：一次 rAF（紧跟布局），一次 ~120ms 后（紧随打标）。只测一次
 * 永远测在打标之前，会给出「一切正常」的假绿。
 *
 * @module dsh-android-settings-geometry-guard
 */

window.__ModuleLoader__.load({
  id: "dsh-android-settings-geometry-guard",
  factory: (require) => {
    var module = { exports: {} };
    var exports = module.exports;

    /** 只用 DOM，不依赖引擎服务；空数组也必须显式声明（cordis 契约）。 */
    var inject = [];

    var name = "dsh-android-settings-geometry-guard";

    /** 官方稳定契约：设置弹窗。 */
    var SETTINGS = '[data-shortcut-modal="settings"]';

    /** mobile-layout 打错位置的那个标记。 */
    var STATS_DIALOG = "data-dshm-stats-dialog";

    /** 真正的会话级统计带；**不许**碰。 */
    var STATS_BAR = "data-dshm-stats";

    /** 手机几何上限（与上游窄屏断点 768 一致）。 */
    var NARROW = 768;

    /** 低于视口这个比例就算「被当成悬浮小窗」。 */
    var MIN_RATIO = 0.6;

    /** 顶端离视口上沿小于这个值，说明它被钉在顶部。 */
    var TOP_SLACK = 8;

    /** 诊断/纠偏过的节点标记。 */
    var MARK = "data-dsh-settings-geometry";

    /** 二次测量的延迟：要晚于 mobile-layout 的 120ms 节流。 */
    var RECHECK_MS = 160;

    /**
     * 页签导航的可点项数量（设置页特征）。
     *
     * 与 mobile-layout 的误标排除判据同源（它也数 `nav button, nav a, nav [role=tab]`）。
     * 这里只用于「反证这确实是设置类页面」，不用于识别来源。
     *
     * @param {Element} node 候选节点。
     * @returns {number} 可点项数量。
     */
    function navCount(node) {
      try {
        return node.querySelectorAll('nav button, nav a, nav [role="tab"]').length;
      } catch (e) {
        return 0;
      }
    }

    /**
     * 这个被打了统计标记的节点，是不是被 mobile-layout **误标**的。
     *
     * 判据全用结构：
     *   · 它在设置弹窗子树里 → 一定是插件/设置页自己的弹层；
     *   · 它自己带官方模态契约 → 是设置/侧栏/快捷键编辑之一；
     *   · 它的页签可点项 ≥ 3 → 是设置类页面。
     * 三条都不成立时**不动**——宁可漏修，也不要把真正的统计浮层拆掉。
     *
     * @param {Element} node 带 data-dshm-stats-dialog 的节点。
     * @returns {boolean} true = 误标，应撤掉标记。
     */
    function isMisTagged(node) {
      try {
        if (!node || node.nodeType !== 1) return false;
        if (node.hasAttribute("data-shortcut-modal")) return true;
        if (node.closest && node.closest(SETTINGS)) return true;
        if (navCount(node) >= 3) return true;
        return false;
      } catch (e) {
        return false;
      }
    }

    /**
     * 撤掉误标的统计标记。
     *
     * 只删属性：mobile-layout 的长相规则全靠这个选择器匹配，属性一去规则即失效。
     * 它自己写的 `--dshm-stats-top` 在 `<html>` 上，属于真正的统计带，不动。
     *
     * @returns {number} 本次撤掉的标记数。
     */
    function clearMisTags() {
      var nodes;
      try {
        nodes = document.querySelectorAll("[" + STATS_DIALOG + "]");
      } catch (e) {
        return 0;
      }
      var cleared = 0;
      for (var i = 0; i < nodes.length; i += 1) {
        if (!isMisTagged(nodes[i])) continue;
        nodes[i].removeAttribute(STATS_DIALOG);
        cleared += 1;
      }
      return cleared;
    }

    /**
     * 把设置弹窗复位成「填满视口」。
     *
     * 只写几何相关的属性，且一律内联 `!important`——内联重要声明在层叠里高于任何
     * 作者样式表的 `!important`，这样才能压过 mobile-layout 的悬浮小窗分支。
     *
     * @param {Element} panel 设置弹窗。
     */
    function fullscreen(panel) {
      var style = panel.style;
      style.setProperty("position", "fixed", "important");
      style.setProperty("top", "0", "important");
      style.setProperty("left", "0", "important");
      style.setProperty("right", "0", "important");
      style.setProperty("bottom", "0", "important");
      style.setProperty("width", "auto", "important");
      style.setProperty("height", "auto", "important");
      style.setProperty("max-width", "none", "important");
      style.setProperty("max-height", "none", "important");
      style.setProperty("margin", "0", "important");
      style.setProperty("transform", "none", "important");
      panel.setAttribute(MARK, "");
    }

    /**
     * 设置弹窗的几何是否被压成了悬浮小窗。
     *
     * 保守判据：只有手机几何（视口宽 < [NARROW]）才判定，且必须**同时**满足
     * 「高度不足 60% 视口」或「顶端贴着上沿」。桌面/平板宽度下不介入 —— 那里的
     * 小窗可能正是设计本意。
     *
     * @param {Element} panel 设置弹窗。
     * @returns {boolean} true = 几何不对，需要复位。
     */
    function needsFullscreen(panel) {
      var vw = window.innerWidth || 0;
      var vh = window.innerHeight || 0;
      if (!(vw > 0 && vh > 0)) return false;
      if (vw >= NARROW) return false;
      var box;
      try {
        box = panel.getBoundingClientRect();
      } catch (e) {
        return false;
      }
      if (!box) return false;
      if (!box.width) return false;
      // 高度为 0 也可能只是还没渲染完；交给二次测量，别在第一拍就动。
      if (!box.height) return false;
      if (box.height < vh * MIN_RATIO) return true;
      if (box.top <= TOP_SLACK && box.height < vh) return true;
      return false;
    }

    /**
     * 跑一轮纠偏：先撤误标，再复位几何。
     *
     * @returns {{cleared: number, fixed: number}} 本轮动作计数。
     */
    function guardOnce() {
      var cleared = 0;
      var fixed = 0;
      try {
        cleared = clearMisTags();
      } catch (e) { /* 纠偏失败不能影响页面 */ }
      var panel = null;
      try {
        panel = document.querySelector(SETTINGS);
      } catch (e) {
        panel = null;
      }
      if (panel && needsFullscreen(panel)) {
        fullscreen(panel);
        fixed = 1;
      }
      return { cleared: cleared, fixed: fixed };
    }

    /**
     * 安装纠偏。返回卸载函数。
     *
     * @returns {Function} 卸载。
     */
    function install() {
      var observer = null;
      var timers = [];

      function clearTimers() {
        for (var i = 0; i < timers.length; i += 1) window.clearTimeout(timers[i]);
        timers = [];
      }

      /** 一拍内跑两次：rAF 紧跟布局，RECHECK_MS 之后紧跟 mobile-layout 的打标。 */
      function schedule() {
        requestFrame(function () { guardOnce(); });
        clearTimers();
        timers.push(window.setTimeout(function () { guardOnce(); }, RECHECK_MS));
      }

      try {
        observer = new MutationObserver(function () { schedule(); });
        observer.observe(document.body, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: [STATS_DIALOG, "data-shortcut-modal"],
        });
      } catch (e) {
        observer = null;
      }

      window.addEventListener("resize", schedule);

      // 首拍：页面可能已经带着设置弹窗（从上次会话恢复）。
      guardOnce();

      return function dispose() {
        clearTimers();
        try { window.removeEventListener("resize", schedule); } catch (e) { /* noop */ }
        if (observer) observer.disconnect();
      };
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
     * 插件入口。
     *
     * @param {Object} ctx cordis 上下文（只用 effect）。
     */
    function apply(ctx) {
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
