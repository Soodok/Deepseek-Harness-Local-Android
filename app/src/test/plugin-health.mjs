// node --test app/src/test/plugin-health.mjs
// Optional: DSH_TEST_SCOPE points to the engine's node_modules/@deepseek-ai.
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";
import { apply } from "../main/assets/android-plugins/plugin-health.mjs";

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), "dsh-plugin-health-"));
  const env = process.env;
  process.env = { HOME: dir, USERPROFILE: dir, DSH_HOME: dir, DSH_ANDROID_BOOT_ID: "fixture" };
  t.after(() => {
    process.env = env;
    rmSync(dir, { recursive: true, force: true });
  });
  return dir;
}

function probe(t, entries, overrides = {}, busy = false, dir = fixture(t)) {
  const services = {
    loader: { entries: () => entries, getTasks: () => busy ? [Promise.resolve()] : [] },
    profileContext: { startedBundles: ["@demo/bundle"] },
    typert: {}, typertGateway: {}, webServer: {}, workspaceRegistry: {}, workspaceController: {},
    directoryPicker: { capability: () => ({ kind: "browse", list() {}, createDirectory() {} }) },
    directoryPickerController: { list() {}, createDirectory() {}, pick() {} },
    ...overrides,
  };
  if (busy) {
    let clock = 0;
    t.mock.method(Date, "now", () => clock += 16000);
  }
  const stop = apply({ get: name => services[name] });
  stop();
  const file = join(dir, ".android-plugin-health.json");
  assert.ok(existsSync(file), "one bad entry must not prevent writing the marker");
  const marker = JSON.parse(readFileSync(file, "utf8"));
  assert.equal(marker.bootId, "fixture");
  assert.deepEqual(marker.bundles, ["@demo/bundle"]);
  return marker;
}

const workspace = { id: "workspace", name: "@deepseek-ai/dsh-workspace" };
const controller = { id: "workspace-controller", name: "@deepseek-ai/dsh-api-workspace-controller" };
const ids = rows => rows.map(row => row.id);

test("a slow loader can replace a provisional marker without another boot", t => {
  const dir = fixture(t);
  let clock = 0, busy = true, tick;
  t.mock.method(Date, "now", () => clock);
  t.mock.method(globalThis, "setInterval", fn => { tick = fn; return 42; });
  t.mock.method(globalThis, "clearInterval", () => {});
  const services = {
    loader: { entries: () => [], getTasks: () => busy ? [1] : [] },
    typert: {}, typertGateway: {}, webServer: {}, workspaceController: {},
    directoryPicker: { capability: () => ({ kind: "browse", list() {}, createDirectory() {} }) },
    directoryPickerController: { list() {}, createDirectory() {}, pick() {} },
  };
  const stop = apply({ get: name => services[name] });
  const read = () => JSON.parse(readFileSync(join(dir, ".android-plugin-health.json"), "utf8"));
  clock = 16000;
  tick();
  assert.equal(read().timedOut, true);
  busy = false;
  services.workspaceRegistry = {};
  clock += 3000;
  tick();
  assert.equal(read().timedOut, false);
  assert.equal(read().ok, true);
  stop();
});

test("disabled rows are diagnostic only, even with a different critical name", t => {
  const m = probe(t, [
    { options: { ...workspace, name: "inactive" }, disabled: true },
    { options: { id: "preflight", name: "blocked", disabled: true } },
    { options: { id: "group", group: true } },
    { options: { id: "expr", disabled: { __jsExpr: "false" } }, disabled: false, fiber: { state: 2 } },
  ]);
  assert.equal(m.ok, true);
  assert.deepEqual(ids(m.disabledEntries), ["workspace", "preflight"]);
  assert.deepEqual(m.failedEntries, []);
});

test("timeout never reclassifies unfinished imports or pending dependencies as failures", t => {
  const m = probe(t, [
    { options: workspace },
    { options: controller, fiber: { state: 0 } },
    { options: { id: "busy" }, fiber: { state: 1 } },
  ], { workspaceRegistry: undefined, workspaceController: undefined }, true);
  assert.equal(m.timedOut, true);
  assert.deepEqual(m.failedEntries, []);
  assert.deepEqual(ids(m.pendingEntries), ["workspace", "workspace-controller", "busy"]);
});

test("missing services do not blame unrelated active dependencies or disabled rows", t => {
  const m = probe(t, [
    { options: workspace, disabled: true },
    { options: { id: "storage-domain", name: "@deepseek-ai/dsh-storage-domain" }, fiber: { state: 2 } },
    { options: controller, fiber: { state: 0 } },
  ], { workspaceRegistry: undefined, workspaceController: undefined });
  assert.equal(m.ok, false);
  assert.deepEqual(m.missingServices, ["workspaceRegistry", "workspaceController"]);
  assert.deepEqual(m.failedEntries, []);
  assert.deepEqual(ids(m.pendingEntries), ["workspace-controller"]);
});

