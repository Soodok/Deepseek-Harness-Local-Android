import {registerHooks} from "node:module"
import {mkdtempSync as temp, mkdirSync as mkdir, writeFileSync as write, readFileSync as read,
  symlinkSync as symlink, existsSync as exists, rmSync as rm} from "node:fs"
import {resolve, join, dirname, relative} from "node:path"
import {pathToFileURL} from "node:url"
import assert from "node:assert/strict"

const loader = pathToFileURL(resolve(process.argv[2], 'lib/node_modules/@deepseek-ai/dsh-plugin-manager/lib/index.js')).href
registerHooks({load(url, ctx, next) {
  const file = next(url, ctx)
  return url === loader ? {...file, source: String(file.source) + '\nexport {runProfilePnpm};\n'} : file
}})
const {runProfilePnpm} = await import(loader)

// Substitute an offline package manager. The production runner performs all
// manifest checks, local link repair, validation, and lockfile rollback.
function fakePnpm() {
  const fs = require("node:fs")
  const {FIXTURE: fixture, LOCAL_NAME: local} = process.env
  if (process.argv[2] === "view") {
    console.log(JSON.stringify({name: "updated", version: "2.0.0"}))
    return
  }
  const a = JSON.parse(fs.readFileSync("package.json", "utf8"))
  a.dependencies.updated = "2.0.0"
  if (fixture === "removed") delete a.dependencies[local]
  fs.writeFileSync("package.json", JSON.stringify(a))
  fs.mkdirSync("node_modules/updated", {recursive: true})
  fs.writeFileSync("node_modules/updated/package.json", JSON.stringify({
    name: "updated", version: fixture === "rejected" ? "1.0.0" : "2.0.0", dsh: {bundle: {patch: "bundle.yml"}}
  }))
  fs.writeFileSync("node_modules/updated/bundle.yml", "[]")
  if (fixture !== "intact") {
    const path = "node_modules/" + local
    fs.rmSync(path, {force:true})
    if (fixture !== "removed") fs.symlinkSync("../../../missing-root/plugin-sources/example", path)
    fs.mkdirSync("node_modules/.pnpm", {recursive:true})
    for (const file of ["pnpm-lock.yaml", "node_modules/.pnpm/lock.yaml"]) {
      const lock = fs.readFileSync("pnpm-lock.yaml", "utf8").split("# new")[0]
      fs.writeFileSync(file, lock.replaceAll("link:../../plugin-sources/example", "link:../../../../wrong") +
        "# new\npackages:\n  updated@2.0.0: {}\n")
    }
  }
  if (fixture.startsWith("failed")) process.exitCode = 1
}

for (const fixture of ["intact", "broken", "failed", "failed-new-lock", "existingBroken", "scoped", "removed", "rejected"]) {
  const h = temp(resolve(process.env.TMPDIR || "/tmp", "dsh-offline-"))
  try {
    const dir = join(h, "profiles/web")
    const source = join(h, "plugin-sources/example")
    const local = fixture === "scoped" ? "@sample/local" : "example"
    const path = join(dir, "node_modules", local)
    mkdir(dirname(path), {recursive:true})
    mkdir(source, {recursive:true})
    write(join(source, "package.json"), JSON.stringify({name:local, version:"1.0.0"}))
    symlink(fixture === "existingBroken" ? "../stale" : relative(dirname(path), source), path)
    const good = "link:../../plugin-sources/example"
    const spec = fixture === "scoped" ? good : "link:" + source
    const manifest = JSON.stringify({name:"test-offline", private:true, version:"1.0.0", dependencies:{[local]:spec}})
    write(join(dir, "package.json"), manifest)
    const lock = 'lockfileVersion: "9.0"\nimporters:\n  .:\n    dependencies:\n      ' + JSON.stringify(local) +
      ':\n        specifier: ' + good + ' # retained\n        version: ' + good + '\n  other:\n    dependencies: {}\n'
    const locks = [join(dir, "pnpm-lock.yaml"), join(dir, "node_modules/.pnpm/lock.yaml")]
    mkdir(dirname(locks[1]), {recursive:true})
    write(locks[0], lock)
    if (fixture !== "failed-new-lock") write(locks[1], lock + "# installed\n")
    const run = join(h, "fixture.cjs")
    write(run, "(" + fakePnpm.toString() + ")()")
    const result = await runProfilePnpm({dir, home:h, cwd:dir, profile:"web", installAnchor:h},
      ["add", "updated@2.0.0", "--offline"], {command:process.execPath, args:[run], execution:"service",
        activateNewBundles:false, expected:{name:"updated",version:"2.0.0"}, env:{HOME:h,FIXTURE:fixture,LOCAL_NAME:local},
        outputBytes:8192, idleTimeoutMs:6000})
    const failed = fixture.startsWith("failed") || fixture === "rejected"
    assert.equal(result.exitCode, failed ? 1 : 0, fixture + " " + result.output)
    assert.equal(exists(join(path, "package.json")), fixture !== "removed")
    const after = read(join(dir, "package.json"), "utf8")
    if (failed) assert.equal(after, manifest)
    assert.equal("updated" in JSON.parse(after).dependencies, !failed)
    for (const file of locks) {
      if (fixture === "failed-new-lock" && file === locks[1]) {
        assert(!exists(file))
        continue
      }
      const text = read(file, "utf8")
      if (failed || fixture === "intact") assert.equal(text, lock + (file === locks[1] ? "# installed\n" : ""))
      else if (fixture !== "removed") {
        assert(!text.includes("../../../../wrong"))
        assert.equal(text.split(good).length, 3)
        assert(text.includes("# retained") && text.includes("updated@2.0.0"))
      }
    }
    console.log("PASS local plugin link and profile consistency", fixture)
  } finally { rm(h, {recursive:true, force:true}) }
}
