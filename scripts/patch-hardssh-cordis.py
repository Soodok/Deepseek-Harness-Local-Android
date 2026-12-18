#!/usr/bin/env python3
"""Adapt the bundled hardssh settings listener to DSH 0.3's public Cordis root handle."""
import argparse
from pathlib import Path

IMPORT = 'import { Context as AndroidCordisContext } from "@deepseek-ai/cordis";'
OLD = "const root = ctx.root;"
NEW = "const root = ctx[AndroidCordisContext.root];"


def patch(path: Path, check: bool) -> None:
    source = path.read_text(encoding="utf-8")
    if source.count(IMPORT) == source.count(NEW) == 1 and OLD not in source:
        return
    if (check or IMPORT in source or NEW in source or source.count(OLD) != 1
            or "function watchSecretStorageDrift(" not in source
            or not source.split(OLD, 1)[1].lstrip().startswith('if (typeof settings?.describe === "function") return root.on("settings/document-updated"')):
        raise SystemExit("Unexpected hardssh settings listener. Review its Cordis API before packaging.")
    path.write_text(IMPORT + "\n" + source.replace(OLD, NEW), encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    patch(args.root / "lib/index.js", args.check)
