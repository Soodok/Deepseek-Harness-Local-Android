/**
 * [dsh-android] `ask_user_question` 捕获插件（v1.7.0）。
 *
 * ## 为什么需要它
 * 模型要问用户时，默认走引擎自带的 `ask_user_question`：问题变成对话里的一张卡片，
 * 用户要在聊天流里回答。实测在无障碍任务里这是最差的一条路 ——
 *  · 问题卡片连同前后文进上下文，一问一答要烧掉一大段 token；
 *  · 模型看到「有选项的提问」就容易反复权衡，反而卡在提问上不动手。
 * 而悬浮窗那边本来就有专门的面板（PhoneAsk：选项按钮 + 自由输入 + 超时）。
 *
 * 所以这里把原生提问**接走**：拦在 tools/execute 之前，改问悬浮窗，
 * 拿到答案后直接作为这次工具调用的结果返回 —— 对话流里既没有卡片也没有等待。
 *
 * ## 边界
 * 只有用户允许操作、任务正在运行且悬浮窗服务可用时接管。窗口可以处于收起状态。
 *
 * ## 失败即让路
 * 桥不可达或题目为空时交回原生卡片。已展示的问题超时或被跳过时不重复提问。
 *
 * @module dsh-android-ask-bridge
 */

const name = "android-ask-bridge";

/** 只监听事件，不需要注入任何服务。 */
const inject = [];

/** 使用当前进程绑定的回环端口。 */
const BRIDGE = "http://127.0.0.1:" + (process.env.DSH_BRIDGE_PORT || "3083");

/** 引擎自带的提问工具名（@deepseek-ai/dsh-tool-ask-user）。 */
const ASK_TOOL = "ask_user_question";

/** 轮询间隔：悬浮窗是人手点，250ms 足够快又不会把桥打满。 */
const POLL_MS = 250;

/**
 * 兜底等待上限（毫秒）：只在拿不到可用 deadline 时用。
 *
 * 正常路径下每个调用的等待时长由引擎传进来的 `timeout`（秒）决定，
 * 见 [deadlineFor]。这个常量只保证「绝不把 agent 永久挂住」这条底线。
 */
const WAIT_MS = 5 * 60 * 1000;

/**
 * 面板一侧的下限/上限（毫秒），与 PhoneAsk 的 coerceIn 保持一致。
 *
 * `PhoneAsk.kt:115` 把 deadline 夹在 [5_000, 30min]，所以从这里传进去的
 * 值超出范围也不会照收 —— 夹在插件这一侧只是让「两边看到同一个数」这件事
 * 在日志/诊断里可核对，而不是各算各的。
 */
const PANEL_MIN_MS = 5_000;
const PANEL_MAX_MS = 30 * 60 * 1000;

/** 超过面板 deadline 后还给面板留的余量：等它把 TIMEOUT 落定再取结果。 */
const TIMEOUT_GRACE_MS = 1_500;

/**
 * 连续多少次读不到 /ask 就认定桥不可用。
 *
 * 桥是本地 127.0.0.1，抖一下不值得立刻放弃；但一直读不到还硬等下去，
 * 就是把用户晾在那儿。3 次（约 750ms）足够区分「一时抖」与「真挂了」。
 */
const BRIDGE_MISS_LIMIT = 3;

/** 引擎 `ask_user_question` 的「必须答」标记（秒）。 */
const REQUIRED_TIMEOUT = -1;

/** 回给模型的答案前缀：让模型一眼看出这是悬浮窗里答的。 */
const ANSWER_PREFIX = "[用户通过悬浮窗回答] ";

/** 超时（pending）时回给模型的说明前缀。 */
const PENDING_PREFIX =
  "[问题已投到悬浮窗，等待超时] 用户还没回答。问题仍可作答，请不要再重复提问同一内容。";

/**
 * 诊断日志。反馈 6cd379f931ee 里最关键的一句是「本次定位难的主因是全程无日志」，
 * 所以接管链路的每个分叉都要留一行 —— 只写事件名与几个数，不写用户内容。
 *
 * @param {string} msg - 单行诊断信息。
 */
function diag(msg) {
  try { console.log("[ask-bridge] " + msg); } catch { /* 宿主 console 不可用不影响提问 */ }
}

