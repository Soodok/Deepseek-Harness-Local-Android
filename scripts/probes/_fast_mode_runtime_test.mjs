/**
 * fast-mode 插件的运行时行为测试（不是静态断言）。
 *
 * 为什么需要这个：静态探针只能证明「代码里写了 agent.model.select」，
 * 不能证明「它真的把 reasoningEffort 改对了、并且真的挂在了 pre-step 上」。
 * 而这条 bug 的本质是**钩子挂错位置**，只有跑一遍才能验证。
 *
 * 这里用假的 ctx / agent 模拟引擎的两条路径：
 *   A. 新引擎（有 AgentModel）：必须挂 agent/pre-step，且在 fast 开启时
 *      model.select 被调用成 reasoningEffort=off，agent/request 不被触碰。
 *   B. 老引擎（无 AgentModel）：必须挂 agent/request，且返回 reasoningEffort=off。
 *
 * 假引擎按 0.2.2-rc.1 prepareRequest 的断言规则校验：如果插件在 agent/request
 * 里改了 effort，就模拟抛错 —— 这样一旦有人改回去，这个测试会立刻红。
 */
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const PLUGIN = process.argv[2];
if (!PLUGIN) {
  console.error("usage: node fast_mode_runtime_test.mjs <plugin.mjs>");
  process.exit(2);
}
/** 源码原文，供「某段写法必须不存在」这类结构断言用。 */
const SRC = fs.readFileSync(PLUGIN, "utf8");

let pass = 0;
let fail = 0;
function check(name, ok, detail = "") {
  if (ok) {
    pass++;
    console.log("PASS  " + name);
  } else {
    fail++;
    console.log("FAIL  " + name + (detail ? "  -> " + detail : ""));
  }
}

// ── 假引擎 ────────────────────────────────────────────────────────────────

/**
 * 造一个假 agent。withAgentModel=false 时模拟 0.2.1-rc.x（没有 model 成员）。
 */
function makeAgent(withAgentModel, initialEffort) {
  const state = {
    selection: { provider: "deepseek", model: "deepseek-v4", reasoningEffort: initialEffort },
    selectCalls: [],
  };
  const agent = {};
  if (withAgentModel) {
    agent.model = {
      current() {
        return { ...state.selection };
      },
      select(sel) {
        state.selectCalls.push({ ...sel });
        state.selection = { ...sel };
      },
    };
  }
  return { agent, state };
}

/**
 * 按 0.2.2-rc.1 的真实规则跑一遍 agent/request：
 * preparedConfig 必须与 selection 完全一致，否则 throw（原文照抄引擎断言）。
 */
async function runRequestHook(hooks, agent, state) {
  const handlers = hooks["agent/request"] || [];
  if (handlers.length === 0) return { touched: false, threw: null };
  // 模拟 prepareRequest：selection 已由 preStep 定死
  const selection = agent.model ? agent.model.current() : { ...state.selection };
  let cfg = { ...selection };
  let touched = false;
  let threw = null;
  try {
    for (const h of handlers) {
      cfg = await h({ turn: 1, step: 1, signal: { aborted: false, throwIfAborted() {} } },
                    () => Promise.resolve(cfg));
      touched = true;
    }
    if (cfg.provider !== selection.provider || cfg.model !== selection.model) {
      throw new Error("agent/request proposed route after step preparation fixed it");
    }
    if (cfg.reasoningEffort !== selection.reasoningEffort) {
      throw new Error(
        `agent/request proposed reasoning effort "${cfg.reasoningEffort ?? "adapter default"}" ` +
        `after step preparation fixed "${selection.reasoningEffort ?? "adapter default"}"; ` +
        `use agent.model.select() before step preparation`);
    }
  } catch (e) {
    threw = e;
  }
  return { touched, threw, cfg };
}

/** 跑 pre-step 钩子（返回 waterfall 的 next 结果）。 */
async function runPreStepHook(hooks, agent, state) {
  const handlers = hooks["agent/pre-step"] || [];
  for (const h of handlers) {
    return h(
      { agent, messages: [], turn: 1, step: 1, signal: { aborted: false, throwIfAborted() {} } },
      () => Promise.resolve({ kind: "enter", messages: [] }),
    );
  }
  return null;
}

