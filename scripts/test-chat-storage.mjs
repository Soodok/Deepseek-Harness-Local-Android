// Run the actual health entry point with the same backend shape as DSH 0.3.0-rc.4.
// All filesystem effects stay inside a temporary DSH_HOME.
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { apply } from "../app/src/main/assets/android-plugins/plugin-health.mjs";

const home = fs.mkdtempSync(path.join(os.tmpdir(), "chat-storage-"));
const original = process.env.DSH_HOME;
process.env.DSH_HOME = home;
const file = path.join(home, ".android-backup-storage.json");
function snapshot(root) {
  const services = {
    loader: { getTasks: () => [], entries: () => [] },
    directoryPicker: { capability: () => ({ kind: "browse", list() {}, createDirectory() {} }) },
    directoryPickerController: { list() {}, createDirectory() {}, pick() {} },
    storage: { backend: { get(name) {
      assert.equal(name, "json");
      return { root };
    } } },
  };
  const stop = apply({ get: key => services[key] ?? {} });
  stop();
  const health = JSON.parse(fs.readFileSync(path.join(home, ".android-plugin-health.json"), "utf8"));
  assert.equal(health.ok, true);
  assert.equal(JSON.stringify(health).includes(home), false);
  return JSON.parse(fs.readFileSync(file, "utf8"));
}

after(() => {
  if (original === undefined) delete process.env.DSH_HOME;
  else process.env.DSH_HOME = original;
  fs.rmSync(home, { recursive: true, force: true });
});

test("default location stays relative to DSH_HOME", () => {
  assert.deepEqual(snapshot(path.join(home, "storages")), { version: 1, path: "storages" });
});
test("relocated workspace root replaces the preceding marker", () => {
  assert.deepEqual(snapshot(path.join(home, "custom", "json")), { version: 1, path: "custom/json" });
});
test("unknown or external storage invalidates the previous path", () => {
  for (const location of [path.dirname(home), home, undefined, ""]) {
    assert.deepEqual(snapshot(location), { version: 1, path: null });
  }
});
