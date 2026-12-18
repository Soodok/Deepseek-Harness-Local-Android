#!/usr/bin/env python3
"""Full APK smoke tests for the disposable CI emulator. Never run against a personal device."""
from contextlib import ExitStack
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import re
import subprocess as sp
import sys
import threading
import time
import xml.etree.ElementTree as ET

PACKAGE = "app.dsh.mobile"
HOST = "127.0.0.1"


def adb(*args, check=True):
    return sp.run(["adb", *map(str, args)], text=True, stdout=sp.PIPE, timeout=45,
                  errors="replace", check=check).stdout.strip()


class Sentinel(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"existing listener")

    def log_message(self, *args):
        pass


def get(port, path="/"):
    # Forward only to emulator loopback. Never print URLs, response bodies or tokens.
    local = int(adb("forward", "tcp:0", f"tcp:{port}"))
    try:
        conn = http.client.HTTPConnection(HOST, local, timeout=5)
        try:
            conn.request("GET", path)
            result = conn.getresponse()
            return result.status, result.read(2048)
        finally:
            conn.close()
    finally:
        adb("forward", "--remove", f"tcp:{local}")


def onboard():
    for _ in range(18):
        time.sleep(1.5)
        top = adb("shell", "dumpsys", "activity", "activities")
        lines = [s for s in top.splitlines() if "mResumedActivity:" in s or "topResumedActivity=" in s]
        if _ > 0 and any(".MainActivity" in line for line in lines):
            return
        if not any("OnboardingActivity" in line for line in lines):
            continue
        xml = adb("exec-out", "uiautomator", "dump", "/dev/tty", check=False)
        x, y = 535, 1470
        if "<hierarchy" in xml and "</hierarchy>" in xml:
            root = ET.fromstring(xml[xml.index("<hierarchy"):xml.index("</hierarchy>") + 12])
            target = next((n for n in root.iter("node") if n.get("resource-id", "").endswith(":id/btnNext")), None)
            if target is not None:
                a, b, c, d = map(int, re.findall("[0-9]+", target.attrib["bounds"]))
                x, y = (a + c) // 2, (b + d) // 2
        adb("shell", "input", "tap", x, y)


def assert_previous(occupied):
    for port in occupied:
        assert get(port) == (200, b"existing listener"), f"listener {port} was displaced"


def launch(occupied, first=False):
    print(f"Cold start, occupied ports {occupied}", flush=True)
    adb("logcat", "-c")
    adb("shell", "am", "start", "-W", "-n", PACKAGE + "/.MainActivity")
    if first:
        onboard()
    for _ in range(100 if first else 55):
        logs = adb("logcat", "-d", "-s", "EngineSupervisor", "AgentBridge", "DshWebView", "AndroidRuntime")
        ports = re.search(r"local ports: web=(\d+) bridge=(\d+)", logs)
        if ports and "plugin health: ok=true" in logs and "engine healthy on :" in logs and "WebUI finished on :" in logs:
            break
        if "Process: app.dsh.mobile," in logs or "plugin health: ok=false" in logs:
            break
        time.sleep(2)
    # Report only safe diagnostic counters, never raw logcat or UI contents.
    print("Boot diagnostics", {s: logs.count(s) for s in (
        "local ports:", "plugin health: ok=true", "plugin health: ok=false",
        "engine healthy on :", "WebUI finished on :", "boot step", "Process: app.dsh.mobile,",
        "render process gone", "supervision failure", "engine exited", "EADDRINUSE")}, flush=True)
    assert ports, "engine did not launch"
    web, bridge = map(int, ports.groups())
    print(f"Effective web={web}, bridge={bridge}", flush=True)
    assert web != bridge and web not in occupied and bridge not in occupied
    assert (web == 3080) == (3080 not in occupied)
    assert (bridge == 3083) == (3083 not in occupied)
    assert "plugin health: ok=true" in logs and "plugin health: ok=false" not in logs
    assert f"engine healthy on :{web}" in logs
    assert f"WebUI finished on :{web}" in logs
    assert get(web)[0] == 401, "web endpoint did not require authentication"
    assert get(bridge, "/dev/ping")[0] == 403, "device bridge did not require its token"
    assert_previous(occupied)
    time.sleep(4)
    assert adb("shell", "pidof", PACKAGE)
    logs = adb("logcat", "-d", "-s", "EngineSupervisor", "DshWebView", "AndroidRuntime")
    for problem in ("engine exited", "render process gone: crashed=true", "Process: app.dsh.mobile,"):
        assert problem not in logs, problem
    return web, bridge


def main():
    assert adb("shell", "getprop", "ro.kernel.qemu") == "1", "requires the CI emulator"
    adb("install", "-r", sys.argv[1])
    adb("shell", "appops", "set", PACKAGE, "MANAGE_EXTERNAL_STORAGE", "allow")
    adb("shell", "pm", "grant", PACKAGE, "android.permission.POST_NOTIFICATIONS", check=False)
    with ThreadingHTTPServer((HOST, 0), Sentinel) as httpd:
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        cases = ((), (3080,), (3083,), (3080, 3083), (3080, 3083, 13080, 13083))
        try:
            for i, occupied in enumerate(cases):
                adb("shell", "am", "force-stop", PACKAGE)
                time.sleep(2)
                with ExitStack() as listeners:
                    for port in occupied:
                        adb("reverse", "--no-rebind", f"tcp:{port}", f"tcp:{httpd.server_port}")
                        listeners.callback(adb, "reverse", "--remove", f"tcp:{port}", check=False)
                    assert_previous(occupied)
                    selected = launch(occupied, first=(i == 0))
                    if i == 0:
                        # The web client itself must call initializeDefault, beyond a 401 probe.
                        directory = "'/sdcard/Download/DSH MOBILE/deepseek-harness/default-workspace'"
                        for _ in range(30):
                            if adb("shell", f"test -d {directory} && echo populated", check=False) == "populated":
                                print("Web client created the default workspace", flush=True)
                                break
                            time.sleep(1)
                        else:
                            raise AssertionError("default workspace not found")
                    if occupied == (3080, 3083):
                        adb("shell", "am", "force-stop", PACKAGE)
                        time.sleep(2)
                        assert_previous(occupied)
                        assert launch(occupied) == selected, "restart changed the origin"
                    print("PASS", occupied, flush=True)
        finally:
            httpd.shutdown()


if __name__ == "__main__":
    main()