/** 造一个最小可用的插件 ctx（只实现 fast-mode 用到的那些面）。 */
/**
 * 造一个最小可用的插件 ctx。
 *
 * @param reasoningEfforts - 该模型声明的可选档位。传 null 表示「适配器没声明
 *   reasoning 能力」（＝默认思考、参数关不掉的那类模型）。这正是 v1.7.x 真机
 *   崩溃的形态：插件把 effort 改成 off，引擎派发期抛 UNSUPPORTED_REASONING_EFFORT。
 */
/** 复刻 cordis ctx 的 Proxy 语义：只有白名单里的服务名可访问，其余直接抛。 */
function makeStrictCtx(allowed, whitelist = ["llm", "tools", "on"]) {
  return new Proxy(allowed, {
    get(t, k) {
      if (typeof k === "symbol") return t[k];
      if (k in t) return t[k];
      if (k === "root") return makeStrictCtx(allowed, whitelist);   // root 同样严格
      if (whitelist.includes(k)) return t[k];
      throw new Error('cannot get property "' + k + '" without inject');
    },
  });
}

function makeCtx(reasoningEfforts = ["off", "low", "high", "xhigh"], strictProxy = false) {
  const hooks = { "agent/request": [], "agent/pre-step": [] };
  const llmCalls = [];
  const llm = {
    async resolveModelInfo(provider, model) {
      llmCalls.push(provider + "/" + model);
      const base = { provider, id: model, name: model };
      if (reasoningEfforts === null) return base;      // 无 reasoning 字段
      return {
        ...base,
        reasoning: { efforts: reasoningEfforts.map((id) => ({ id })) },
      };
    },
  };
  // ⚠️ cordis 的 ctx 是 Proxy：访问**没在 inject 里声明过**的服务名会直接抛
  // `cannot get property "x" without inject`。普通对象访问未定义属性只给
  // undefined —— 假对象比真对象宽容，这正是 2026-11-13 那个「整轮对话失败」
  // （插件里 `ctx.scope` 在 try 外被访问）没能被本探针发现的原因。
  // 传 strict=true 复刻真 ctx 的语义。
  if (strictProxy) {
    return {
      hooks,
      llmCalls,
      ctx: makeStrictCtx({
        llm,
        on(name, fn) {
          (hooks[name] || (hooks[name] = [])).push(fn);
          return () => {};
        },
        tools: {
          register(tool) {
            hooks.__tool = tool;
          },
        },
      }),
    };
  }
  return {
    hooks,
    llmCalls,
    ctx: {
      llm,
      on(name, fn) {
        (hooks[name] || (hooks[name] = [])).push(fn);
        return () => {};
      },
      tools: {
        register(tool) {
          hooks.__tool = tool;
        },
      },
    },
  };
}

/**
 * 加载插件。先把它拷到一个有 engine 目录结构的位置，好让能力探测能命中。
 *
 * @param engineWithAgentModel - 引擎的 dsh-agent 里有没有 AgentModel 类。
 * @param opts.agentLiteral      - 覆盖 dsh-agent 里那行的写法，用于负对照：
 *   模拟「换 bundler 后类名字面量变了、但类还在」的情形（issue #118 的成因）。
 * @param opts.loopContract      - 引擎的 dsh-agent-loop 里有没有硬契约断言文案。
 *   true 才写那两条文案；false/省略时写一份没有任何断言的假 agent-loop。
 */
