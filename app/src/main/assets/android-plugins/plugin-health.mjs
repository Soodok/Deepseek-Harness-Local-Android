/**
 * [dsh-android] profile 插件启动健康探针。
 *
 * 为什么必须在 Cordis 内观察：Loader 的 import 失败会被 Cordis 隔离，失败 entry
 * 可能没有 fiber，但进程仍能提供 HTTP，因此 Android 侧只检查端口无法判断工作区
 * host service 是否真的可用。探针等待 Loader 树收敛后检查服务注册表，再写一个短期
 * JSON marker，供 EngineSupervisor 在把 WebUI 暴露给用户前读取。
 *
 * marker 只用于诊断；探针不修改 profile、不停用包，有限且可回滚的恢复由 Android
 * 监督器执行。
 */
import fs from "node:fs";
import path from "node:path";

const name = "android-plugin-health";
const inject = ["loader"];
const REQUIRED_SERVICES = [
  "typert",
  "typertGateway",
  "directoryPicker",
  "directoryPickerController",
  "workspaceRegistry",
  "workspaceController",
  "webServer",
  "loader",
];
// `applyEntryPatches` 将 `name` 作为匹配守卫，而不是可赋值字段。
// 用户 patch 一旦改写关键行的 name，后续 Android overlay 无法仅按 id 恢复它。
// 将该行报告为 degraded，监督器才能隔离提供冲突 patch 的 bundle，避免继续提供
// 一个名义上存在、实际并非内置实现的 host service。
const CRITICAL_ROWS = {
  "typert": "@deepseek-ai/dsh-typert-registry",
  "typert-loader": "@deepseek-ai/dsh-typert-loader",
  "typert-gateway": "@deepseek-ai/dsh-api-gateway",
  // ⚠️ v1.4.8：这里**不能**写 "directory-picker"。Android overlay 现在是
  // 「禁用 base 的 directory-picker + insert 一条 android-directory-picker」，
  // 因为 patch 的 `name` 是匹配守卫而非可赋值字段（见 EngineConfig 里的详细说明）。
  // 原先写 "directory-picker": "...-browse" 会把那条已被禁用的 auto 行判成
  // "critical row must be browse"，probe 常年 degraded —— 而它自己校验的根本
  // 不是实际在跑的那一行。现在改为校验 insert 出来的新 id。
  "android-directory-picker": "@deepseek-ai/dsh-host-directory-picker-browse",
  // v1.4.10（用户反馈「工作区选不了外部文件夹，权限已给」）：picker 是**一对**
  // —— host 后端提供 directoryPicker 服务，client surface 提供界面控件
  // （它的 host 侧 apply() 是空的，唯一作用是让 browser bundle 被
  // dsh-client-modules 发现）。v1.4.8/v1.4.9 只挂了后端，服务在、界面不在，
  // 于是选择器根本弹不出来。这一行让探针能抓到这个不对称。
  "android-directory-picker-surface":
    "@deepseek-ai/dsh-client-ui-directory-picker-browse",
  "workspace": "@deepseek-ai/dsh-workspace",
  "workspace-controller": "@deepseek-ai/dsh-api-workspace-controller",
  "webserver": "@deepseek-ai/dsh-host-webserver",
  "storage-domain": "@deepseek-ai/dsh-storage-domain",
  "session-persistence-jsonl": "@deepseek-ai/dsh-session-persistence-jsonl",
};
// 只关联已有的失败行。服务缺失不能证明提供方或其所有依赖都加载失败；
// PluginRecovery 会按 failedEntries 的 id 或包名直接摘掉匹配的第三方 bundle。
const SERVICE_ROWS = {
  typert: [["typert", CRITICAL_ROWS.typert]],
  typertGateway: [["typert-gateway", CRITICAL_ROWS["typert-gateway"]], ["typert", CRITICAL_ROWS.typert]],
  directoryPicker: [
    ["android-directory-picker", CRITICAL_ROWS["android-directory-picker"]],
  ],
  directoryPickerController: [["workspace-controller", "@deepseek-ai/dsh-api-workspace-controller"]],
  workspaceRegistry: [
    ["workspace", CRITICAL_ROWS["workspace"]],
    ["storage-domain", CRITICAL_ROWS["storage-domain"]],
    ["session-persistence-jsonl", CRITICAL_ROWS["session-persistence-jsonl"]],
  ],
  workspaceController: [["workspace-controller", CRITICAL_ROWS["workspace-controller"]]],
  webServer: [["webserver", CRITICAL_ROWS.webserver]],
};
const MAX_WAIT_MS = 15000;
const POLL_MS = 250;

