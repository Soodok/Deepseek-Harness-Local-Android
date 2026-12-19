# ![DSH Mobile · DeepSeek Harness for Android · Desktop-class development on your phone](docs/promo/local-build-en.png)

<h3 align="center">Most similar projects focus on UI polish and porting coverage.<br>DSH Mobile brings two other things: <b>a complete build environment on your phone</b>, and <b>an Agent that can actually operate the phone</b>.</h3>

<p align="center">
  <b>Native start 2.3 s · Linux container end-to-end 1.33 s · 2.4 ms per command in Linux<br>
  20 toolchains · Build a signed APK on the phone · 176 device routes · No root required</b><br>
  <sub>Startup: measured on OnePlus 15T / Android 16, see <a href="docs/STARTUP_MEASUREMENT.md">startup measurements</a> · 2.4 ms: same-device comparison on OPPO PLZ110 / Android 16, see <a href="docs/LOCAL_ENGINEERING.md">local engineering</a> · route counts follow the live <code>dev raw</code> output</sub>
</p>

<p align="center">
  <b><a href="https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest">Download Android stable</a></b> ·
  <a href="#performance">Performance</a> ·
  <a href="#build-environment">Build environment</a> ·
  <a href="#phone-control">Phone control</a> ·
  <a href="#installation">Install</a> ·
  <a href="docs/README.md">Docs</a><br>
  <sub><a href="README.md">简体中文</a> · English · <a href="README.de.md">Deutsch</a></sub>
</p>