async function loadPlugin(engineWithAgentModel, opts = {}) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "fm-"));
  const engineRoot = path.join(tmp, "engine");
  const pluginDir = path.join(engineRoot, "android-plugins");
  fs.mkdirSync(pluginDir, { recursive: true });
  // 造一个假 dsh-agent 包，让能力探测能读到（或不读到）
  const agentLib = path.join(engineRoot, "lib", "node_modules", "@deepseek-ai", "dsh-agent", "lib");
  fs.mkdirSync(agentLib, { recursive: true });
  // ★ 这段话里绝对不能出现 "AgentModel" 这个词 —— 旧版注释写的是
  //   "0.2.1-rc.x: no AgentModel"，探测用 includes("AgentModel") 会命中注释，
  //   把老引擎误判成新引擎（探针自己造成的假阳性）。
  fs.writeFileSync(
    path.join(agentLib, "index.js"),
    engineWithAgentModel
      ? (opts.agentLiteral || "var AgentModel = class { constructor(){} };\nexport { AgentModel };\n")
      : "// 0.2.1-rc.x: this engine has no model-selection class\nexport const x = 1;\n",
  );
  fs.writeFileSync(path.join(agentLib, "..", "package.json"), JSON.stringify({
    version: engineWithAgentModel || opts.loopContract ? "0.2.2-rc.3" : "0.2.1-rc.2",
  }));
  // 造一个假 dsh-agent-loop 包：硬契约判据读的就是这里的断言文案
  const loopLib = path.join(engineRoot, "lib", "node_modules", "@deepseek-ai", "dsh-agent-loop", "lib");
  fs.mkdirSync(loopLib, { recursive: true });
  fs.writeFileSync(
    path.join(loopLib, "index.js"),
    opts.loopContract
      ? [
          "// 0.2.2-rc.x: prepareRequest 的两条硬断言",
          "function assertProposed(proposedConfig, selection) {",
          "  if (proposedConfig.reasoningEffort !== selection.reasoningEffort) {",
          "    throw new Error('after step preparation fixed');",
          "  }",
          "  // use agent.model.select() before step preparation",
          "}",
          "export { assertProposed };",
        ].join("\n")
      : "// 0.2.1: agent/request 可以自由改 effort\nexport const x = 1;\n",
  );
  // tools 包（defineTool 会被动态 import；给个最小实现）
  const toolsLib = path.join(engineRoot, "lib", "node_modules", "@deepseek-ai", "dsh-tools", "lib");
  fs.mkdirSync(toolsLib, { recursive: true });
  fs.writeFileSync(
    path.join(toolsLib, "index.js"),
    "export function defineTool(o){ return o; }\n",
  );
  const dst = path.join(pluginDir, "fast-mode.mjs");
  if (opts.flat) fs.renameSync(path.join(engineRoot, "lib", "node_modules"), path.join(engineRoot, "node_modules"));
  if (opts.unknown) fs.renameSync(path.join(engineRoot, "lib"), path.join(engineRoot, "unavailable"));
  fs.copyFileSync(PLUGIN, dst);
  // DSH_HOME 指到临时目录，标记文件写这里
  const home = path.join(tmp, "home");
  fs.mkdirSync(home, { recursive: true });
  process.env.DSH_HOME = home;
  const mod = await import(pathToFileURL(dst).href + "?t=" + Date.now());
  return { mod, home, tmp };
}

// ── A. 新引擎路径 ────────────────────────────────────────────────────────

