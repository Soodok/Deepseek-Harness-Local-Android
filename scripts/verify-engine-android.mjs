// Exercise the shipped JS on the build host. The ELF check is separate.
import assert from "node:assert/strict"
import fs from "node:fs/promises"
import { existsSync } from "node:fs"
import { createRequire } from "node:module"
import os from "node:os"
import path from "node:path"
import { pathToFileURL } from "node:url"

const [root, expectedVersion] = process.argv.slice(2)
assert(root && expectedVersion, "usage: node scripts/verify-engine-android.mjs EXTRACTED_ROOT VERSION")
const modules = path.resolve(root, "lib/node_modules")
const load = createRequire(path.join(modules, "probe.cjs"))
const dsh = load("./@deepseek-ai/dsh/package.json")
assert.equal(dsh.version, expectedVersion)
const fromBundle = name => import(pathToFileURL(load.resolve("@deepseek-ai/" + name)))
// Only older staged 0.3 engines may predate these checks. 0.4 alphas inherit all of them.
const rc = Number(/^0\.3\.0-rc\.(\d+)$/.exec(dsh.version)?.[1])
const is04 = dsh.version.startsWith("0.4.")
const sinceRc = n => is04 || rc >= n
// Validate saved profiles against the schema in the actual shipped dependency.
// Older manually staged engines can still intentionally reject this field.
if (sinceRc(2)) {
  const { AgentLoop } = await fromBundle("dsh-agent-loop")
  for (const agents of [null, [], [{ id: "legacy" }]]) {
    const config = AgentLoop.Config({ agents, maxParallelToolCalls: 4 })
    assert.equal(config.maxParallelToolCalls.get(), 4)
  }
  assert.throws(() => AgentLoop.Config({ agents: [], maxParallelToolCalls: 0 }))
  console.log("Legacy agents accepted and parallel-call limit validated")
}
assert(!existsSync(path.join(modules, "@deepseek-ai/dsh-cua-windows/native/bin/win-x64")),
  "Windows helper should not ship in Android runtime")
