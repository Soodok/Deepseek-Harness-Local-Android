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
// Validate saved profiles against the schema in the actual shipped dependency.
// Older manually staged engines can still intentionally reject this field.
if (dsh.version === "0.3.0-rc.2") {
  const { AgentLoop } = await import(pathToFileURL(load.resolve("@deepseek-ai/dsh-agent-loop")))
  for (const agents of [null, [], [{ id: "legacy" }]]) {
    const config = AgentLoop.Config({ agents, maxParallelToolCalls: 4 })
    assert.equal(config.maxParallelToolCalls.get(), 4)
  }
  assert.throws(() => AgentLoop.Config({ agents: [], maxParallelToolCalls: 0 }))
  console.log("Legacy agents accepted and parallel-call limit validated")
}
assert(!existsSync(path.join(modules, "@deepseek-ai/dsh-cua-windows/native/bin/win-x64")),
  "Windows helper should not ship in Android runtime")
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

// Deliberately test the WASM route, even on a Linux runner with native sharp.
Object.defineProperty(process, "platform", { value: "android" })
const sharp = load("sharp")
const png = await sharp({ create: { width: 4, height: 3, channels: 3, background: "#227766" } })
  .resize(2, 2).png().toBuffer()
const meta = await sharp(png).metadata()
assert.deepEqual([meta.format, meta.width, meta.height], ["png", 2, 2])
console.log("DSH " + dsh.version + " — Android file operations and WASM image round trip passed")