{
  const { mod, home, tmp } = await loadPlugin(true);
  const { hooks, ctx } = makeCtx();
  await mod.apply(ctx);

  check("A1 新引擎：挂了 agent/pre-step", (hooks["agent/pre-step"] || []).length === 1,
        "hooks=" + Object.keys(hooks).filter((k) => !k.startsWith("__")).join(","));
  check("A2 新引擎：没有挂 agent/request（挂了就会踩引擎断言）",
        (hooks["agent/request"] || []).length === 0,
        "agent/request 处理器数=" + (hooks["agent/request"] || []).length);

  const { agent, state } = makeAgent(true, "xhigh");

  // A3: fast 关闭时不动
  await runPreStepHook(hooks, agent, state);
  check("A3 fast 关闭：select 未被调用", state.selectCalls.length === 0,
        "calls=" + JSON.stringify(state.selectCalls));

  // A4: fast 开启 → select(off)
  fs.writeFileSync(path.join(home, "fast-mode"), String(Date.now()));
  await new Promise((r) => setTimeout(r, 1600)); // 越过 1.5s 缓存
  await runPreStepHook(hooks, agent, state);
  const offCall = state.selectCalls.find((c) => c.reasoningEffort === "off");
  check("A4 fast 开启：select 带 reasoningEffort=off", offCall !== undefined,
        "calls=" + JSON.stringify(state.selectCalls));
  check("A5 select 同时带全 provider/model（否则写坏 selection）",
        offCall !== undefined && offCall.provider === "deepseek" && offCall.model === "deepseek-v4",
        JSON.stringify(offCall));

  // A6: 关键 —— 走一遍 prepareRequest 的断言，确认不再抛错
  {
    const r = await runRequestHook(hooks, agent, state);
    check("A6 fast 开启时 agent/request 不抛错（真实故障点）", r.threw === null,
          r.threw ? String(r.threw.message) : "");
    check("A7 pre-step 之后 model.current() 已是 off",
          agent.model.current().reasoningEffort === "off",
          JSON.stringify(agent.model.current()));
  }

  // A8: fast 关掉后**不许撤回** off
  //
  // 2026-11-14 真机事故：撤回写成 `select({provider, model})`（不带 effort）
  // = 回到适配器默认 high = thinking 开启，而 off 期间写进会话的 assistant
  // 消息没有 thinking 块 → 下一轮 400：
  //   The `content[].thinking` in the thinking mode must be passed back to the API.
  // 历史补不回来，所以唯一安全做法是：停止强制 off，但不主动恢复思考。
  fs.unlinkSync(path.join(home, "fast-mode"));
  await new Promise((r) => setTimeout(r, 1600));
  const beforeRevert = state.selectCalls.length;
  await runPreStepHook(hooks, agent, state);
  check("A8 fast 关闭：不撤回 off（撤回会让下一轮 400）",
        agent.model.current().reasoningEffort === "off",
        JSON.stringify(agent.model.current()));
  check("A8b fast 关闭时不调用 select（一次都不能调）",
        state.selectCalls.length === beforeRevert,
        `${beforeRevert} -> ${state.selectCalls.length}`);
  check("A8c fast 关闭：撤回路径已删干净（源码里没有不带 effort 的 select）",
        !/model\.select\(\s*\{\s*provider:\s*cur\.provider,\s*model:\s*cur\.model\s*\}\s*\)/.test(SRC),
        "不带的 effort 的 select 就是「恢复默认档位」= 那个会炸的行为");

  // A9: 已经在 off 且 fast 开 → 幂等，不重复 select
  fs.writeFileSync(path.join(home, "fast-mode"), String(Date.now()));
  await new Promise((r) => setTimeout(r, 1600));
  await runPreStepHook(hooks, agent, state);
  const n1 = state.selectCalls.length;
  await runPreStepHook(hooks, agent, state);
  check("A9 已是 off 时不重复 select（幂等）", state.selectCalls.length === n1,
        `${n1} -> ${state.selectCalls.length}`);

  check("A10 fast_mode 工具已注册", hooks.__tool !== undefined && hooks.__tool.name === "fast_mode");
  fs.rmSync(tmp, { recursive: true, force: true });
}

// ── B. 老引擎路径 ────────────────────────────────────────────────────────

{
  const { mod, home, tmp } = await loadPlugin(false);
  const { hooks, ctx } = makeCtx();
  await mod.apply(ctx);

  check("B1 老引擎：挂了 agent/request",
        (hooks["agent/request"] || []).length === 1,
        "hooks=" + Object.keys(hooks).filter((k) => !k.startsWith("__")).join(","));
  check("B2 老引擎：没挂 agent/pre-step（那边没有 agent.model，挂了也没用）",
        (hooks["agent/pre-step"] || []).length === 0);

  const { agent, state } = makeAgent(false, "xhigh");

  // B3: fast 关闭时不动
  let r = await runRequestHook(hooks, agent, state);
  check("B3 老引擎 fast 关闭：agent/request 不改 effort",
        r.threw === null && r.cfg.reasoningEffort === "xhigh",
        JSON.stringify(r.cfg));

  // B4: fast 开启 → 返回 off（老引擎允许，这是它的合法能力）
  fs.writeFileSync(path.join(home, "fast-mode"), String(Date.now()));
  await new Promise((rr) => setTimeout(rr, 1600));
  r = await runRequestHook(hooks, agent, state);
  check("B4 老引擎 fast 开启：effort 变成 off", r.cfg.reasoningEffort === "off",
        JSON.stringify(r.cfg));

  fs.rmSync(tmp, { recursive: true, force: true });
}

