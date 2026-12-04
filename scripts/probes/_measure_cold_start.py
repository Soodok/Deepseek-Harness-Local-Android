#!/usr/bin/env python3
"""Cold-start measurement: from app process start to engine ready.

Anchors (all from logcat, epoch format):
  start  : first ActivityManager/ActivityTaskManager line mentioning the package
           during process start ("Start proc ..." / "start proc")
  ready  : EngineSupervisor "engine healthy on :"  (BootTrace.ready is called
           immediately after this line; boot.log itself is not reachable because
           the release package is not debuggable)

Run: python scripts/probes/_measure_cold_start.py <serial> [rounds]
"""
from __future__ import annotations

import os, re, shutil, subprocess, sys, statistics, time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def _resolve_adb():
    candidates = [
        os.environ.get("ADB_BIN") or "",
        r"E:\Android\Sdk\platform-tools\adb.exe",
        "/e/Android/Sdk/platform-tools/adb.exe",
        shutil.which("adb") or "",
    ]
    for c in candidates:
        if not c:
            continue
        p = os.path.abspath(c)
        if os.path.isfile(p):
            return p
    raise SystemExit("adb not found; set ADB_BIN to the native adb.exe path")

ADB = _resolve_adb()
PKG = "app.dsh.mobile"
ACT = "app.dsh.mobile/.MainActivity"

START_PAT = re.compile(r"Start proc (\d+):" + re.escape(PKG))
READY_PAT = re.compile(r"engine healthy on :|engine healthy in SAFE MODE on :")
# Page becomes usable when the preheat placeholder history entry is dropped and the
# real URL replaces it (MainActivity.dismissSplash runs right after).
# Page usable: dismissSplash() is called right after the real URL replaces the preheat
# placeholder. Two observable traces exist in practice, keep both:
#   - "DshWebView: dropped preheat history entry"
#   - "DshWebView: viewport/portrait ... " emitted after dismissSplash
PAGE_PATS = [re.compile(r"dropped preheat history entry")]
PREHEAT_END_PAT = re.compile(r"preheat page finished")
TS_PAT = re.compile(r"^\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d+|\d{10,}\.\d{3,6})\s")


def adb(serial, *args, timeout=90):
    return subprocess.run(
        [ADB, "-s", serial, *args],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout,
    )


def collect(serial, limit_s=60):
    t0 = time.time()
    while time.time() - t0 < limit_s:
        out = adb(serial, "logcat", "-d", "-v", "epoch").stdout
        if READY_PAT.search(out) and PAGE_PATS[0].search(out):
            return out
        time.sleep(0.7)
    return adb(serial, "logcat", "-d", "-v", "epoch").stdout


def one_round(serial, idx):
    adb(serial, "logcat", "-c")
    adb(serial, "shell", "am", "force-stop", PKG)
    time.sleep(1.5)
    adb(serial, "shell", "am", "start", "-n", ACT)
    out = collect(serial)

    start_ts = None
    ready_ts = None
    page_ts = None
    boot_totals = []
    app_pid = None
    for line in out.splitlines():
        m = TS_PAT.match(line)
        if not m:
            continue
        ts = m.group(1)
        sm = START_PAT.search(line)
        if sm and start_ts is None:
            start_ts = ts
            app_pid = sm.group(1)
        # Only accept anchors emitted by the process we just launched: the previous
        # process can still write a page marker between logcat -c and force-stop.
        parts = line.split()
        # logcat -v epoch: <ts> <pid> <tid> <level> <tag>: <msg>
        pid_col = parts[1] if len(parts) > 3 else None
        if app_pid is not None and pid_col != app_pid:
            continue
        if READY_PAT.search(line) and ready_ts is None:
            ready_ts = ts
        if PAGE_PATS[0].search(line) and page_ts is None and start_ts is not None and ts >= start_ts:
            page_ts = ts
        mm = re.search(r"boot step .*: \d+ms \(total (\d+)ms\)", line)
        if mm:
            boot_totals.append(int(mm.group(1)))
    return {"round": idx, "pid": app_pid, "start": start_ts, "ready": ready_ts, "page": page_ts,
            "last_step_total_ms": boot_totals[-1] if boot_totals else None}


def to_ms(ts):
    from datetime import datetime
    if ts[:1].isdigit() and "." in ts and ":" not in ts:
        return float(ts) * 1000.0
    return datetime.strptime(ts, "%Y-%m-%d %H:%M:%S.%f").timestamp() * 1000


def main():
    if len(sys.argv) < 2:
        print("usage: _measure_cold_start.py <serial> [rounds]")
        return 2
    serial = sys.argv[1]
    rounds = int(sys.argv[2]) if len(sys.argv) > 2 else 3
    vn = adb(serial, "shell", "dumpsys", "package", PKG).stdout
    vname = re.search(r"versionName=(\S+)", vn)
    vcode = re.search(r"versionCode=(\d+)", vn)
    abi = adb(serial, "shell", "getprop", "ro.product.cpu.abi").stdout.strip()
    rel = adb(serial, "shell", "getprop", "ro.build.version.release").stdout.strip()
    model = adb(serial, "shell", "getprop", "ro.product.model").stdout.strip()
    print(f"# device={model} android={rel} abi={abi} versionName={vname.group(1) if vname else '?'} versionCode={vcode.group(1) if vcode else '?'}")

    rows = []
    for i in range(1, rounds + 1):
        r = one_round(serial, i)
        r["cold_ms"] = round(to_ms(r["ready"]) - to_ms(r["start"])) if r["start"] and r["ready"] else None
        pm = round(to_ms(r["page"]) - to_ms(r["start"])) if r["start"] and r["page"] else None
        r["page_ms"] = pm if pm and pm > 0 else None
        rows.append(r)
        print(f"round {i}: cold_ms={r['cold_ms']} page_ms={r['page_ms']} "
              f"start={r['start']} ready={r['ready']} page={r['page']} "
              f"last_step_total_ms={r['last_step_total_ms']}")

    good = [r["cold_ms"] for r in rows if r["cold_ms"]]
    print(f"# rounds={len(rows)} valid={len(good)}")
    if good:
        print(f"# median_cold_ms={round(statistics.median(good))} min={min(good)} max={max(good)}")
    pages = [r["page_ms"] for r in rows if r["page_ms"]]
    if pages:
        print(f"# median_page_ms={round(statistics.median(pages))} min={min(pages)} max={max(pages)}")
    return 0 if len(good) == rounds else 1


if __name__ == "__main__":
    sys.exit(main())