[![Downloads](https://img.shields.io/github/downloads/Soodok/Deepseek-Harness-Local-Android/total?style=for-the-badge&label=downloads&color=2563eb)](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases)
[![Stars](https://img.shields.io/github/stars/Soodok/Deepseek-Harness-Local-Android?style=for-the-badge&color=f59e0b)](https://github.com/Soodok/Deepseek-Harness-Local-Android/stargazers)
[![Release](https://img.shields.io/github/v/release/Soodok/Deepseek-Harness-Local-Android?style=for-the-badge&color=16a34a)](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest)

[![CI](https://github.com/Soodok/Deepseek-Harness-Local-Android/actions/workflows/android-build.yml/badge.svg)](https://github.com/Soodok/Deepseek-Harness-Local-Android/actions/workflows/android-build.yml)
![Platform](https://img.shields.io/badge/Platform-Android%208.0%2B%20~%2016-3ddc84?logo=android&logoColor=white)
[![Telegram](https://img.shields.io/badge/Telegram-Join_group-26A5E4?logo=telegram&logoColor=white)](https://t.me/+4VN3pYyH6i8yNDA1)
[![Afdian](https://img.shields.io/badge/%E7%88%B1%E5%8F%91%E7%94%B5-%E8%B5%9E%E5%8A%A9%E4%BD%9C%E8%80%85-946ce6?style=for-the-badge&logo=heart&logoColor=white)](https://afdian.com/a/114514soodok)

---

## Performance

### Native cold start

| Scenario | Device | Cold start to engine ready |
|---|---|---|
| Real device | OnePlus 15T (Android 16) | **2.3 s** |
| Real device, median of 5 runs | OPPO PLZ110 (Android 16) | **3.79 s** (3.38 – 4.37 s) |
| Mainstream mid-range | Various Android OEMs | **5 – 6 s** |
| Low-memory device | Unisoc watch (3 GB RAM) | **13 s** |
| Emulator | x86_64 / 2.5 GB | **2.2 – 2.7 s** |

<sub>Scope: from the system's `Start proc` to engine health check passing, excluding WebView first paint. Measurement script and per-run raw data: [docs/STARTUP_MEASUREMENT.md](docs/STARTUP_MEASUREMENT.md).</sub>

### Linux container

| Metric | Measured |
|---|---|
| From zero to entering Linux to engine ready, end-to-end median | **1.33 s** (container layer is 0.8%) |
| Container start | **31 ms** |
| Alpine cold start / Ubuntu cold start | 0.1 s range / 2.6 – 4.2 s |

Same-device comparison (OPPO PLZ110 / Android 16 / kernel 6.12.38; see [local engineering](docs/LOCAL_ENGINEERING.md)):

| Metric | `dsh_alpine` (no root) | `chroot` (needs root) | `proot` (no root) |
|---|---|---|---|
| One command in Linux | **2.4 ms** | 1.6 ms | 19 – 33 ms |
| Memory while running the engine | 180 – 186 MB | 181 – 187 MB | — |
| File IO | about **30×** `proot` | — | baseline |
| syscall | **2.7×** `proot` | — | baseline |

8 – 14× faster than `proot`, about 1 ms slower than root-only `chroot`; the loader itself uses 1.8 MB RSS.

---

## Build environment

**20 toolchains, one-tap install from the Extension Center.** The Java / Android chain builds a signed APK right on the phone.

| Category | Toolchain | Binaries |
|---|---|---|
| C / C++ | Clang / LLVM | `clang` `clang++` `make` |
| JVM | OpenJDK 17 | `java` `javac` `jar` |
| Android build | android-buildtools | `aapt` `aapt2` `apksigner` `gradle` `d8` |
| Build system | CMake | `cmake` |
| Rust | Rust | `rustc` `cargo` |
| Go | Go | `go` `gofmt` |
| Python | Python | `python3` `pip3` |
| Other languages | Ruby / PHP / Lua / Perl | `ruby` `gem` `php` `lua` `perl` |
| Version control | Git | `git` |
| Packaging | Archivers | `zip` `unzip` `xz` |
| Media | FFmpeg / ImageMagick | `ffmpeg` `ffprobe` `magick` `convert` |
| Database | SQLite | `sqlite3` |
| Remote | OpenSSH / ADB | `ssh` `scp` `adb` `fastboot` |
| Local inference | llama.cpp | `llama-server` `llama-cli` `llama-embedding` |
| Editor | Vim | `vim` |

Additional packs include reverse engineering (radare2, jadx, binwalk), networking (tailscale, wireguard, frp), and debugging (gdb, strace, valgrind).

Clone a repo, edit across files, run tests, start a local server and preview it inside the app via `127.0.0.1` — all on the phone, with no PC, root or Termux. Compatibility notes: [LOCAL_ENGINEERING](docs/LOCAL_ENGINEERING.md).

### Runtime environments

| What you need to run | Which environment |
|---|---|
| Standard Node / Python / Go / Rust / C toolchains | Native bionic |
| Prebuilt CLI released only as glibc binaries | Ubuntu (install deps via `apt`) |
| System software via `apk add` / `apt install` | Alpine or Ubuntu |
| glibc-only libraries such as jemalloc / libnuma | Ubuntu (glibc 2.39) |

| Distro | libc | Package manager | Source |
|---|---|---|---|
| Alpine 3.22 | musl | `apk` | Bundled in APK, works offline |
| Ubuntu 24.04 base | glibc 2.39 | `apt` | Downloaded on first network use |

All three environments share the same workspace and config; switching does not require reinstalling.

---

## Phone control

**1354 permission declarations · 176 HTTP routes · 21 independent capability switches**<br>
<sub>Counts change with releases; the live `dev raw` and `GET /dev/help` output is authoritative. Switches are all off by default and granted one by one by the user.</sub>

| Capability | What it does |
|---|---|
| **Screen reading + actions** | Accessibility node tree, screenshots, OCR; tap / long-press / swipe / drag / pinch / input, with automatic result verification |
| **Action visualization** | Mark on screen where the AI is about to tap |
| **Virtual hardware** | Register keyboard / mouse / media-key input devices (root) |
| **Per-app network block** | Query traffic by app UID, cut network for a single app (root) |
| **Bluetooth** | Scan, GATT, RFCOMM; phone as a BLE peripheral or a Bluetooth keyboard for other devices |
| **Notifications** | Read, aggregate digest, reply directly |
| **Sensors** | Accelerometer / gyro / light / proximity / step counter / magnetometer / pressure, scene inference |
| **Personal data** | Calendar / contacts / SMS / call log, four independent permissions |
| **Device control** | WiFi / Bluetooth / volume / brightness / torch / vibration / media / reminders / geofence / NFC tag reading |
| **System layer** | Full process, file, property, service, package, mount and log commands in root mode |

Full lists: [Device capabilities and switches](docs/DEVICE_REFERENCE.md) · [Permissions and scope](docs/CAPABILITY_MAP.md) · [Accessibility and action verification](docs/ACCESSIBILITY.md)

<details>
<summary><b>Complete capability overview</b></summary>

| Layer | Capability |
|---|---|
| **See** | Accessibility node tree (coords / role / clickable), screenshots (no MediaProjection prompt), OCR fallback, frame-diff checks, screen-change watching |
| **Act** | Tap / long-press / double-tap / swipe / drag / pinch / input / key / launch app / build Intent / scroll-find / scroll-collect / wait / conditionals |
| **Closed loop** | A `PICK → ACT → VERIFY → RETRY` executor of 21 action primitives; on failure it switches anchor, action or path and returns failure evidence (candidates, screenshot, reason) to the decision layer |
| **Visualization** | `dev hand` draws the AI's next tap on screen: green = tap / orange = long-press / blue = swipe, fades in 2.5 s, never consumes touches |
| **Perception** | Battery / temperature / volume / memory / network / foreground app / accelerometer / gyro / light / proximity / step counter / magnetometer / pressure |
| **Context** | `dev context` returns time + screen + lock + Doze + battery + network + foreground app + notification summary + whether to nudge in one call |
| **Personal data** | Calendar / contacts / SMS / call log (**four independent permissions**) |
| **Notifications** | List / digest / **direct reply (RemoteInput)** |
| **Control** | WiFi / Bluetooth / volume / brightness / torch / vibration / media session / reminders / geofence / NFC tag reading |
| **Radio** | Bluetooth scan + advertise + GATT + RFCOMM, phone as BLE peripheral, phone as Bluetooth keyboard, HCI binary log parsing, WiFi link and capture |
| **Network** | Query traffic by app UID, **insert a firewall rule per UID to block network** (only the target app, not itself) |
| **Virtual hardware** | Register keyboard / mouse / media-key as input devices via `/dev/uhid` |
| **System layer** | The `root` gate script offers 19 subcommands: process / file / property / service / package / settings / network / mount / log / arbitrary command |

</details>

### Three privilege modes

| Mode | Engine identity | What it can do |
|---|---|---|
| **Normal** | App sandbox identity | Workspace, files, shell, Node, PTY, plugins, most regular Android capabilities |
| **Shizuku** | App identity + shell bridge | `dumpsys` / `cmd` / `pm` / `am`, some system operations |
| **Root** | uid 0 | `/dev/uhid` virtual input, UID-level firewall, Doze allowlist, system processes and files, low-level radio |

**Four self-imposed root rules** (project constraints, not system limits):

1. `rm` / `exec` / `prop set` / `pm uninstall` are **dry-run by default** and require an explicit `confirm=1`.
2. Critical process protection: operations on `init` / `zygote` / `zygote64` / `system_server` / `surfaceflinger` / `servicemanager` / `logd` / `vold` / `netd` are always refused.
3. `rm` does not really delete: moves to the quarantine `/data/local/tmp/dsh-root-trash/<batch>/`, recoverable with `root undo <batch>`.
4. **Never modifies SELinux policy**: no `setenforce` / `supolicy` / `magiskpolicy` / `sepolicy-inject` in executable code.

---

## Route comparison

Each route makes different trade-offs; the table compares focus, not ranking. Existing projects do better on UI maturity, porting coverage and ecosystem size.

| | Lightweight chat port | Hand-built Linux environment | `proot` container | **DSH Mobile** |
|---|---|---|---|---|
| Strength | Fast to get started, light UI | Complete environment, high control | Mature way to run Linux without root | Build environment + phone capabilities together |
| Root required | No | No | No | No (full channel available when rooted) |
| Extra Linux environment required | No | Yes | Usually | No |
| Native start | Faster in light scenarios | Minutes | 10+ s | 2.3 s<sup>1</sup> |
| Container start | N/A | Minutes | Needs full rootfs | 1.33 s end-to-end (container layer 0.8%) |
| Rootless container performance | — | N/A | 19 – 33 ms/command<sup>2</sup> | 2.4 ms/command<sup>2</sup> |
| Compile C / C++ on the phone | Usually not | Yes | Yes | Yes |
| Compile Java / APK on the phone | Usually not | Partial | Partial | Yes (JDK 17 + gradle + aapt2 + apksigner) |
| glibc compatibility | No | Yes | Yes | Optional container (Alpine + Ubuntu dual rootfs) |
| Phone capabilities for the Agent | Mostly through the UI | Write your own | Write your own | 176 routes / 42 catalog areas / 21 switches |
| Root-level capability | No | Bolt-on | Bolt-on | 19 subcommands + four self-imposed rules |
| Works right after install | Yes | No | No | Yes |

<sub><sup>1</sup> OnePlus 15T / Android 16, see [startup measurements](docs/STARTUP_MEASUREMENT.md). <sup>2</sup> Same-device comparison on OPPO PLZ110 / Android 16, see [local engineering](docs/LOCAL_ENGINEERING.md). More detailed route comparison: [docs/android-agent-routes.md](docs/android-agent-routes.md).</sub>

<p align="center">
  <img src="docs/promo/native-sessions.png" width="30%" alt="Browse sessions by workspace and search titles">
  <img src="docs/promo/native-models.png" width="30%" alt="Search models by provider and choose reasoning effort">
  <img src="docs/promo/native-devices.png" width="30%" alt="Switch between local and connected devices and check connection status">
</p>

<p align="center"><sub>Workspace & sessions　·　Model & reasoning effort　·　Device switching<br>Development build UI, with sample data.</sub></p>

---

## Installation

**Requirements: Android 8.0+, 64-bit ARM (`arm64-v8a`).** Models are not in the APK; inference goes through the API or model service you configure and needs network access.

Pick a package from **Assets** on the [releases page](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest) (sizes are listed there; see [choosing a package](docs/GETTING_STARTED.md#选择安装包)):

| Package | Description |
|---|---|
| **Full package** `arm64-v8a-release.apk` | Runtime bundled, works right after install, starts offline. Recommended |
| Lite package `-noruntime.apk` | Smaller APK; downloads the runtime on first launch |
| Emulator package `x86_64` | For x86_64 emulators |

First launch: choose a runtime mode → wait for the runtime → configure a model API key or sign in → pick a workspace. Verify the build environment (install Clang from the Extension Center first):

```text
Create hello.c that prints Hello from Android. Compile it to hello with clang, run it, and send me the commands, exit code and output.
```

Expected output `Hello from Android`, exit code `0`. [Verification steps](docs/GETTING_STARTED.md#试一次本地编译)

| Runtime mode | Description |
|---|---|
| **Normal** | No root needed; engine, compilation, files and most regular capabilities work |
| Shizuku | Adds `dumpsys` / `cmd` / `pm` / `am` and similar system operations |
| Root | Opens system-level capabilities: virtual input, per-app network block, system processes and files |

**Accessibility must be enabled manually:** Settings → Accessibility → `DSH Screen Tap`; on Android 13+ also confirm "Allow full device control". The app cannot enable it silently.

**Linux environment is optional:** switch to Linux mode in settings; Alpine deploys offline, Ubuntu downloads about 30 MB on first use.

---

## Ad · Infistar

> The block below is an advertisement. DSH Mobile is not tied to any model provider; everything works without it.

<a href="https://www.infistar.cc/register?aff=DEEPSEEKHARNESSL&amp;ref_source=link"><img src="docs/promo/infistar-zh-2x1-DSH-Mobile.png" alt="Infistar advertisement" width="420"></a>

Need a third-party API? According to Infistar, one API key gives access to Claude, GPT, Gemini, Grok, DeepSeek and other models.

- **Register**: [sign up for Infistar via the referral link](https://www.infistar.cc/register?aff=DEEPSEEKHARNESSL&ref_source=link) (the link carries referral parameters). Credit offers and similar terms follow the provider's rules; this project does not guarantee credit or its delivery.
- **Use the preset**: on native builds that include it, open Settings → Model configuration → Infistar, choose "Prefill", check the endpoint, then enter your Infistar API key, discover models and save.
- **Not required**: you can also add other providers in model configuration or sign in to your own model service. API usage, data handling and billing rules are set by the provider you choose.

---

## Complete capability list

Endpoints, capability switches, gate scripts and action primitives grouped below are compiled from earlier releases. Counts change with releases; **the live `dev` / `dev raw` output and [Device capabilities and switches](docs/DEVICE_REFERENCE.md) are authoritative.**

<details>
<summary>Endpoint list</summary>

**Perception**

| Endpoint | Capability |
| --- | --- |
| `GET /dev/status` | Device overview: battery / temperature / volume / screen / memory / network / foreground app |
| `GET /dev/ping` | Whether the bridge and accessibility are online (fastest health check) |
| `GET /dev/sensors` | Sensor readings: `type=accel\|gyro\|light\|proximity\|step\|magnet\|pressure` |
| `GET /dev/notifications` | Current notification list (needs notification access), `limit=20` |
| `GET /dev/media` | Current media session: title / artist / progress / playback state |

**Personal data** (each with its own permission)

| Endpoint | Capability |
| --- | --- |
| `GET /dev/calendar` | Query events; `from` / `to` are millisecond timestamps |
| `GET /dev/contacts` | Search contacts: `q=<keyword> limit=20` |
| `GET /dev/sms` | Read SMS: `q=<keyword> limit=20` |
| `GET /dev/calls` | Call log: `limit=20` (needs `READ_CALL_LOG`) |

**Control**

| Endpoint | Capability |
| --- | --- |
| `POST /dev/control` | `op=wifi\|bt\|volume\|brightness\|torch\|vibrate`; WiFi / Bluetooth return `user_confirmation_required` on Android 10+ |
| `POST /dev/clipboard` | Read / write clipboard |
| `POST /dev/media` | Media control: `op=play\|pause\|toggle\|next\|previous\|stop\|seek\|volume\|stream-volume` |
| `POST /dev/sms` | Open the SMS compose screen (does not send; the user confirms) |
| `POST /dev/notify-reply` | Reply to a replyable notification on the user's behalf (RemoteInput) |
| `POST /dev/calendar` | Add a calendar event |

**Scheduling**

| Endpoint | Capability |
| --- | --- |
| `POST /dev/remind` | Create a reminder with `in_seconds=` or `at=<ISO8601>`, `repeat={"kind":"once\|daily\|weekday"}`; offline and survives reboots |
| `GET /dev/remind-list` | List all reminders |
| `POST /dev/remind-cancel` | Cancel a reminder |

**Low-level radio and perception extensions**

| Endpoint | Capability | Root needed |
| --- | --- | :-: |
| `POST /dev/bt` | Low-level Bluetooth: `op=status\|enable\|disable\|scan\|advertise\|connect\|services\|read\|write\|rfcomm\|log`; `log` supports `format=binary` to parse HCI captures | Partial |
| `POST /dev/wifi-radio` | Low-level WiFi: `op=status\|scan\|enable\|disable\|link\|capture` | Capture needs root |
| `POST /dev/net` | Traffic / network block by app (UID); querying needs no root, blocking does | Blocking needs root |
| `POST /dev/ble` | Phone as a BLE peripheral (GATT Server) so other devices can read/write your characteristics | |
| `POST /dev/bt-hid` | Phone as a Bluetooth keyboard controlling other devices (HID Device; some OEMs block it) | |
| `POST /dev/pulse` | Morse code via vibration: know the result without lighting the screen or making sound | |
| `GET /dev/context` | Context bus: time / screen / lock / Doze / battery / network / foreground app / notification summary + `should_nudge` | |
| `POST /dev/nudge` | Proactive-nudge gate: silent hours / screen off / locked / Doze / 30-minute cooldown per key; any hit refuses and explains why | |
| `POST /dev/hand` | "AI hand" visualization: `op=tap\|path\|clear\|hide\|status\|debugbg` | |
| `GET /dev/notify-digest` | Notification digest: counts per app + latest timestamp (no body) | |
| `POST /dev/scene` | Sensor scene inference: dark / covered / outdoor / still / moving / walking / running / altitude_change | |
| `POST /dev/screenwatch` | Screen-change detection: returns `changed_ratio` / `mean_delta` / change grid only; stores no video or images | |
| `POST /dev/doze` | Battery-optimisation allowlist self-service: `op=add\|remove\|list`, reports whether it took effect | |
| `GET /dev/nfc` | NFC hardware state | |
| `POST /dev/nfc` | Foreground NFC tag reading (NDEF text and raw bytes); no writing, no card emulation | |
| `POST /dev/geofence` | Geofence: `op=list\|add\|remove\|clear` | |

**Screen and interaction**

| Endpoint | Capability |
| --- | --- |
| `POST /dev/dialog` | Dialog detection: geometric heuristic (paired bottom buttons) finds system dialogs and safe buttons |
| `POST /dev/verify` | Verify an action really took effect (before/after screen), `expect=` / `gone=true\|false` / `timeout_ms=` |
| `GET /dev/record` | Screen recording state |
| `POST /dev/record` | Screen recording; `op=audio` records audio from other apps |
| `GET /dev/hid` | Virtual HID device state |
| `POST /dev/hid` | Virtual HID devices: register keyboard / mouse / media keys and inject keys; `op=status\|create\|key\|tap\|text\|mouse\|destroy` |

**Permission self-service and diagnostics**

| Endpoint | Capability |
| --- | --- |
| `GET /dev/perms` | Permission overview: declared / granted / missing (plus `GET /dev/perms/status` for progress) |
| `POST /dev/perms` | Grant permissions, body `{"force":true}` |
| `POST /dev/perms/revoke` | Revoke given permissions, body `{"perms":[...]}` |
| `GET /diag` | Bridge self-diagnostics: port / token / accessibility / capability switches |

</details>

<details>
<summary>Capability switches</summary>

Each capability needs your approval and is off by default. Switches live in the `capabilities` preferences with the `cap.` key prefix:

| Switch | Covers |
| --- | --- |
| `status` | Device overview, context bus |
| `sensor` | Sensor readings, scene inference |
| `notify` | Proactive nudges |
| `notify_read` | Notification list, notification digest |
| `notify_action` | Reply to notifications on the user's behalf |
| `clipboard` | Clipboard read / write |
| `control` | Hardware switches, vibration, Doze allowlist, dialog detection, action verification, "AI hand" |
| `wifi` | Low-level WiFi |
| `bt` | Low-level Bluetooth, BLE peripheral, Bluetooth HID |
| `sched` | Reminders |
| `media` | Media session read / write |
| `personal_calendar` | Calendar read / write |
| `personal_contacts` | Contacts |
| `personal_sms` | SMS read / write |
| `personal_calls` | Call log |
| `personal` | Master switch for personal data |
| `rf` | NFC, geofence |
| `screen_capture` | Screen-change watching, screen recording |
| `hid` | Virtual HID devices |
| `net` | Traffic query and network block by UID |
| `root` | System-level gate scripts |

</details>

<details>
<summary>Gate scripts</summary>

Gate scripts are command-line entry points the AI calls directly — fewer tokens than `dev api` and better suited to scripting:

| Gate script | Purpose |
| --- | --- |
| `dev` | Unified self-describing entry: capability catalog, usage, execution, direct API calls, route table |
| `scr` | Screen script: dump / shot / tap / input / swipe / key / find / changed / batch |
| `loop` | Local closed-loop executor: dispatch a multi-step plan at once, `PICK → ACT → VERIFY → RETRY` |
| `fast` | "Thinking switch" for accessibility work: temporarily turn off interference |
| `root` | System subcommands: `info` `ps` `kill` `cat` `ls` `rm` `undo` `cp` `mv` `chmod` `chown` `prop` `svc` `pm` `settings` `net` `mount` `journal` `exec` |
| `hid` | One-shot virtual HID executor: `probe` / `create` / `tap` / `text` / `key` / `mouse` |
| `mcp` | Device MCP server (stdio JSON-RPC): `serve` / `list` / `selftest` / `probe` |
| `psx` | List processes |
| `killx` | Kill processes by pid or name pattern |
| `say` | Speak text |
| `media` | Control the currently playing media |
| `notify` | Send a notification |
| `notify-reply` | Reply to a replyable notification on the user's behalf |
| `remind` | Reminders |
| `bt-radio` | Bluetooth app layer: scan / advertise / GATT / RFCOMM |
| `wifi-radio` | Low-level WiFi (based on `iw`): scan (incl. hidden SSIDs) / link / capture |
| `device-control` | Hardware switches |
| `device-status` | One-shot device snapshot |
| `device-ping` | Fastest health check (bridge + accessibility) |
| `dev-calendar` / `dev-clip` / `dev-contacts` / `dev-sms` / `dev-phone` | Personal-data endpoints |
| `dev-dialog` / `dev-verify` | Dialog detection and action verification |
| `dev-geofence` / `dev-nfc` | Geofence and NFC |
| `dev-record` / `dev-sensors` | Screen recording and sensors |
| `getperm` / `grantperm` / `revokeperm` | Query, grant, revoke permissions |
| `_dsh_http.sh` | Shared library: an HTTP client over bash's built-in `/dev/tcp`; not a standalone entry |

`loop` action primitives:

`tap` `tap_text` `double_tap` `long_press` `swipe` `drag` `pinch` `input` `key` `launch` `intent` `scroll` `scroll_find` `scroll_collect` `set_switch` `collect` `repeat` `repeat_until` `back_to` `sleep` `noop`

</details>

---

## Boundaries

- **Not an on-device LLM**: models are not in the APK; inference goes through the API or model service you configure.
- **Not a security sandbox**: the Linux environment does not isolate untrusted code either; in root mode the Agent has read/write access to the whole device.
- **Some permissions cannot be granted silently**: accessibility, screen-recording consent, WiFi / Bluetooth toggles on Android 13+ and similar need your manual confirmation; when the system refuses, the call returns `user_confirmation_required` instead of pretending success.
- **Long tasks may be interrupted**: force-stop, aggressive battery savers, vendor background freezing and reboots can interrupt a task; re-dispatch it.
- **Accessibility cannot read everything**: pure Canvas, games and some protected screens provide no usable node tree.
- **What not to use it for**: do not use virtual input, accessibility or root to bypass risk controls, deceive others, or operate devices you are not authorised to use.

---

## FAQ

**Is root required?** No. Normal mode already runs the engine, compiles, reads files and uses most regular capabilities; root just opens the system-level layer too.

**Does the Linux workspace need root?** No. It runs entirely inside the app sandbox.

**Can it really build an APK on the phone?** Yes — OpenJDK 17 + gradle + aapt2 + apksigner + d8, all available after installing the `android-buildtools` extension.

**Does the full package allow offline chat?** No. The full package contains the whole bionic Node runtime (418.1 MB unpacked, 15292 files) and no model weights. Cloud models still need network access, and extra tools may download dependencies.

**Alpine or Ubuntu?** Alpine by default (small, offline, fast); choose Ubuntu if you need glibc-only prebuilt binaries or the `apt` ecosystem.

**Why can't I find the compiler?** First check whether the current session is on the local or a remote host, then confirm which environment the extension is installed in. Ask the Agent to run `command -v clang` to see the current path.

**I switched devices and my sessions are gone?** The session list follows the current host; switch back to local to see them again.

**The capability "exists" but the Agent doesn't know about it?** All five conditions must hold: ① the implementation is registered in the bridge; ② it is listed in the capability catalog; ③ you have granted its capability switch; ④ the environment manual has been updated; ⑤ the engine has been restarted. Self-check:

```bash
dev
dev api GET /dev/help
dev api GET /dev/routes
```

**How do I open the phone WebUI from a computer?** Enable LAN WebUI in settings, start the proxy and use the one-time code, see [LAN Web UI](docs/LAN_WEBUI.en.md). **This exposes an Agent that can operate files and run commands — use it only on a trusted network and turn it off afterwards.**

**Can I use it alongside a hand-built Linux environment?** Yes; it runs the same engine, the difference is only the runtime layer.

### More things to try

| Task | Where to start |
| --- | --- |
| Import official DeepSeek conversations | [Export format, entry points and size limits](docs/GETTING_STARTED.md#导入官方对话) |
| Continue a session on another device | [Switching devices and pairing](docs/GETTING_STARTED.md#连接其他设备) |
| Run builds only in a remote directory | [SSH workspaces](docs/SSH.md) |
| Open the phone UI in a computer browser | [LAN Web UI](docs/LAN_WEBUI.en.md) |

---

## Disclaimer

Independent community project, **not affiliated with DeepSeek**.

Use only on devices you own or are explicitly authorised to control. The system boundaries of Normal / Shizuku / Root differ completely; in root mode, commands generated by the Agent may modify or delete system files, app data, network rules and device configuration.

You bear the risks and consequences yourself: data loss, app or system damage, an unbootable device, account or terms-of-service risk, and the consequences of root / Shizuku / accessibility / automation.

API usage, data handling and billing rules of model providers are determined by the service endpoint you configure.

---

## Feedback

- [Report a problem or suggest a feature](https://github.com/Soodok/Deepseek-Harness-Local-Android/issues/new/choose) · [Report a security issue privately](SECURITY.md) · [Contributing and local builds](CONTRIBUTING.md)
- QQ group: 1128769016 · [Telegram](https://t.me/+4VN3pYyH6i8yNDA1)

When filing an issue, include the device model, Android version, app version, runtime mode and shortest reproduction steps, and remove keys, accounts and private conversations from logs first.

## Support this project

Everything is free and open source. [Support development via Afdian](https://afdian.com/a/114514soodok) — sponsorship pays for real-device testing and maintenance and unlocks no features.

## Contributors and thanks

Thanks to all contributors; the full list is on [Contributors](https://github.com/Soodok/Deepseek-Harness-Local-Android/graphs/contributors). Thanks also to upstream and the ecosystem: DeepSeek Harness, AOSP, the bionic toolchain, Node.js, ripgrep, OpenSSH, SQLite, FFmpeg, llama.cpp.

The trade-offs of the modular approach and the "endpoint contract / permission bus / capability-surface registry" abstractions reference the module taxonomy in DSHA's "New Life Plan" discussion draft; thanks to **@133563825as-ai** and the **DSHA New Life co-creation team**. That draft was not public when cited; see [docs/ATTRIBUTION.md](docs/ATTRIBUTION.md) for the explanation, scope, timeline and apology.

## License

Unless otherwise stated, repository content (Kotlin, Java, XML, scripts, probes) is under the [MIT License](LICENSE).

`app/src/main/cpp/dsh_alpine.c` and its runtime implementation are also released under the [MIT License](LICENSE), consistent with the repository root license. Third-party original licenses: [NOTICE](NOTICE).