test("an import error, a failed fiber and a disposed import have useful distinct records", t => {
  const m = probe(t, [
    { options: { id: "import", name: "absent" } },
    { options: { id: "init", name: "bad" }, fiber: { state: 3, _error: "bad token=fixture-secret" } },
    { options: { id: "disposed", name: "old" }, fiber: { state: 4 }, parent: { ctx: { fiber: { uid: 1 } } } },
    { options: { id: "gone" }, parent: { ctx: { fiber: { uid: null } } } },
  ]);
  assert.equal(m.ok, false);
  assert.deepEqual(m.missingServices, []);
  assert.deepEqual(ids(m.failedEntries), ["import", "init", "disposed"]);
  assert.match(m.failedEntries[0].error, /import/i);
  assert.match(m.failedEntries[1].error, /bad token=\*\*\*/);
  assert.match(m.failedEntries[2].error, /disposed|import/i);
});

test("a throwing disabled expression does not suppress other errors", t => {
  const m = probe(t, [
    { options: { id: "expr" }, get disabled() { throw Error("bad expression"); } },
    { options: workspace, fiber: { state: 3, _error: Error("invalid storage") } },
  ], { workspaceRegistry: undefined });
  assert.deepEqual(ids(m.failedEntries), ["expr", "workspace"]);
  assert.match(m.failedEntries[0].error, /disabled.*bad expression/i);
  assert.match(m.failedEntries[1].error, /invalid storage/);
});

test("picker probe errors and quoted configuration values are scrubbed", t => {
  const m = probe(t, [
    { options: { id: "bad" }, fiber: { state: 3, _error: Error('{"apiKey":"fixture-private"}') } },
  ], { directoryPicker: { capability() { throw Error("token=fixture-secret"); } } });
  assert.equal(m.ok, false);
  assert.ok(m.missingServices.includes("directoryPicker"));
  assert.doesNotMatch(JSON.stringify(m), /fixture-(secret|private)/);
});

test("a missing backend does not turn a working controller into a failed plugin", t => {
  const m = probe(t, [{ options: controller, fiber: { state: 2 } }], { directoryPicker: undefined });
  assert.deepEqual(m.missingServices, ["directoryPicker"]);
  assert.deepEqual(m.failedEntries, []);
});

test("a throwing browse backend does not implicate the controller plugin", t => {
  const m = probe(t, [{ options: controller, fiber: { state: 2 } }], {
    directoryPicker: { capability() { throw Error("backend failure"); } },
  });
  assert.deepEqual(ids(m.failedEntries), ["android-directory-picker"]);
  assert.match(m.failedEntries[0].error, /backend failure/);
});

test("a picker method on the instance cannot replace a missing capability method", t => {
  const m = probe(t, [], {
    directoryPicker: { capability: () => ({ kind: "browse", list() {} }), list() {}, createDirectory() {} },
  });
  assert.deepEqual(m.missingServices, ["directoryPicker"]);
  assert.match(m.failedEntries[0].error, /createDirectory/);
});

test("an enabled critical substitution is reported just once", t => {
  const m = probe(t, [{ options: { ...workspace, name: "unexpected" }, fiber: { state: 3 } }]);
  assert.equal(m.ok, false);
  assert.deepEqual(ids(m.failedEntries), ["workspace"]);
  assert.match(m.failedEntries[0].error, /critical row/);
});

const scope = process.env.DSH_TEST_SCOPE;
test("real Cordis: patched-out auto, browse, pending dependency and rejected activation", {
  skip: !scope && "set DSH_TEST_SCOPE to run with a local engine",
}, async t => {
  const dir = fixture(t);
  const load = pkg => import(pathToFileURL(join(scope, pkg, "lib/index.js")).href);
  const { Context } = await load("cordis");
  const { Loader } = await load("cordis-plugin-loader");
  const { applyEntryPatches } = await load("cordis-plugin-include");
  const ctx = new Context();
  const fiber = ctx.plugin(Loader);
  await fiber.await();
  try {
    const loader = ctx.get("loader");
    loader.builtins.waiting = { inject: ["delayed"], apply() {} };
    loader.builtins.bad = { apply() { throw Error("fixture failed"); } };
    const result = applyEntryPatches([
      { id: "directory-picker", name: "@deepseek-ai/dsh-host-directory-picker-auto" },
    ], [
      { id: "directory-picker", disabled: true },
      { insert: [
        { id: "android-directory-picker", name: "@deepseek-ai/dsh-host-directory-picker-browse" },
        { id: "wait", name: "cordis:waiting" },
        { id: "bad", name: "cordis:bad" },
      ] },
    ]);
    for (const row of result.data ?? result) await loader.create(row);
    await loader.await();
    const directoryPicker = ctx.get("directoryPicker");
    assert.equal(directoryPicker.capability().kind, "browse");
    const m = probe(t, [], { loader, directoryPicker }, false, dir);
    assert.deepEqual(ids(m.disabledEntries), ["directory-picker"]);
    assert.deepEqual(ids(m.pendingEntries), ["wait"]);
    assert.deepEqual(ids(m.failedEntries), ["bad"]);
    assert.match(m.failedEntries[0].error, /fixture failed/);
    assert.deepEqual(m.missingServices, []);
  } finally {
    await fiber.dispose();
  }
});