function markerPath() {
  const home = process.env.DSH_HOME || "";
  return home ? path.join(home, ".android-plugin-health.json") : "";
}

function safeGet(ctx, service) {
  try {
    return ctx.get(service);
  } catch {
    return void 0;
  }
}

/**
 * 取 loader 服务。⚠️ 不能写 `safeGet(ctx,"loader") || ctx.loader`：
 * Cordis 的 accessor 在 **context 已经 inactive**（引擎正在退出/重启）时会直接
 * throw「cannot get required service "loader" in inactive context」—— 而这句
 * 代码跑在 setInterval 的回调里，一旦抛出就是未捕获异常，整个引擎进程当场崩溃，
 * 监督器再拉起 → 再崩 → 无限重启循环（真机日志：engine.log 反复出现
 * `fatal uncaught exception ... plugin-health.mjs:219:50`）。这里统一 try/catch。
 */
function getLoader(ctx) {
  const viaGet = safeGet(ctx, "loader");
  if (viaGet) return viaGet;
  try {
    return ctx.loader;
  } catch {
    return void 0;
  }
}

// Preserve the active JSON root across an engine stop for offline maintenance.
// A profile can relocate storage; its source YAML is not the resolved config.
// Do not expose external absolute paths or credentials in the health report.
function recordChatStorage(ctx) {
  const home = process.env.DSH_HOME;
  if (!home || !path.isAbsolute(home)) return;
  const file = path.join(home, ".android-backup-storage.json");
  const temp = file + ".tmp-" + process.pid;
  let relative = null;
  try {
    const root = safeGet(ctx, "storage")?.backend?.get("json")?.root;
    if (typeof root === "string" && root.length) {
      const candidate = path.relative(home, path.resolve(root)).split(path.sep).join("/");
      if (candidate && candidate !== ".." && !candidate.startsWith("../") && !path.isAbsolute(candidate)) {
        relative = candidate;
      }
    }
  } catch { /* Unknown location: refuse a potentially stale default registry. */ }
  try {
    fs.writeFileSync(temp, JSON.stringify({ version: 1, path: relative }), { mode: 0o600 });
    // A root-mode engine and the app have different UIDs. The containing
    // directory is app-private; the marker contains no absolute path.
    if (process.getuid?.() === 0) fs.chmodSync(temp, 0o644);
    fs.renameSync(temp, file);
  } catch {
    try { fs.unlinkSync(temp); } catch {}
    console.error("[android-plugin-health] cannot record chat storage");
  }
}

function writeMarker(value) {
  const file = markerPath();
  if (!file) return;
  try {
    const temp = `${file}.tmp-${process.pid}`;
    // Root 模式下引擎由 uid 0 写 marker；0644 让 App uid 仍能读取诊断。
    // marker 不含凭证、会话内容或工作区文件名。
    fs.writeFileSync(temp, JSON.stringify(value) + "\n", { mode: 0o644 });
    // Android 进程的 umask 可能把 0644 收窄为 0600；Root 模式下 supervisor
    // 仍需读取这个无敏感信息 marker，因此显式恢复为其他用户可读。
    try { fs.chmodSync(temp, 0o644); } catch {}
    fs.renameSync(temp, file);
  } catch (error) {
    console.error(`[android-plugin-health] marker write failed: ${error?.message || error}`);
  }
}