// ── C. 模型「默认思考、关不掉」时必须一个字都不改 ────────────────────────
//
// 这是 v1.7.x 真机崩溃的回归测试。引擎 dsh-llm 的派发校验是：
//
//   if (info.reasoning === void 0) {
//     if (requested !== void 0) throw LlmError(..., "UNSUPPORTED_REASONING_EFFORT")
//   }
//
// select() 本身不报错，派发期才炸 —— 整轮对话失败。所以插件必须先问能力。

{
  const { mod, home } = await loadPlugin(true);
  const { hooks, ctx, llmCalls } = makeCtx(null);   // null = 适配器没声明 reasoning
  await mod.apply(ctx);
  const { agent, state } = makeAgent(true, "xhigh");

  fs.writeFileSync(path.join(home, "fast-mode"), String(Date.now()));
  await new Promise((r) => setTimeout(r, 1600));
  await runPreStepHook(hooks, agent, state);

  check("C1 不支持 off 的模型：select 一次都没调",
        state.selectCalls.length === 0,
        "calls=" + JSON.stringify(state.selectCalls));
  check("C2 不支持 off 的模型：selection 仍是原来的 xhigh",
        agent.model.current().reasoningEffort === "xhigh",
        JSON.stringify(agent.model.current()));
  check("C3 探测真的问过 llm（否则只是碰巧没改）",
        llmCalls.includes("deepseek/deepseek-v4"),
        "llmCalls=" + JSON.stringify(llmCalls));
}

{
  // 声明了 reasoning 但没有 off 档 —— 同样不能改
  const { mod, home } = await loadPlugin(true);
  const { hooks, ctx } = makeCtx(["low", "medium", "high"]);
  await mod.apply(ctx);
  const { agent, state } = makeAgent(true, "high");
  fs.writeFileSync(path.join(home, "fast-mode"), String(Date.now()));
  await new Promise((r) => setTimeout(r, 1600));
  await runPreStepHook(hooks, agent, state);
  check("C4 没有 off 档的模型：select 一次都没调",
        state.selectCalls.length === 0,
        "calls=" + JSON.stringify(state.selectCalls));
}

{
  // 老引擎路径同样要守：agent/request 不能改
  const { mod, home } = await loadPlugin(false);
  const { hooks, ctx } = makeCtx(null);
  await mod.apply(ctx);
  const { agent, state } = makeAgent(false, "xhigh");
  fs.writeFileSync(path.join(home, "fast-mode"), String(Date.now()));
  await new Promise((r) => setTimeout(r, 1600));
  const r = await runRequestHook(hooks, agent, state);
  check("C5 老引擎 + 不支持 off：effort 保持原值",
        r.cfg && r.cfg.reasoningEffort === "xhigh",
        JSON.stringify(r.cfg));
  check("C6 老引擎 + 不支持 off：不抛错", r.threw === null,
        r.threw ? String(r.threw.message) : "");
}