function token() {
  return process.env.DSH_BRIDGE_TOKEN || "";
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * 打一次桥。返回 { status, json }；网络失败时抛错（由调用方兜住）。
 * @param {string} method - HTTP method.
 * @param {string} path - 桥的路径，如 /ask。
 * @param {object|undefined} body - JSON 请求体。
 * @param {AbortSignal|undefined} signal - 调用方的取消信号。
 */
async function call(method, path, body, signal) {
  const t = token();
  if (!t) throw new Error("DSH_BRIDGE_TOKEN missing");
  const res = await fetch(BRIDGE + path, {
    method,
    headers: { "X-DSH-Token": t, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal,
  });
  const text = await res.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* 非 JSON 就按失败处理 */ }
  return { status: res.status, json };
}

/** 现在是否允许 AI 操作手机（悬浮窗那个开关）。读不到就当没开。 */
async function allowedOn(signal) {
  const r = await call("GET", "/task/allow", undefined, signal);
  return r.status === 200 && r.json && r.json.allowed === true;
}

/**
 * 此刻是否真的有任务在跑（GET /task 的 active）。
 *
 * ## 为什么还要这一道门（2026-12-13 反馈 6cd379f931ee，OPPO PLE110）
 *
 * 用户的症状：开着「允许 AI 操作」，在**普通对话**里提问，聊天里只有
 * 「提问·等待回答」，没有选项卡片；等约 120 秒卡片才自己冒出来。
 *
 * 原判据只有 /task/allow。可那个开关是**粘性**的 —— 只要用过任意一次设备工具
 * （点一下、截个图）就会被置 true 并一直留着。于是「允许过 AI 操作」被当成了
 * 「现在正在让 AI 操作」，普通文字对话也被接管。
 *
 * 真正该问的是：「这一刻有没有任务在跑」。没有任务就没有悬浮窗的面板语境，
 * 提问应该走原生卡片（那样也更快、更不容易丢）。
 *
 * @param {AbortSignal|undefined} signal - 调用方的取消信号。
 * @returns {Promise<boolean>} true = 有在跑的任务。
 */
async function taskActive(signal) {
  const r = await call("GET", "/task", undefined, signal);
  return r.status === 200 && r.json && r.json.ok === true && r.json.active === true;
}

/**
 * 把引擎的 `timeout`（秒）换算成面板的 `timeoutMs`（毫秒）。
 *
 * 引擎侧字段名就是 `timeout`，单位是**秒**，取值 -1 表示「必须答完再继续」
 * （见 dsh-tool-ask-user 的 TIMED_WAIT_PARAMETER）。旧实现压根没读它，
 * 面板于是永远吃 PhoneAsk 的默认 120 s —— 用户看到的就是「等两分钟才出现」。
 *
 * @param {object} args - 工具入参。
 * @returns {{panelMs: number|undefined, waitMs: number}} 面板超时与插件等待上限。
 */
function deadlineFor(args) {
  const raw = args && args.timeout;
  if (raw === REQUIRED_TIMEOUT) {
    // 「必须答」：不给面板设短 deadline，顶到面板允许的最大值。
    return { panelMs: PANEL_MAX_MS, waitMs: PANEL_MAX_MS + TIMEOUT_GRACE_MS };
  }
  const secs = typeof raw === "number" && Number.isFinite(raw) ? raw : 0;
  if (secs <= 0) {
    // 没传或非法：按面板默认（PhoneAsk 的 120 s），插件多等一点余量。
    return { panelMs: undefined, waitMs: WAIT_MS };
  }
  const panelMs = Math.min(Math.max(secs * 1000, PANEL_MIN_MS), PANEL_MAX_MS);
  return { panelMs, waitMs: panelMs + TIMEOUT_GRACE_MS };
}

/**
 * 悬浮窗此刻**能不能显示**。
 *
 * ## 为什么必须在接管前问这一句（2026-12-08 反馈，红魔 10 Air / beta.36）
 *
 * 用户的症状是「触发限时提问后，提问框和选项都不会弹出」。原来的判据只有
 * `/task/allow`：开关开着就接管。可是开关开着**不等于**悬浮窗在 ——
 * 无障碍服务可能被系统杀掉、被用户关掉、或从未授权。那种时候 POST /ask 照样
 * 返 200、问题落进一个谁都看不见的 PhoneAsk，插件于是把这次提问接管走了，
 * 原生卡片被 `next()` 跳过 —— 用户端看到的就是「点了没反应、什么都不弹」。
 *
 * 这比不接管更糟：既没看到悬浮窗，又丢了本来能用的卡片。
 *
 * 探法：POST /overlay 且 **op 为空**。真桥（AgentBridge.kt 的 overlay()）对空 op
 * 不执行任何动作，只回 `available`（= StatusOverlay.isAvailable()，即无障碍服务
 * 在不在），所以这条是纯查询、无副作用 —— 不会像 "show"/"expand" 那样动窗口。
 *
 * 读不到/答非 200 时一律当**不可用**：接管是锦上添花，宁可回落到原生卡片。
 *
 * @param {AbortSignal|undefined} signal - 调用方的取消信号。
 * @returns {Promise<boolean>} true = 悬浮窗可用。
 */
async function overlayReady(signal) {
  const r = await call("POST", "/overlay", {}, signal);
  return r.status === 200 && r.json && r.json.available === true;
}

/**
 * 把一道题送进悬浮窗，等用户答。
 *
 * 返回值要带上「是点的选项还是手打的字」—— 这不是装饰：原生 output schema 把
 * 两者放在不同字段里（selected = 选项标签数组，custom = 自由文本），
 * 混在一起填会让模型分不清「用户选了某一项」还是「用户自己写了句话」。
 *
 * @returns {Promise<{answer: string, fromOption: boolean}|null>} 没答成返回 null。
 */
async function askOne(question, signal, deadline) {
  const text = String((question && question.question) || "").trim();
  if (!text) return null;
  const rawOptions = Array.isArray(question && question.options) ? question.options : [];
  const options = rawOptions
    .map((o) => String((o && o.label) || o || "").trim())
    .filter((s) => s.length > 0);
  // ★ 把面板超时一起送过去（2026-12-13 修复）：
  // 不传的话面板固定 120 s，而插件自己等 300 s —— 两边对不上，
  // 用户看到的就是「等两分钟卡片才自己冒出来」。
  const askBody = { text, options, freeText: true };
  if (typeof deadline.panelMs === "number") askBody.timeoutMs = deadline.panelMs;
  const started = await call("POST", "/ask", askBody, signal);
  if (started.status !== 200 || !started.json || started.json.ok !== true) return null;
  // 提问已经挂上了 → 主动把悬浮窗抬到能看见它的档位（2026-11-26 反馈 65261bd4）。
  // 这一步是**兜底**：App 侧现在折叠态也轮询 /ask，本该自己升档；
  // 但万一轮询被系统掐掉（悬浮窗被隐藏/服务刚重连），让 bridge 也推一把，
  // 用户就不必自己猜「要点一下那颗球」。失败不致命，忽略即可。
  try { await call("POST", "/overlay", { op: "expand" }, signal); } catch { /* 拉起失败不影响提问本身 */ }
  const until = Date.now() + deadline.waitMs;
  let missed = 0;
  while (Date.now() < until) {
    if (signal && signal.aborted) return { kind: "cancelled" };
    await sleep(POLL_MS);
    const st = await call("GET", "/ask", undefined, signal);
    if (!st.json || st.json.ok !== true) {
      // 桥自己坏了（非 200 / 非 JSON / ok:false）—— 这不是「用户没答」。
      // 连续几次都读不到就认定桥不可用，交回原生实现，
      // 绝不能让模型收到一个假的「正在等待」而实际谁也答不了。
      missed++;
      if (missed >= BRIDGE_MISS_LIMIT) return { kind: "error" };
      continue;
    }
    if (st.json.pending === true) continue;
    // 已经不 pending 了：取一次答案。
    const res = await call("POST", "/ask/result", {}, signal);
    if (res.status !== 200 || !res.json || res.json.ok !== true) {
      // 取答案这一步失败 = 桥坏了，同样不是「用户没答」。
      return { kind: "error" };
    }
    const answer = typeof res.json.answer === "string" ? res.json.answer.trim() : "";
    if (answer.length === 0) {
      // 拿不到答案：要么用户没答（面板超时），要么用户选择了「不答」。
      // 这两种都**不是**「桥挂了」，绝不能交回原生实现重问一遍
      // —— 那正是 2026-12-13 反馈里「同一问题被问两次」的来源。
      const st2 = res.json && res.json.state;
      return { kind: st2 === "CANCELLED" ? "skipped" : "timeout" };
    }
    // 桥上 fromOption=true 表示「点了选项胶囊」，false 表示「手打的字」。
    // 旧实现一律当字符串收，把这个区分丢掉了。
    const fromOption = res.json && res.json.fromOption === true;
    return { kind: "answered", answer, fromOption };
  }
  return { kind: "timeout" };
}

/**
 * 接管一次提问调用。
 * @returns {Promise<object>} 工具结果；任何一步失败都回落到原生实现。
 */
async function intercept(exec, next) {
  try {
    if (!exec || exec.name !== ASK_TOOL) return next();
    if (!token()) return next();
    if (!(await allowedOn(exec.signal))) return next();
    // ★ 第二道门（2026-12-13 新增）：必须**此刻有任务在跑**。
    //
    // /task/allow 是粘性开关（用过任一设备工具就置 true 并留着），
    // 拿它当「正在操作手机」会把普通对话一起接管 —— 那正是
    // 反馈 6cd379f931ee 里「普通对话提问不出卡片」的根因。
    if (!(await taskActive(exec.signal))) {
      diag("task-idle: not intercepting");
      return next();
    }
    // 悬浮窗不在就**不要**接管：否则问题会落进一个谁也看不见的面板，
    // 而原生卡片被我们白白跳过（2026-12-08 反馈）。
    if (!(await overlayReady(exec.signal))) {
      diag("overlay-unavailable: not intercepting");
      return next();
    }
    const args = exec.arguments || {};
    const questions = Array.isArray(args.questions) ? args.questions : [];
    if (questions.length === 0) return next();
    const deadline = deadlineFor(args);
    diag("intercept: questions=" + questions.length +
         " panelMs=" + (typeof deadline.panelMs === "number" ? deadline.panelMs : "default") +
         " waitMs=" + deadline.waitMs);
    const pairs = [];
    let timedOut = null;
    for (const q of questions) {
      const got = await askOne(q, exec.signal, deadline);
      if (got.kind === "answered") {
        pairs.push({
          id: String((q && q.id) || "").trim(),
          question: String((q && q.question) || "").trim(),
          answer: got.answer,
          fromOption: got.fromOption,
        });
        continue;
      }
      // ★ 没答成时**不再** return next()（2026-12-13 修复）：
      //
      // 旧行为是交回原生实现，而原生实现会把同一个问题再问一遍 ——
      // 用户看到「卡片等两分钟自己冒出来」且被问两次。
      //
      // 原生 output schema 本来就留了 `{pending:true, callId, message}` 这个分支
      // （见 dsh-tool-ask-user 的 output.schema.oneOf[0]），专门表示
      // 「前台等待到期，但问题仍然可以答，这不是 skip」。超时就该走它。
      if (got.kind === "timeout") {
        timedOut = timedOut || q;
        break;
      }
      // ★ 桥坏了（error）：交回原生实现。这是 2026-12-08 那条教训的另一半 ——
      // 接管失败绝不能变成「问不了」，哪怕面板里还留着一个已过期的提问。
      if (got.kind === "error") return next();
      // skipped（用户主动不答）与 cancelled（调用被取消）：这两种不是超时。
      // 前者按 schema 语义是「用户完成了这一批、只是跳过了这一题」，
      // 后者让路给原生（调用都已取消，重问没有意义）。
      if (got.kind === "cancelled") return next();
      pairs.push({
        id: String((q && q.id) || "").trim(),
        question: String((q && q.question) || "").trim(),
        answer: "",
        fromOption: false,
      });
    }
    if (timedOut !== null) {
      // 前台等待到期：问题仍可答，按原生手册的 pending 分支返回，不重问。
      return {
        isError: false,
        value: {
          pending: true,
          callId: String(exec.callId || ""),
          message: "等待用户回答超时；问题仍可在悬浮窗里作答，请勿重复提问同一内容。",
        },
        content: [{ type: "text", text: PENDING_PREFIX }],
      };
    }
    const text = pairs
      .map((p) => "问：" + p.question + "\n答：" + p.answer)
      .join("\n\n");
    // ⚠️ value 必须严格符合 dsh-tool-ask-user 的 output.schema：
    //   { answers: [ { id, selected: string[], custom?: string } ] }
    // 顶层 only `answers`（additionalProperties:false），不能塞 source；
    // answers 的元素必须是对象，不能是裸字符串。
    // 违反任意一条 → validateJsonSchemaValue 抛 ToolOutputError，
    // 用户侧表现就是「卡片答了、模型拿不到、还报工具失败」。
    const answers = pairs.map((p) => (
      p.fromOption
        // 点了选项：标签进 selected —— 悬浮窗给的选项标签就是 schema 里
        // selected 的语义（模型据此知道「用户选了某一项」）。
        ? { id: p.id, selected: [p.answer] }
        // 手打的字：放进 custom，selected 留空数组（skip 与 custom 的区别见原生说明）
        : { id: p.id, selected: [], custom: p.answer }
    ));
    return {
      isError: false,
      value: { answers },
      content: [{ type: "text", text: ANSWER_PREFIX + text }],
    };
  } catch {
    // 桥挂了、token 丢了、信号取消了 —— 一律让路给原生提问。
    return next();
  }
}

/**
 * 挂载：在 `tools/execute` 瀑布最前面接住提问工具。
 * 不调 `next()` 就代表这次调用由我们回答，引擎不会再执行原生实现。
 */
function apply(ctx) {
  ctx.on("tools/execute", (exec, next) => intercept(exec, next));
}

export { apply, inject, name };
