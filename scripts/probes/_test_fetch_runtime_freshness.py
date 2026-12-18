#!/usr/bin/env python3
"""Offline fallback checks using a fake GitHub CLI and a tiny local builder."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile


SCRIPTS = Path(__file__).resolve().parents[1]
SHA = "a" * 64


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for name in ("fetch-runtime.sh", "make-runtime-meta.py"):
            shutil.copy(SCRIPTS / name, root / name)
        (root / "collect-termux-runtime.sh").touch()
        (root / "build-runtime.sh").write_text("""#!/bin/bash
set -eu
printf rebuilt > "$4"
printf '{"sha256":"%s"}' "$(sha256sum "$4" | cut -d' ' -f1)" > "${4%.zip}.json"
""")
        # No tier 1. Expose the stable zip and its optional fingerprint as tier 2.
        gh = root / "gh"
        gh.write_text("""#!/bin/bash
case "$2" in
  */releases/latest) case "$4" in *runtime-inputs.json*) echo inputs;; *) echo stable.zip;; esac ;;
  stable.zip|inputs) cat "$2" ;;
  *) exit 1 ;;
esac
""")
        gh.chmod(0o755)
        with zipfile.ZipFile(root / "stable.zip", "w") as z:
            z.writestr("BUILD.json", json.dumps(dict(
                version="test", abi="x86_64", engineVersion="test", builtAt=1)))
        env = dict(os.environ, GITHUB_REPOSITORY="test/test", GITHUB_STEP_SUMMARY=os.devnull,
                   PATH=tmp + os.pathsep + os.environ["PATH"])
        cmd = ["bash", "fetch-runtime.sh", "--abi", "x86_64", "--out", "rt.zip", "--meta", "meta.json"]
        expected = ["--expect-sha", SHA]
        for data, args, tier in [
            (None, [], 2), (None, expected, 3), ("bad json", expected, 3),
            ("{}", expected, 3), (json.dumps({"scriptsSha256": "b" * 64}), expected, 3),
            (json.dumps({"scriptsSha256": SHA}), expected, 2),
            (json.dumps({"scriptsSha256": SHA}), expected + ["--strict"], None),
        ]:
            if data is not None:
                (root / "inputs").write_text(data)
            result = subprocess.run(cmd + args, cwd=root, env=env, capture_output=True, text=True)
            log = result.stdout + result.stderr
            if tier is None:
                assert result.returncode == 1 and "-- tier 2:" not in log, log
            else:
                assert result.returncode == 0 and f"done (tier {tier})" in log, log
                assert (root / "rt.zip").read_bytes() == (
                    b"rebuilt" if tier == 3 else (root / "stable.zip").read_bytes()), log
    print("PASS fetch-runtime freshness")


if __name__ == "__main__":
    main()
