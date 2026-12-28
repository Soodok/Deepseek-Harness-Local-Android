#!/usr/bin/env python3
"""Keep profile link: dependencies usable across Android pnpm updates (#158).

The package manager runs under the existing profile write lock. Only repair
unchanged direct links. pnpm may explicitly remove or replace any of them.
The first snapshot precedes the installed-package compatibility checks.
"""

import json
from pathlib import Path
import sys


BEFORE = '\t\tconst beforeDependencies = directDependencies(before);'
AFTER = '\t\t\t\tconst after = readProfileManifest("dsh", dir);'
SUCCESS = '\t\t\tif (exitCode === 0 && !control.stalled) {'
REPAIRED = '\t\t\t\t\tconst repaired = await repairing;'

LINKS = r'''		const androidLinks = [];
		const fsLinks = await import("node:fs/promises");
		const { relative: relativeLink, dirname: linkParent } = await import("node:path");
		const { randomUUID: linkId } = await import("node:crypto");
		for (const [name, spec] of Object.entries(beforeDependencies)) {
			if (typeof spec !== "string" || !spec.startsWith("link:") || spec.length === 5 ||
				!/^(@[a-z0-9_.-]+\/)?[a-z0-9_-][a-z0-9_.-]*$/i.test(name)) continue;
			const path = join(dir, "node_modules", name);
			const existing = await fsLinks.readlink(path).catch(error => {
				if (error.code === "EINVAL") return null;
				if (error.code !== "ENOENT") throw error;
			});
			if (existing === null) continue; // Never replace an ordinary package directory.
			const declared = resolve(dir, spec.slice(5));
			// A host absolute path may not exist in the container. Prefer the
			// declared source when visible, otherwise retain a working local link.
			const source = existsSync(join(declared, "package.json")) ? declared :
				existing && existsSync(join(path, "package.json")) ? resolve(linkParent(path), existing) : declared;
			androidLinks.push({ name, spec, path, source });
		}
		if (androidLinks.length) {
			const path = join(dir, "node_modules", ".pnpm", "lock.yaml");
			savedFiles.push({ path, text: optionalFile(path) });
		}
		async function restoreAndroidLinks(deps, preparing = false) {
			for (const { name, spec, path, source } of androidLinks) {
				if (deps[name] !== spec) continue;
				const entry = await fsLinks.lstat(path).catch(error => {
					if (error.code !== "ENOENT") throw error;
				});
				if (entry && !entry.isSymbolicLink()) {
					if (preparing) continue;
					throw new Error("Cannot replace non-link plugin entry: " + name);
				}
				if (!existsSync(join(source, "package.json"))) {
					if (preparing) continue; // pnpm may be removing this dependency.
					throw new Error("Local plugin source is missing: " + name);
				}
				if (entry && resolve(linkParent(path), await fsLinks.readlink(path)) === source) continue;
				await mkdir(linkParent(path), { recursive: true });
				const temporary = path + ".restore-" + linkId();
				await fsLinks.symlink(relativeLink(linkParent(path), source) || ".", temporary);
				try { await fsLinks.rename(temporary, path); }
				finally { await rm(temporary, { force: true }); }
			}
		}
		// Repair before installedBefore is captured, or the compatibility guard
		// would misclassify a recovered plugin as an unexpected new install.
		await restoreAndroidLinks(beforeDependencies, true);
		async function repairAndroidLocks(deps) {
			const kept = androidLinks.filter(({ name, spec }) => deps[name] === spec);
			if (!kept.length) return;
			const { parseDocument, isScalar } = await import("yaml");
			for (const { path } of savedFiles) {
				if (!path.endsWith(".yaml")) continue;
				const text = optionalFile(path);
				if (!text) continue;
				const doc = parseDocument(text);
				if (doc.errors.length) throw doc.errors[0];
				const edits = [];
				for (const { name, source } of kept) {
					for (const section of ["dependencies", "optionalDependencies", "devDependencies"]) {
						for (const field of ["specifier", "version"]) {
							const node = doc.getIn(["importers", ".", section, name, field], true);
							if (!isScalar(node) || typeof node.value !== "string" || !node.value.startsWith("link:")) continue;
							if (resolve(dir, node.value.slice(5)) === source) continue;
							const [start, end] = node.range;
							edits.push({ start, end, replacement: JSON.stringify("link:" + (relativeLink(dir, source) || ".")) });
						}
					}
				}
				// Keep all other importers, comments, integrity fields and pnpm changes byte-for-byte.
				let fixed = text;
				for (const { start, end, replacement } of edits.sort((a,b) => b.start - a.start))
					fixed = fixed.slice(0, start) + replacement + fixed.slice(end);
				if (fixed !== text) await writeFileAtomic(path, fixed, { mode: 384 });
			}
		}'''

FAILED = '''			if (androidLinks.length && (exitCode !== 0 || control.stalled)) {
				await restore();
				await restoreAndroidLinks(beforeDependencies);
			}'''

VALIDATE = '''				let after;
				try {
					after = readProfileManifest("dsh", dir);
					const deps = directDependencies(after);
					await restoreAndroidLinks(deps);
					await repairAndroidLocks(deps);
				} catch (error) {
					if (androidLinks.length) {
						await restore();
						await restoreAndroidLinks(beforeDependencies);
					}
					throw error;
				}'''

# A rejected update runs a second pnpm install. It can break the same links.
ROLLBACK = '''					if (androidLinks.length) {
						await restore();
						await restoreAndroidLinks(beforeDependencies);
					}'''


def patch(root):
    package = root / "lib/node_modules/@deepseek-ai/dsh-plugin-manager"
    metadata = json.loads((package / "package.json").read_text(encoding="utf-8"))
    if metadata.get("name") != "@deepseek-ai/dsh-plugin-manager":
        raise SystemExit("Unexpected plugin manager package")
    path = package / "lib/index.js"
    original = source = path.read_text(encoding="utf-8")
    # Match by structure to support runtime version overrides. Refuse partial
    # matches and validate every insertion before replacing the staging file.
    for old, new in (
        (BEFORE, BEFORE + "\n" + LINKS),
        (SUCCESS, FAILED + "\n" + SUCCESS),
        (AFTER, VALIDATE),
        (REPAIRED, REPAIRED + "\n" + ROLLBACK),
    ):
        if source.count(new) == 1 and source.count(old) == new.count(old):
            continue
        if source.count(old) != 1 or new in source:
            raise SystemExit(f"dsh-plugin-manager: missing or ambiguous anchor {old.strip()!r}")
        source = source.replace(old, new, 1)
    if source != original:
        tmp = path.with_suffix(".android-links.tmp")
        tmp.write_text(source, encoding="utf-8")
        tmp.replace(path)
    print("Verified Android plugin link patch", metadata.get("version"))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(f"Usage: {sys.argv[0]} RUNTIME_ROOT")
    patch(Path(sys.argv[1]))