// rc.3 defaults Computer Use on for desktop. Evaluate the packaged Web profile
// with its own loader so an accidental change to Android admission fails CI.
if (sinceRc(3)) {
  const { parseEntryYaml } = await fromBundle("cordis-plugin-include")
  const { interpolate } = await fromBundle("cordis-plugin-loader")
  const patch = await fs.readFile(load.resolve("@deepseek-ai/dsh-web-app/cua.patch.yml"), "utf8")
  const entries = parseEntryYaml(patch).flatMap(row => row.insert ?? [])
  const providers = entries.find(entry => entry.id === "cua-runtime").config
  const disabled = (id, platform) => {
    const entry = [...entries, ...providers].find(row => row.id === id)
    assert(entry, "Missing CUA declaration: " + id)
    return Boolean(interpolate({ process: { platform } }, entry.disabled))
  }
  for (const id of ["ui-cua", "cua-windows", "cua-macos"]) {
    assert(disabled(id, "android"), id + " must remain disabled on Android")
  }
  assert(!disabled("ui-cua", "win32"), "desktop control case should remain enabled")
  console.log("Desktop Computer Use providers disabled on Android")

  // A GeckoView navigation with a cookie must still go through authentication.
  // The empty credential registry rejects it. Foreign hosts/origins stop earlier.
  const { Context } = await fromBundle("cordis")
  const { ConnectionAuthentication, HostConnectionService } = await fromBundle("dsh-client-connection")
  const ctx = new Context()
  try {
    new ConnectionAuthentication(ctx)
    const service = new HostConnectionService(ctx, [])
    const origin = { host: "127.0.0.1:3080", "sec-fetch-site": "cross-site" }
    const navigation = { ...origin, cookie: "dsh-auth-test=invalid" }
    const status = headers => service.admit({ headers }).rejection
    assert.equal(status(origin), 403)
    assert.equal(status(navigation), 401)
    assert.equal(status({ ...navigation, host: "untrusted.invalid" }), 403)
    assert.equal(status({ ...navigation, origin: "https://untrusted.invalid" }), 403)
    console.log("GeckoView navigation preserves authentication, host and origin checks")
  } finally {
    await ctx.fiber.dispose()
  }
}
// 0.4 adds response identity to stream errors. Fail a local response after
// headers so the Android diagnostic must preserve both IDs and the cause.
if (is04) {
  const { DeepSeekAdapter, resolveAdapterOptions } = await fromBundle("dsh-llm-deepseek")
  const adapter = new DeepSeekAdapter({
    options: () => resolveAdapterOptions({ baseURL: "https://fixture.invalid" }),
    resolveAuth: async () => ({ headers: {} }), resolveUserId: () => "test",
    prepareExtensions: async () => ({ fields: {}, accept: async () => {} }),
  })
  const cause = Object.assign(new Error("socket lost"), { code: "ECONNRESET" })
  const fetch = globalThis.fetch
  let bytes
  try {
    globalThis.fetch = async (_, { body }) => {
      bytes = Buffer.byteLength(body)
      return new Response(new ReadableStream({ start(controller) { controller.error(cause) } }), {
        headers: { "x-ds-request-id": "probe-request", "x-ds-trace-id": "probe-trace" },
      })
    }
    await assert.rejects(adapter.stream({
      provider: "deepseek-official", model: "deepseek-v4-flash",
      messages: [{ role: "user", content: [{ type: "text", text: "移动" }] }],
    }).next(), error => {
      assert.equal(error.code, "TRANSPORT")
      assert.equal(error.cause, cause)
      assert.equal(error.failure.requestId, "probe-request")
      assert.equal(error.failure.traceId, "probe-trace")
      assert.match(error.message, /ECONNRESET socket lost/)
      assert(bytes > 0 && error.message.endsWith(`request body ${bytes} B`))
      return true
    })
    console.log("Messages transport retains request and trace IDs, cause and UTF-8 payload size")
  } finally {
    globalThis.fetch = fetch
  }
}

const fileOps = path.join(modules, "@deepseek-ai/dsh-util-file-operations/lib/index.js")
const { fileOperation } = await import(pathToFileURL(fileOps))
const cwd = await fs.mkdtemp(path.join(os.tmpdir(), "dsh-android-"))
const denied = (code) => Object.assign(new Error(code), { code })
const env = {
  cwd, path, platform: "android",
  fs: { ...fs, async link() { throw denied("EPERM") } },
}
const write = (name) => ({
  op: "write", path: path.join(cwd, name), display: name,
  content: "saved", expected: { kind: "createIfAbsent" },
})
try {
  const normal = write("entry.txt")
  assert.equal((await fileOperation(normal, env)).operation, "create")
  assert.equal(await fs.readFile(normal.path, "utf8"), normal.content)
  await assert.rejects(fileOperation(normal, env), { code: "FS_NOT_OBSERVED" })

  // A concurrent creator wins between the initial stat and the link.
  const race = write("race.txt")
  const competing = { ...env.fs, async link(src, dest) {
    await fs.writeFile(dest, "winner", { flag: "wx" })
    throw denied("EACCES")
  }}
  await assert.rejects(fileOperation(race, { ...env, fs: competing }), { code: "FS_NOT_OBSERVED" })
  assert.equal(await fs.readFile(race.path, "utf8"), "winner")

  const list = { op: "list", path: cwd, display: cwd }
  const failing = (code) => ({ ...env.fs, async realpath(name) {
    if (name === race.path) throw denied(code)
    return fs.realpath(name)
  }})
  const entries = await fileOperation(list, { ...env, fs: failing("EACCES") })
  assert.equal(entries.find(e => e.name === "entry.txt").info.type, "file")
  assert.equal(entries.find(e => e.name === "race.txt").info, null)
  await assert.rejects(fileOperation(list, { ...env, fs: failing("EIO") }), { code: "FS_IO_ERROR" })
  await assert.rejects(fileOperation(list, { ...env, platform: "linux", fs: failing("EACCES") }),
    { code: "FS_PERMISSION_DENIED" })
} finally {
  await fs.rm(cwd, { recursive: true, force: true })
}

