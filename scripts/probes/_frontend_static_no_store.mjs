#!/usr/bin/env node
/**
 * _test_frontend_static_no_store.py 的语义执行器。
 *
 * 关键设计：**不手抄** serveStatic。用 braces 截取「补丁后 index.js 里的
 * serveStatic 源码」，套进 new Function，构造假环境（假 readFile /
 * renderIndex / createHash / STATIC_MISS_CODES / distRoot / distIndex / Response）
 * 后真跑一遍，断言响应头。
 *
 * 用法: node _frontend_static_no_store.mjs <patched-js-file> <beta36|legacy>
 *
 * 为什么必须真跑：文本替换「看起来改了」不等于「行为改对了」。旧形态真正要
 * 验证的是「只给 index 响应加 no-store、静态资源一字不动」——静态的 .html
 * 文件与首页共用 HTML_MIME，任何用 MIME 判首页的写法都会在这里露馅。
 */

import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { posix as p } from "node:path";

const [file, shape] = process.argv.slice(2);
if (!file || (shape !== "beta36" && shape !== "legacy")) {
  console.error("usage: node _frontend_static_no_store.mjs <patched-js-file> <beta36|legacy>");
  process.exit(2);
}

let pass = 0;
let fail = 0;
function check(name, ok, detail) {
  if (ok) {
    console.log("PASS  " + name);
    pass++;
  } else {
    console.log("FAIL  " + name + (detail ? "  [" + detail + "]" : ""));
    fail++;
  }
}

// ── 1. braces 截取 serveStatic 函数源码 ─────────────────────────────────
const text = readFileSync(file, "utf8");
const start = text.indexOf("async function serveStatic(");
if (start < 0) {
  console.log("FAIL  serveStatic exists in the patched file");
  console.log("\n0 passed, 1 failed");
  process.exit(1);
}
let depth = 0;
let seen = false;
let end = -1;
for (let i = text.indexOf("{", start); i < text.length; i++) {
  const c = text[i];
  if (c === "{") { depth++; seen = true; }
  else if (c === "}") {
    depth--;
    if (seen && depth === 0) { end = i + 1; break; }
  }
}
if (end < 0) {
  console.log("FAIL  serveStatic braces balance");
  console.log("\n0 passed, 1 failed");
  process.exit(1);
}
const src = text.slice(start, end);
check("serveStatic extracted by braces", src.startsWith("async function serveStatic("));

// 也要确认补丁标记真的落在这段源码里（防止「标记在别处、函数没改」）。
check("no-store marker landed inside serveStatic",
      shape === "beta36" ? src.includes("cache-control") && src.includes("no-store")
                         : src.includes("indexResponse") && src.includes("no-store"),
      src.slice(0, 160).replace(/\n/g, " | "));

// ── 2. 组装假环境 ───────────────────────────────────────────────────────
const DIST_ROOT = "/dist";
const DIST_INDEX = "/dist/index.html";
const HTML_MIME = "text/html; charset=utf-8";
const MIME = {
  ".html": HTML_MIME,
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".svg": "image/svg+xml",
  ".json": "application/json",
};
const STATIC_MISS_CODES = new Set(["ENOENT", "EISDIR", "ENOTDIR"]);

const INDEX_HTML = "<html><head><title>dsh</title></head><body>SPA</body></html>";
const STATIC_FILE_TEXT = "body{color:#111}";
const OTHER_HTML = "<html><body>docs</body></html>";

/** 假 readFile：index.html 支持 utf8 读成字符串；其余返回 Buffer。 */
function fakeReadFile(path, opts) {
  const asText = typeof opts === "string" ? opts === "utf8" : (opts && opts.encoding === "utf8");
  if (path === DIST_INDEX) {
    if (asText) return Promise.resolve(INDEX_HTML);
    return Promise.resolve(Buffer.from(INDEX_HTML));
  }
  if (path === DIST_ROOT + "/other.html") return Promise.resolve(Buffer.from(OTHER_HTML));
  if (path === DIST_ROOT + "/assets/app.css") return Promise.resolve(Buffer.from(STATIC_FILE_TEXT));
  if (path === DIST_ROOT + "/assets/app.js") return Promise.resolve(Buffer.from("console.log(1)"));
  const err = new Error("ENOENT: no such file, open '" + path + "'");
  err.code = "ENOENT";
  return Promise.reject(err);
}

/** 假 renderIndex：两种形态签名不同，统一接受可选入参。 */
function fakeRenderIndex(html) {
  const raw = html === undefined ? INDEX_HTML : html;
  return raw.replace(/<head>/i, '<head><base href="./">');
}

// 两种形态的放行信号不同：新形态「返回 undefined = 放行」（返回 Response 即拒绝），
// 旧形态「返回真值 = 放行」。假 authorizeIndex 必须按形态给对信号，否则首页分支
// 会在鉴权处直接 return —— 那是鉴权语义，不是本次补丁要测的东西。
function fakeAuthorize() { return shape === "beta36" ? undefined : true; }

