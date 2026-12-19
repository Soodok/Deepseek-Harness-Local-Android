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


def view_bounds(node):
    if node is None:
        return None
    match = re.fullmatch(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
    if match:
        left, top, right, bottom = map(int, match.groups())
        if right > left and bottom > top:
            return left, top, right, bottom
    return None


def tap_onboarding(page_id, target_id, *, timeout=30, scroll=False, selected_id=None):
    deadline = time.monotonic() + timeout
    state = {}
    while time.monotonic() < deadline:
        raw = adb("exec-out", "uiautomator", "dump", "/dev/tty", check=False)
        xml = re.search(r"<hierarchy\b.*?</hierarchy>", raw, re.S)
        nodes = {}
        if xml:
            try:
                nodes = {n.get("resource-id"): n for n in ET.fromstring(xml[0]).iter("node")}
            except ET.ParseError:
                pass

        page = nodes.get(f"{PACKAGE}:id/{page_id}")
        target = nodes.get(f"{PACKAGE}:id/{target_id}")
        selected = nodes.get(f"{PACKAGE}:id/{selected_id}")
        verified = selected_id is None or (selected is not None and selected.get("selected") == "true")
        enabled = target is not None and target.get("enabled") == "true"
        state = {"page_visible": page is not None, "target_enabled": enabled, "selection_ok": verified}
        if page is not None:
            bounds = view_bounds(target)
            if bounds and verified and enabled:
                left, top, right, bottom = bounds
                adb("shell", "input", "tap", (left + right) // 2, (top + bottom) // 2)
                return
            if target is None and scroll and page.get("scrollable") == "true":
                bounds = view_bounds(page)
                if bounds:
                    left, top, right, bottom = bounds
                    x, span = (left + right) // 2, bottom - top
                    adb("shell", "input", "swipe", x, top + span * 4 // 5, top + span // 4, 350)
        time.sleep(1)
    raise AssertionError(f"Onboarding did not reach enabled control {page_id}/{target_id}: {state}")


def onboard():
    # A WebUI document load alone does not prove the web client was selected or initialized.
    tap_onboarding("pageWelcome", "btnNext")
    tap_onboarding("pagePermissions", "btnNext")
    tap_onboarding("pageModel", "obModelLater", scroll=True)
    tap_onboarding("pageInterface", "obUiWeb", scroll=True)
    tap_onboarding("pageInterface", "btnNext", selected_id="obUiWeb")
    tap_onboarding("obDoneOverlay", "obDoneEnter", timeout=270)
    for _ in range(25):
        top = adb("shell", "dumpsys", "activity", "activities")
        resumed = (line for line in top.splitlines()
                   if "mResumedActivity:" in line or "topResumedActivity=" in line)
        if any(f"{PACKAGE}/.MainActivity " in line for line in resumed):
            print("Completed web onboarding without model sign-in", flush=True)
            return
        time.sleep(1)
    raise AssertionError("MainActivity did not take the foreground after web onboarding")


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
