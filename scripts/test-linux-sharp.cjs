/**
 * node scripts/test-linux-sharp.cjs <runtime root> arm64-v8a|x86_64 [--image]
 * 默认离线核对解包产物。仅在同架构的 Alpine / Ubuntu 中用 --image 实测编解码。
 */
const assert = require("node:assert/strict");
const { createRequire } = require("node:module");
const fs = require("node:fs");
const path = require("node:path");

const nm = path.resolve(process.argv[2], "lib/node_modules");
const load = createRequire(path.join(nm, "sharp/package.json"));
const arch = { "arm64-v8a": "arm64", x86_64: "x64" }[process.argv[3]];
assert(arch, "unknown Android ABI");
const expected = load("./package.json").optionalDependencies;
const targets = ["linuxmusl-" + arch, "linux-" + arch];
for (const target of targets) {
  for (const [prefix, entry, pattern] of [
    ["sharp-", "sharp.node", /\.node$/],
    ["sharp-libvips-", "binary", /^libvips-cpp\.so(\.|$)/],
  ]) {
    const name = "@img/" + prefix + target;
    const dir = path.join(nm, name);
    const pkg = load(path.join(dir, "package.json"));
    assert.equal(pkg.name, name);
    assert.equal(pkg.version, expected[name], name + " version mismatch");
    assert(load.resolve(name + "/" + entry).startsWith(dir + path.sep), name + " outside runtime");
    const lib = path.join(dir, "lib");
    const files = fs.readdirSync(lib).filter(p => pattern.test(p));
    assert(files.length, name + " missing binary");
    for (const file of files) {
      const head = Buffer.alloc(20);
      const fd = fs.openSync(path.join(lib, file), "r");
      try { assert.equal(fs.readSync(fd, head, 0, head.length, 0), head.length); }
      finally { fs.closeSync(fd); }
      assert.equal(head.toString("latin1", 0, 4), "\x7fELF", file);
      assert.equal(head.readUInt16LE(18), arch === "arm64" ? 183 : 62, file);
      console.log("verified", name, pkg.version, file);
    }
  }
}

async function checkImages() {
  assert.equal(process.arch, arch);
  const target = load("./dist/libvips.cjs").runtimePlatformArch();
  assert(targets.includes(target), "run --image inside a target Linux guest");
  const sharp = load("./");
  for (const format of ["png", "jpeg", "webp"]) {
    const bytes = await sharp({ create: { width: 5, height: 3, channels: 3, background: "#336633" } })
      .toFormat(format).toBuffer();
    const meta = await sharp(bytes).metadata();
    assert.deepEqual([meta.format, meta.width, meta.height], [format, 5, 3]);
    console.log("PASS", target, format);
  }
  const files = Object.keys(require.cache);
  assert(files.some(f => f.includes("@img/sharp-" + target + "/") && f.endsWith(".node")));
  assert(!files.some(f => f.includes("@img/sharp-wasm32/")));
}

if (process.argv[4] === "--image") {
  checkImages().catch(error => { console.error(error); process.exitCode = 1; });
}