// ── C7-C8. 真 ctx 的 Proxy 语义（2026-11-13 真机整轮失败） ──────────────
//
// cordis 的 ctx 只放行 inject 声明过的服务名，访问别的名字**直接抛**。
// 插件里 `for (const c of [ctx, ctx && ctx.root, ctx && ctx.scope])` 的数组
// 字面量在 try 外面求值 → `ctx.scope` 一抛就把整个 agent/pre-step 钩子带崩
// → 每一轮都「本轮运行失败」。用户侧唯一线索是「思考调到 off 就能继续」，
// 因为 off 时压根不走 supportsOff。
{
  const { mod, home, tmp } = await loadPlugin(true);
  const { hooks, ctx } = makeCtx(undefined, true);   // 严格 Proxy
  await mod.apply(ctx);

  fs.writeFileSync(path.join(home, "fast-mode"), String(Date.now()));
  await new Promise((rr) => setTimeout(rr, 1600));

  const { agent, state } = makeAgent(true, "high");
  let threw = null;
  try {
    await runPreStepHook(hooks, agent, state);
  } catch (e) {
    threw = e;
  }

  check("C7 严格 ctx（未知属性会抛）下钩子不抛错", threw === null,
        threw ? "threw=" + String(threw.message) : "");
  // 严格 Proxy 下 `llm` 仍在白名单里，所以探测应当真的成功并关掉思考 ——
  // 这条同时证明 getLlm 换写法后**没有把正常路径一起废掉**（只修崩溃、不掉功能）。
  check("C8 严格 ctx 下仍能正常探测并关掉思考（功能没被修没）",
        state.selectCalls.length === 1 && state.selectCalls[0].reasoningEffort === "off",
        "selectCalls=" + JSON.stringify(state.selectCalls));

  fs.rmSync(tmp, { recursive: true, force: true });
}

// ── D. issue #118 回归：类名字面量变了、但契约还在 ───────────
//
// 旧判据只看 dsh-agent 里有没有 `var AgentModel = class` 这个字面量。
// 换 bundler / 换 minify 后类名写法一变，就会把「有硬契约的新引擎」误判成老引擎
// → 挂 agent/request → 引擎 prepareRequest 每步 throw → 整轮对话失败。
// 这一组用负对照证明：字面量变了但契约在时，仍必须挂 pre-step。

{
  const { mod, home, tmp } = await loadPlugin(true, {
    // 类还在，但不是旧判据要的那个字面量
    agentLiteral: "class AgentModel { constructor(){} }\nexport default AgentModel;\n",
    loopContract: true,
  });
  const { hooks, ctx } = makeCtx();
  await mod.apply(ctx);

  check("D1 类名字面量变了（class AgentModel）：仍挂 agent/pre-step",
        (hooks["agent/pre-step"] || []).length === 1,
        "hooks=" + Object.keys(hooks).filter((k) => !k.startsWith("__")).join(","));
  check("D2 类名字面量变了：仍不挂 agent/request（否则每步 throw）",
        (hooks["agent/request"] || []).length === 0,
        "agent/request 处理器数=" + (hooks["agent/request"] || []).length);

  const { agent, state } = makeAgent(true, "xhigh");
  fs.writeFileSync(path.join(home, "fast-mode"), String(Date.now()));
  await new Promise((rr) => setTimeout(rr, 1600));
  await runPreStepHook(hooks, agent, state);
  check("D3 类名字面量变了：fast 仍能关掉思考",
        state.selectCalls.length === 1 &&
          state.selectCalls[0].reasoningEffort === "off",
        "selectCalls=" + JSON.stringify(state.selectCalls));

  fs.rmSync(tmp, { recursive: true, force: true });
}

{
  // 更极端：连 AgentModel 这个词都探不到（模拟被内联/minify 掉），但契约在。
  // 此时必须「宁可不改也不能挂错钩子」—— 挂 agent/request 就是整轮失败。
  const { mod, tmp } = await loadPlugin(false, { loopContract: true });
  const { hooks, ctx } = makeCtx();
  await mod.apply(ctx);

  check("D4 只剩契约（探不到类名）：挂 agent/pre-step",
        (hooks["agent/pre-step"] || []).length === 1,
        "hooks=" + Object.keys(hooks).filter((k) => !k.startsWith("__")).join(","));
  check("D5 只剩契约：绝不挂 agent/request",
        (hooks["agent/request"] || []).length === 0,
        "agent/request 处理器数=" + (hooks["agent/request"] || []).length);

  fs.rmSync(tmp, { recursive: true, force: true });
}

{
  // 反向负对照：既没有类也没有契约（真·老引擎）→ 必须走 agent/request，
  // 证明上面两条不是「无脑挂 pre-step」造出来的假绿。
  const { mod, tmp } = await loadPlugin(false, { loopContract: false });
  const { hooks, ctx } = makeCtx();
  await mod.apply(ctx);

  check("D6 真·老引擎（无类无契约）：退回 agent/request",
        (hooks["agent/request"] || []).length === 1 &&
          (hooks["agent/pre-step"] || []).length === 0,
        "hooks=" + Object.keys(hooks).filter((k) => !k.startsWith("__")).join(","));

  fs.rmSync(tmp, { recursive: true, force: true });
}