/**
 * 提取 entry 的错误文本，并做两件事：
 *   ① **截断到 2KB** —— 完整 stack 可能带上整份配置，marker 会被 PluginRecovery
 *      拼进 engine.log，用户导出反馈时就外流了；
 *   ② **脱敏** —— 配置校验失败时的报错里可能带 apiKey/token 明文。
 * @param {unknown} error - Cordis 保存在 fiber 上的错误对象。
 * @returns {string} 安全、可写日志的错误摘要。
 */
function scrubError(error) {
  if (error == null) return "";
  const raw = String(error.stack || error.message || error);
  const masked = raw
    // 常见密钥形态：sk-xxx / ghp_xxx / 长十六进制
    .replace(/(?<![A-Za-z0-9])(sk|ghp|gho|ghs)[-_][A-Za-z0-9_-]{8,}/g, "$1_***")
    .replace(/(?<![A-Za-z0-9])[A-Fa-f0-9]{32,}(?![A-Za-z0-9])/g, "***")
    // key: "..." / token=...
    .replace(/((?:api[_-]?key|token|secret|password)["']?\s*[:=]\s*)(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s"',}]+)/gi, "$1***");
  return masked.length > 2048 ? masked.slice(0, 2048) + "…(truncated)" : masked;
}

/**
 * 目录选择器的**功能性**探测（issue #76）。
 *
 * 只做 `ctx.get("directoryPicker")` 是不够的：报告人的设备上探针 ok、网关却报
 * `directoryPickerController is unavailable`。两者能同时成立，因为网关是先
 * `resolveReceiverContext()` 拿子 context、再在那上面 get，而探针查的是根 context
 * —— 服务在根 context 里存在，不代表网关那条解析路径能取到它。
 *
 * 两版控制器都在 `capability()` 的返回值上调用 list/createDirectory，
 * 因此仅检查后端实例上的同名方法会漏报。这里不执行文件操作。
 *
 * @param {unknown} ctx - 宿主 context。
 * @returns {string} 空串（正常）或诊断文本。
 */
function probeDirectoryPicker(ctx) {
  const picker = safeGet(ctx, "directoryPicker");
  if (picker === void 0) return "";
  try {
    const capability = typeof picker.capability === "function" ? picker.capability() : void 0;
    if (capability === void 0) return "directoryPicker.capability() returned nothing (backend not applied?)";
    const kind = String(capability.kind || "");
    // task.md/§：Android 上永远是 browse（无 DISPLAY、无 zenity/kdialog）。
    // native 说明 overlay 没生效、base 的 auto 行还在跑 —— 这正是 #76 的形态。
    if (kind !== "browse") {
      return `directoryPicker capability is "${kind || "unknown"}" but Android needs "browse" (overlay not applied?)`;
    }
    for (const method of ["list", "createDirectory"]) {
      if (typeof capability[method] !== "function") {
        return `directoryPicker.capability() has no ${method}()`;
      }
    }
    return "";
  } catch (error) {
    return `directoryPicker probe failed: ${error?.message || error}`;
  }
}

/**
 * `directoryPickerController` 的**功能性**探测（issue #76 的第二半）。
 *
 * 上半 `probeDirectoryPicker()` 只验后端 `directoryPicker`；而报告人看到的报错原文是
 * `active Service "directoryPickerController" is unavailable` —— 那是 controller，
 * 是另一个对象。controller 由 `@deepseek-ai/dsh-api-workspace-controller` 提供，
 * 声明 `static inject = ["directoryPicker"]`：**后端缺失或抛错时 controller 根本不会
 * 被激活**，但它在根 context 里可能仍留着一个注册表占位，于是 `ctx.get()` 有值、
 * 网关 `resolveReceiverContext()` 之后却取不到。
 *
 * 后端的 browse 能力由 probeDirectoryPicker 单独检查。重复检查会把后端故障
 * 误归因给 workspace-controller。这里只看控制器接口，Android 不调用原生 pick。
 *
 * 返回空串表示正常；否则返回可直接写进 marker 的根因描述。
 *
 * @param {unknown} ctx - 宿主 context。
 * @returns {string} 空串（正常）或诊断文本。
 */
function probeDirectoryPickerController(ctx) {
  const controller = safeGet(ctx, "directoryPickerController");
  if (controller === void 0) return "";
  try {
    // 方法存在性：controller 是 class 实例，方法挂在原型上。
    for (const method of ["list", "createDirectory", "pick"]) {
      if (typeof controller[method] !== "function") {
        return `directoryPickerController has no ${method}() (not activated?)`;
      }
    }
    return "";
  } catch (error) {
    return `directoryPickerController probe failed: ${error?.message || error}`;
  }
}

function inspect(ctx, options = {}) {
  // timedOut=true 表示「等到超时仍有加载任务在跑」。此时未拿到 fiber 的 entry
  // 可能是**正在 import**，而不是加载失败 —— 必须区分，否则会把正常插件摘掉。
  const timedOut = options.timedOut === true;
  const loader = getLoader(ctx);
  const entries = loader && typeof loader.entries === "function" ? [...loader.entries()] : [];
  const failedEntries = [];
  const pendingEntries = [];
  const disabledEntries = [];
  for (const entry of entries) {
    if (entry.options?.group || entry.parent?.ctx?.fiber?.uid === null) continue;
    const row = {
      id: String(entry.options?.id || entry.id || ""),
      name: String(entry.options?.name || ""),
    };
    try {
      // 0.3 的 getter 会解析 !!js 及父级禁用状态，不能按表达式对象的真值判断。
      if (entry.disabled ?? entry.options?.disabled === true) {
        disabledEntries.push(row);
        continue;
      }
    } catch (error) {
      failedEntries.push({ ...row, error: scrubError(`disabled expression failed: ${error}`) });
      continue;
    }
    const { fiber } = entry;
    const state = fiber?.state;
    // dsh-app-boot: 0 pending, 1 loading, 2 active, 3 failed, 4 disposed, 5 unloading.
    const noImport = !fiber || state === 4;
    if ((timedOut && noImport) || state === 0 || state === 1 || state === 5) {
      pendingEntries.push(row);
      continue;
    }
    const problems = [];
    if (Object.hasOwn(CRITICAL_ROWS, row.id) && row.name !== CRITICAL_ROWS[row.id]) {
      problems.push(`critical row must be ${CRITICAL_ROWS[row.id]}`);
    }
    if (noImport) problems.push("failed to import");
    else if (state === 3 || (state === void 0 && fiber._error != null)) {
      problems.push(scrubError(fiber._error) || "plugin activation failed");
    }
    if (problems.length) failedEntries.push({ ...row, error: problems.join("; ") });
  }
  const missingServices = REQUIRED_SERVICES.filter((service) =>
    (service === "loader" ? loader : safeGet(ctx, service)) === void 0);
  for (const service of missingServices) {
    for (const [id, name] of SERVICE_ROWS[service] || []) {
      const failed = failedEntries.find((row) => row.id === id && row.name === name);
      if (failed) failed.error += `; required service ${service} is unavailable`;
    }
  }
  function reportProbe(service, problem) {
    if (!missingServices.includes(service)) missingServices.push(service);
    const [[id, name]] = SERVICE_ROWS[service];
    if (pendingEntries.some(row => row.id === id) || disabledEntries.some(row => row.id === id)) return;
    const existing = failedEntries.find(row => row.id === id);
    if (existing) existing.error = scrubError(`${existing.error}; ${problem}`);
    else failedEntries.push({ id, name, error: scrubError(problem) });
  }
  // v1.5.0（issue #76）：服务**在**注册表里也不代表能用。报告人的设备上探针 ok、
  // 网关却报 `directoryPickerController is unavailable` —— 两者能同时成立，因为
  // 探针只做 ctx.get()，网关是先 resolveReceiverContext 再在那上面 get。
  // 所以这里不管 service 是否 missing，都对 picker 做一次功能性探测。
  const pickerProblem = probeDirectoryPicker(ctx);
  if (pickerProblem) {
    reportProbe("directoryPicker", pickerProblem);
  }
  // 第二半（issue #76 原文报错涉及的对象）：controller 与后端是两个独立服务，
  // 后端正常不代表 controller 激活成功 —— 见 probeDirectoryPickerController 注释。
  const controllerProblem = probeDirectoryPickerController(ctx);
  if (controllerProblem) {
    reportProbe("directoryPickerController", controllerProblem);
  }
  const profile = safeGet(ctx, "profileContext");
  const bundles = Array.isArray(profile?.startedBundles) ? profile.startedBundles.map(String) : [];
  const marker = {
    version: 1,
    bootId: process.env.DSH_ANDROID_BOOT_ID || "",
    pid: process.pid,
    at: Date.now(),
    // 超时判定：仍处于加载中的 entry 不算失败（见 inspect 顶部说明）。
    // timedOut 只用于诊断与日志，不参与 ok —— 否则慢设备永远报 degraded。
    timedOut,
    pendingEntries,
    disabledEntries,
    ok: missingServices.length === 0 && failedEntries.length === 0,
    missingServices,
    failedEntries,
    bundles,
  };
  if (!missingServices.includes("workspaceRegistry")) recordChatStorage(ctx);
  writeMarker(marker);
  if (!marker.ok) {
    console.error(
      `[android-plugin-health] profile is degraded: missing=${missingServices.join(",") || "none"} ` +
        `failed=${failedEntries.map((entry) => `${entry.id}:${entry.name}`).join(",") || "none"}`,
    );
  }
  return marker;
}

function apply(ctx) {
  const started = Date.now();
  let finished = false;
  let retryAt = 0;
  let timer;
  const check = () => {
    if (finished) return;
    try {
      if (retryAt && Date.now() < retryAt) return;
      const loader = getLoader(ctx);
      const tasks = loader && typeof loader.getTasks === "function" ? loader.getTasks() : [];
      const elapsed = Date.now() - started;
      // 仍在加载中且没超时 → 继续等。
      if (tasks.length > 0 && elapsed < MAX_WAIT_MS) return;
      // ⚠️ v1.4.6 关键修复（用户反馈「装了插件重启显示加载失败」）：
      // 原来超时后**无条件** inspect，而 Cordis 的 Entry.fiber 是在 `await import()`
      // **成功之后**才赋值的 —— import 期间的 entry 看起来就是「fiber 未定义 = 失败」。
      // 于是：慢设备上某个正常插件 import 超过 15 秒 → 被判失败 → 监督器摘掉它 →
      // 用户看到「插件加载失败」，重装又好了（因为第二次加载更快/有缓存）。
      //
      // 现在超时后仍然 inspect（报告当前状态），但**标记 timedOut 并跳过失败判定**：
      // 未完成的 entry 归入 pending，由 PluginRecovery 忽略，绝不据此隔离插件。
      const timedOut = tasks.length > 0;
      // Slow imports can outlive the first marker. Refresh only while there
      // is unresolved evidence, and stop all timers after the recovery window.
      if (timedOut && retryAt && elapsed < 60000) {
        retryAt = Date.now() + 2000;
        return;
      }
      const marker = inspect(ctx, { timedOut });
      if ((timedOut || !marker.ok) && elapsed < 60000) {
        retryAt = Date.now() + 3000;
        return;
      }
      finished = true;
      if (timer !== void 0) clearInterval(timer);
    } catch (error) {
      // 兜底：探针跑在定时器回调里，任何未捕获异常都会直接带崩引擎进程
      // （→ 监督器重启 → 再崩 → 无限重启循环）。这里吞掉并只写日志。
      finished = true;
      if (timer !== void 0) clearInterval(timer);
      console.error(`[android-plugin-health] check aborted: ${error?.message || error}`);
    }
  };
  timer = setInterval(check, POLL_MS);
  check();
  return () => {
    finished = true;
    if (timer !== void 0) clearInterval(timer);
  };
}

export { apply, inject, name };