function buildFakeRes() {
  return {
    status: undefined,
    headers: undefined,
    body: undefined,
    writeHead(status, headers) { this.status = status; this.headers = headers || {}; },
    end(body) { this.body = body; },
  };
}

// ── 3. new Function 装配 ────────────────────────────────────────────────
// 参数名必须与源码里引用的自由变量一致。
const factory = new Function(
  "readFile", "renderIndex", "createHash", "STATIC_MISS_CODES", "HTML_MIME", "MIME",
  "resolve", "normalize", "join", "extname", "sep", "bytesBody", "Response",
  src + "\nreturn serveStatic;",
);

const serveStatic = factory(
  fakeReadFile,
  fakeRenderIndex,
  createHash,
  STATIC_MISS_CODES,
  HTML_MIME,
  MIME,
  p.resolve,
  p.normalize,
  p.join,
  p.extname,
  p.sep,
  (bytes) => new Response(Buffer.from(bytes)),
  Response,
);

/** 归一化调用：新形态收 request 对象，旧形态收 pathname + res。 */
async function request(pathname, opts = {}) {
  const method = opts.method || "GET";
  const ifNoneMatch = opts.ifNoneMatch || null;
  if (shape === "beta36") {
    const req = {
      url: "http://localhost" + pathname,
      method,
      headers: { get: (k) => (k.toLowerCase() === "if-none-match" ? ifNoneMatch : null) },
    };
    const res = await serveStatic(req, DIST_ROOT, DIST_INDEX, fakeAuthorize, fakeRenderIndex);
    const headers = {};
    if (res && res.headers) res.headers.forEach((v, k) => { headers[k.toLowerCase()] = v; });
    return { status: res ? res.status : undefined, headers };
  }
  const res = buildFakeRes();
  await serveStatic(pathname, res, DIST_ROOT, DIST_INDEX, fakeAuthorize, fakeRenderIndex);
  const headers = {};
  for (const [k, v] of Object.entries(res.headers || {})) headers[k.toLowerCase()] = v;
  return { status: res.status, headers };
}

// ── 4. 断言 ────────────────────────────────────────────────────────────
const root = await request("/");
check("index (/): status 200", root.status === 200, String(root.status));
check("index (/): cache-control is no-store",
      root.headers["cache-control"] === "no-store", JSON.stringify(root.headers));

const idx = await request("/index.html");
check("index (/index.html): cache-control is no-store",
      idx.headers["cache-control"] === "no-store", JSON.stringify(idx.headers));

const head = await request("/", { method: "HEAD" });
check("index HEAD: cache-control is no-store",
      head.headers["cache-control"] === "no-store", JSON.stringify(head.headers));

const css = await request("/assets/app.css");
check("static css: status 200", css.status === 200, String(css.status));
check("static css: cache-control is NOT no-store",
      css.headers["cache-control"] !== "no-store", JSON.stringify(css.headers));
check("static css: content-type is text/css",
      css.headers["content-type"] === MIME[".css"], JSON.stringify(css.headers));

if (shape === "beta36") {
  // 新形态静态分支必须完整保留 no-cache + 弱 ETag。
  check("static css: cache-control stays no-cache",
        css.headers["cache-control"] === "no-cache", JSON.stringify(css.headers));
  check("static css: etag is a weak validator",
        typeof css.headers["etag"] === "string" && css.headers["etag"].startsWith('W/"'),
        JSON.stringify(css.headers["etag"]));
  const notModified = await request("/assets/app.css", { ifNoneMatch: css.headers["etag"] });
  check("static css: matching If-None-Match answers 304", notModified.status === 304,
        String(notModified.status));
} else {
  // 旧形态资源本来就没有 etag；不要求它，但绝不能冒出 no-store。
  check("static css: has no etag (legacy baseline)", css.headers["etag"] === undefined,
        JSON.stringify(css.headers["etag"]));
}

// 关键负向守卫：静态的另一个 .html 与首页共用 HTML_MIME。
// 任何「用 MIME 判首页」的写法都会把 no-store 泼到它身上 —— 那不是首页。
const otherHtml = await request("/other.html");
check("static other.html: status 200", otherHtml.status === 200, String(otherHtml.status));
check("static other.html: cache-control is NOT no-store (MIME must not gate this)",
      otherHtml.headers["cache-control"] !== "no-store", JSON.stringify(otherHtml.headers));
check("static other.html: content-type is HTML",
      otherHtml.headers["content-type"] === HTML_MIME, JSON.stringify(otherHtml.headers));

const missing = await request("/assets/nope.css");
check("missing static: status 404", missing.status === 404, String(missing.status));

console.log("\n" + pass + " passed, " + fail + " failed");
process.exit(fail ? 1 : 0);
