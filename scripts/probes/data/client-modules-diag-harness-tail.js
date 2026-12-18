const rows = bootInjections({ batches: [] });
const queueSrc = rows[0].text;

// globals 用描述符表：普通值直接挂；throwing 的真值定义成「一读就抛」的 getter。
// 这样探针环境的构造本身不会被炸（Object.assign 会提前求值 getter —— 第一版就栽在这）。
function boot(globals) {
  const sandbox = { window: {} };
  for (const name of Object.keys(globals)) {
    const desc = globals[name];
    if (desc && desc.throwing) {
      Object.defineProperty(sandbox, name, {
        configurable: true,
        enumerable: true,
        get: function () { throw new Error(name + " unavailable"); },
      });
    } else {
      sandbox[name] = desc;
    }
  }
  const ctx = vm.createContext(sandbox);
  vm.runInContext(queueSrc, ctx);
  return ctx.window.__ModuleLoader__;
}

function probe(globals) {
  const loader = boot(globals);
  try {
    loader.create({});
    return { thrown: false, message: null, name: null };
  } catch (error) {
    return { thrown: true, message: String((error && error.message) || error), name: String(error && error.name) };
  }
}

const HEALTHY = {
  document: {
    querySelectorAll: function () {
      return [
        { getAttribute: function (n) { return n === "src" ? "/plugins/market/client.js" : null; } },
        { getAttribute: function (n) { return n === "src" ? "https://example.test/other.js" : null; } },
      ];
    },
  },
  performance: {
    getEntriesByType: function (type) {
      if (type !== "resource") return [];
      return [
        { name: "http://127.0.0.1:54320/client-modules/client.js", responseStatus: 404, duration: 12.6 },
        { name: "http://127.0.0.1:54320/app.js", responseStatus: 200, duration: 3 },
      ];
    },
  },
  navigator: { serviceWorker: { controller: { state: "activated" } } },
};

const NO_TAGS = {
  document: {
    querySelectorAll: function () {
      return [{ getAttribute: function (n) { return n === "src" ? "https://example.test/other.js" : null; } }];
    },
  },
  performance: {
    getEntriesByType: function () {
      return [{ name: "http://127.0.0.1:54320/client-modules/client.js", duration: 41.2 }];
    },
  },
  navigator: { serviceWorker: { controller: null } },
};

const NO_SW_SUPPORT = {
  document: { querySelectorAll: function () { return []; } },
  performance: { getEntriesByType: function () { return []; } },
  navigator: { serviceWorker: null },
};

// 三个探针全在「读到的瞬间」炸：document / performance / navigator 都是 throwing getter。
const HOSTILE = {
  document: { throwing: true },
  performance: { throwing: true },
  navigator: { throwing: true },
};

const out = {};
out.healthy = probe(HEALTHY);
out.no_tags = probe(NO_TAGS);
out.no_sw = probe(NO_SW_SUPPORT);
out.hostile = probe(HOSTILE);
out.bare = probe({});

// 命中的正路不能被诊断分支吞掉：队列里真有这个 id 时 create 必须正常返回。
out.happy = (function () {
  const loader = boot({});
  loader.load({
    id: CLIENT_MODULES_ID,
    factory: function () {
      return {
        createClientModuleSystem: function (host, registration) { return { ok: true, id: registration.id }; },
        apply: function () {},
      };
    },
  });
  try {
    return { thrown: false, result: loader.create({}) };
  } catch (error) {
    return { thrown: true, message: String((error && error.message) || error) };
  }
})();

out.queue_has_backtick = queueSrc.indexOf(String.fromCharCode(96)) !== -1;
console.log(JSON.stringify(out));