for (const opts of [{ flat: true }, { unknown: true }, {}]) {
  const { mod, home, tmp } = await loadPlugin(true, { ...opts, loopContract: true });
  const { hooks, ctx } = makeCtx();
  fs.writeFileSync(path.join(home, "fast-mode"), "1");
  await mod.apply(ctx);
  const { agent, state } = makeAgent(true, "extra_high");
  const request = await runRequestHook(hooks, agent, state);
  check("E1 prepared effort is immutable " + JSON.stringify(opts), !request.threw, String(request.threw));
  await runPreStepHook(hooks, agent, state);
  check("E2 modern API selected off " + JSON.stringify(opts), state.selectCalls.length === 1);
  const decision = { kind: "enter", messages: [] };
  const result = await hooks["agent/pre-step"][0]?.({ agent: {} }, () => decision);
  check("E3 missing model leaves pre-step decision intact " + JSON.stringify(opts), result === decision);
  fs.rmSync(tmp, { recursive: true, force: true });
}

// ── E. 自保护：引擎有硬契约时，legacyHook 绝不改 effort ──────────────────
//
// 审查指出的真实缺口：新守卫此前没有任何覆盖。它真正挡住的是「有硬契约但探不到
// agent.model」——那时 fastSelectHook 回退到 legacyHook，而引擎在 prepareRequest
// 里对「pre-step 定死的 selection」与「request 瀑布改出来的配置」做严格相等断言，
// 于是每步都 throw、整轮对话失败。
//
// 做法：把 legacyHook 的实现片段在 vm 里跑起来，替换掉它依赖的几个纯函数，
// 断言「有契约 → 原样返回」「无契约 → 仍然关掉思考」。

{
  const legacyStart = SRC.indexOf("const legacyHook = async");
  const legacyEnd = SRC.indexOf("/**", legacyStart + 10);
  const legacySrc = SRC.slice(legacyStart, legacyEnd);
  check("E0 能截取到 legacyHook 实现片段", legacySrc.length > 100, "len=" + legacySrc.length);

  const vm = await import("node:vm");
  const runLegacy = async (hasContract) => {
    const code = [
      "const state = { hasContract: " + (hasContract ? "true" : "false") + ", warned: 0 };",
      "const isFast = () => true;",
      "const supportsOff = async () => true;",
      "const warnLegacyOnContractOnce = () => { state.warned += 1; };",
      "const hasHardContract = () => state.hasContract;",
      legacySrc.replace("const legacyHook =", "globalThis.__legacy ="),
      "globalThis.__state = state;",
    ].join("\n");
    const sandbox = { console };
    vm.runInNewContext(code, sandbox);
    return { fn: sandbox.__legacy, state: sandbox.__state };
  };

  const proposed = { provider: "deepseek", model: "deepseek-v4", reasoningEffort: "extra_high" };
  const a = await runLegacy(true);
  const outA = await a.fn(proposed, async () => proposed);
  check("E1 有硬契约：legacyHook 原样返回（不改 effort）",
        outA.reasoningEffort === "extra_high", JSON.stringify(outA));
  check("E2 有硬契约：只警告一次（不是每步都刷日志）", a.state.warned === 1,
        "warned=" + a.state.warned);

  const b = await runLegacy(false);
  const outB = await b.fn(proposed, async () => proposed);
  check("E3 无硬契约（真老引擎）：仍关掉思考（保护没把功能修没）",
        outB.reasoningEffort === "off", JSON.stringify(outB));
  check("E4 无硬契约：不该打「契约」警告", b.state.warned === 0, "warned=" + b.state.warned);
}

console.log("\n" + "-".repeat(44));
console.log(`通过 ${pass} / 失败 ${fail}`);
process.exit(fail ? 1 : 0);