// Select Android's subprocess path instead of the CI host's systemd scopes.
// The same platform selection forces sharp to use its packaged WASM backend.
Object.defineProperty(process, "platform", { value: "android" })
// First publication uses the Android link alias. 0.4 also needs the original
// rename binding to move the session directory out of the way on deletion.
if (is04) {
  const { Context } = await fromBundle("cordis")
  const { SESSION_FORMAT_VERSION: version } = await fromBundle("dsh-session")
  const jsonl = await fromBundle("dsh-session-persistence-jsonl")
  const ctx = new Context()
  const root = await fs.mkdtemp(path.join(os.tmpdir(), "dsh-jsonl-"))
  try {
    await ctx.plugin(jsonl, { root, compression: "none" })
    const store = ctx.sessionPersistence
    const id = "probe"
    const writer = await store.create({ id, version, createdAt: 1000, cwd: root, isSeeded: false })
    try {
      await writer.append([
        { type: "turn/start", seq: 0, time: 1, data: { turn: 1 } },
        { type: "turn/end", seq: 1, time: 2, data: { turn: 1, reason: { kind: "completed" } } },
      ])
    } finally {
      await writer.close()
    }
    assert.equal((await store.list()).length, 1)
    await (await store.reserveDeletion(id)).delete()
    assert.equal((await store.list()).length, 0)
    console.log("JSONL session publication and deletion passed")
  } finally {
    await ctx.fiber.dispose()
    await fs.rm(root, { recursive: true, force: true })
  }
}

// rc.4 still requests a description from the model, but accepts an omitted
// one at execution. Exercise the bundled tool and executor on the build host.
if (sinceRc(4)) {
  const { Context } = await fromBundle("cordis")
  const { default: Subprocess } = await fromBundle("dsh-subprocess-local")
  const { default: BashExecutor } = await fromBundle("dsh-bash-local")
  const { apply } = await fromBundle("dsh-tool-bash")
  const ctx = new Context()
  try {
    await ctx.plugin(Subprocess)
    await ctx.plugin(BashExecutor, { timeoutMs: 5000 })
    let bash
    apply({
      shell: ctx.shell, shellEnv: { collect: () => ({}) },
      systemPrompt: { section() {}, getSectionOrder: () => 0 },
      tools: { register(tool) { bash = tool } }, inject() {},
    }, { enableRunInBackground: false })
    assert.equal(bash.name, "bash")
    assert.deepEqual(bash.parameters.required, ["description", "command"])
    const command = "printf ok"
    const run = args => bash.execute(args, { signal: new AbortController().signal })
    for (const args of [{ command }, { command, description: "Print a test marker" }]) {
      const result = await run(args)
      assert.equal(result.exitCode, 0)
      assert.equal(result.stdout.text, "ok")
    }
    assert.deepEqual(bash.presentCall({ command }), { card: "terminal", title: command })
    await assert.rejects(run({ command, description: "  " }), /invalid description/)
    await assert.rejects(run({ command, description: null }), /"description" must be a string/)
    await assert.rejects(run({ description: "Missing command" }), /missing required property "command"/)
    console.log("Bash accepts omitted descriptions and rejects malformed arguments")
  } finally {
    await ctx.fiber.dispose()
  }
}

const sharp = load("sharp")
const png = await sharp({ create: { width: 4, height: 3, channels: 3, background: "#227766" } })
  .resize(2, 2).png().toBuffer()
const meta = await sharp(png).metadata()
assert.deepEqual([meta.format, meta.width, meta.height], ["png", 2, 2])
console.log("DSH " + dsh.version + " — Android file operations and WASM image round trip passed")
