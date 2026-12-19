import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtemp, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import test from "node:test";

const lib = process.env.DSH_TEST_LIB;
const script = new URL("../main/assets/standalone-sign-in.mjs", import.meta.url);

// Only the external platform is simulated. The official services perform the
// callback validation, exchange, record commit and next-process read.
const platform = `
const realFetch = globalThis.fetch;
globalThis.fetch = async (url, options) => {
  const method = new URL(url).pathname.split("/").pop();
  const body = JSON.parse(options.body);
  let data;
  if (method === "auth_init") {
    const dest = new URL(body.redirect_uri);
    if (dest.hostname !== "127.0.0.1" || !dest.port || dest.pathname !== "/oauth/callback") throw Error();
    data = {authorize_id:"example", authorize_url:"https://platform.deepseek.com/dsh/authorize?demo=1", expires_in:60};
    if (process.env.TEST_FLOW === "complete") setTimeout(async () => {
      dest.searchParams.set("state", body.state);
      dest.searchParams.set("code", "synthetic-code");
      await realFetch(dest, {redirect:"manual"});
    }, 120);
  } else if (method === "auth_exchange" && body.code === "synthetic-code") {
    data = {token:"synthetic-grant",authorized_url:"https://platform.deepseek.com/dsh/authorized"};
  } else if (method === "auth_cancel") data = {};
  else throw Error();
  return Response.json({code:0,data:{biz_code:0,biz_data:data}});
};
`;

async function attempt(home, flow) {
  const source = await readFile(script, "utf8");
  const child = spawn(process.execPath,
    ["--input-type=module", "--eval", platform + source, "zh", "1.0.0"], {
      cwd: lib, windowsHide: true, timeout: 10000,
      env: { SYSTEMROOT: process.env.SYSTEMROOT, DSH_HOME: home, HOME: home, USERPROFILE: home, TEST_FLOW: flow },
    });
  const done = once(child, "exit");
  const events = [];
  child.stderr.resume();
  try {
    for await (const line of createInterface({ input: child.stdout })) {
      assert.ok(!line.includes("synthetic-grant") && !line.includes("synthetic-code"));
      const event = JSON.parse(line);
      events.push(event.type);
      if (event.type === "browser") {
        assert.equal(new URL(event.url).origin, "https://platform.deepseek.com");
        if (flow === "cancel") child.stdin.end();
      }
    }
    assert.equal((await done)[0], 0);
    return events;
  } finally {
    if (child.exitCode == null) child.kill();
  }
}

test("standalone sign-in uses the official store without a chat engine", { skip: !lib }, async () => {
  const home = await mkdtemp(join(tmpdir(), "account-fixture-"));
  assert.deepEqual(await attempt(home, "cancel"), ["browser", "cancelled"]);
  assert.deepEqual(await attempt(home, "complete"), ["browser", "stored"]);
  assert.deepEqual(await attempt(home, "existing"), ["existing"]);
});
