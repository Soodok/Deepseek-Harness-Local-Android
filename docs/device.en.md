# Android device integration

[Home](../README_EN.md) · [Local development](engineering.en.md)

These implementation notes cover several releases. Available features depend on the installed runtime, Android version and permissions.

**A real PTY, written in native C**
Web terminals look simple but are the hardest layer here. Upstream
`dsh-subprocess-local` fails twice on Android: its process inspector accepts only
`linux` / `darwin` / `win32` and throws `terminal inspection is unsupported on
platform android` (Termux-built node reports `process.platform === "android"`, not
`linux`), and `node-pty` has no Android prebuilt so the collector substitutes a
stub that throws on first call. We patch the inspector to treat `android` as linux
and wrote **581 lines of C** (`dsh_pty.c` + `dsh_pty_exec.c`, `posix_spawn` +
`openpty`), with node-pty replaced by a shim forwarding to that native helper. The
result is a **real bash terminal** — `top`, `vim`, and other tty-requiring programs
work.

**14 Android adaptation patches — bending a desktop engine onto a phone**
The least visible and most laborious part. Upstream assumes a Linux desktop, and
every such assumption is a crash on Android: the PTY platform check; PTC workers
clearing `LD_LIBRARY_PATH` (Android has no ldconfig, so bionic node cannot find
`libz.so.1`) plus a bootstrap path-mapping fallback; 14 modern Web APIs missing
from old WebViews; filesystem path/permission semantics; `openPath` calling
`xdg-open` / `open` / `start`; attachment URI handling; bash reading
`/data/data/com.termux/...` when Termux is installed; `bin/curl` missing
`LD_LIBRARY_PATH`; and the extension-toolchain variables that silently disable
Python / Perl / Git / ImageMagick / Rust inside PTC. Every patch is **fail-fast**:
if upstream refactoring moves an anchor, the build **aborts** rather than warning —
a missing patch means a feature is broken for users.

**Runtime swap with two-phase commit**
Replacing the runtime cannot be "delete then unpack" (leaves a window where nothing
works) nor a naive rename-every-top-level-entry (any interruption leaves a mixed
old/new tree — and completeness checks do **not** catch it: a new `bin/` with an old
`lib/` passes, because they only verify anchor files and node architecture). Since
v1.4.26 we unpack to `engine.staging`, verify it (anchors + executable bit + **ELF
architecture**), write a **`.runtime-swap` intent journal**, rename entries
one-by-one, keep `engine.old` until the engine first reaches Healthy, and on next
launch detect a half-finished swap and recover. This is two-phase commit applied to
a filesystem; having your background process killed by an OEM is normal on Android,
so without it runtime updates are a gamble. See [docs/RUNTIME_SWAP.md](RUNTIME_SWAP.md).

**Run the full Agent engine on your phone**
The official dsh engine (pinned to `0.2.2-rc.5`) runs in the Android app sandbox with its bionic Node.js runtime and toolchain bundled in the APK. No Root, Termux, PC, or proot/Ubuntu container is required. The Agent can work with files, run shell commands, search text, and manage projects; its engine endpoint listens on `127.0.0.1`.

**Preview results where they run**
The Agent can start a local HTTP service and return a `http://127.0.0.1:port` link. Tap it to preview a page or service on the phone, without moving the project to a computer first.

**Make the phone a real Agent workstation**
The Extension Center offers **19 environment extensions** — including Python, Go, Rust, Clang, OpenJDK, Git, Ruby, PHP, Perl, Lua, SQLite, FFmpeg, ImageMagick, OpenSSH, ADB, and Vim. Install or remove them on demand, with three-state status and inline progress. Dependency closures are resolved automatically, packages are SHA-256 checked and atomically published, and install-time shebang repair helps scripts find their interpreters. Downloads can use direct China mirrors (TUNA → USTC → BFSU → Termux official). The Agent can also install and activate extensions itself; self-installing the Android SDK command-line tools was verified in Root mode.

**Bring the dsh plugin ecosystem along**
Settings → Extensions → **Community plugins** lets you search npm for dsh ecosystem plugins and install or uninstall them in the app. Compatibility-filtered results, progress, and failure reasons make plugin setup visible; installed plugins appear in the WebUI panel. **Plugins extend Agent capabilities; environment extensions provide command-line tools.**

**Built-in SSH remote workspaces: edit code on a server from the phone**
[@xiaopb/dsh-hardssh](https://github.com/XiaoPb/dsh-hardssh) ships by default. CI checks out a pinned GitHub commit at build time and compiles it into the runtime — **the plugin source does not live in this repository**. Open the **SSH workspaces** entry in the left sidebar, add a server (or import `~/.ssh/config`), and bind a remote directory as a workspace; inside that session `read` / `write` / `edit` / `bash` run **on the server**, so editing code, running tests, and reading logs stay off the phone. Local workspaces use the in-app directory browser (Android has no OS folder dialog) — DSH-styled since 0.2.10, with an inline **New folder** action — and the host form can **import or generate an SSH key** and show its public half; keys live in the app-private `.ssh` (0600) or under `Documents/dshdata/ssh`. The right-side **SSH** tab provides an xterm Web terminal, upload/download, local port-forward tunnels, and remote commands. Agent tools include `ssh_list` / `ssh_exec` / `ssh_upload` / `ssh_download` / `ssh_tunnel` / `ssh_cluster` plus `remote_ls` / `remote_search` / `remote_status`. Hosts and credentials stay in app-private storage; the engine still listens only on `127.0.0.1` and remote access is an outbound connection. Upgrade the plugin by bumping `HARDSSH_REF` in `.github/workflows/android-build.yml`. See [docs/SSH.md](SSH.md).

**Operate apps with a verified local loop**
Enable the accessibility service and the Agent can control the phone through **21 action primitives**, including taps, text input, swipes, scrolling and search, gestures, launch/intent, repeat, conditions, and collection. Each step follows **PICK → ACT → VERIFY → RETRY**. Screen understanding layers accessibility nodes, OCR, icon recognition, and frame differences; on failure, it can change its anchor, action, or route and return the failure evidence instead of blindly repeating a tap. Conditional `when` branches, optimistic execution, and scenario memory help it handle variation and reuse successful paths.

The timings are measured: a single closed-loop step takes about **1.45 s** (1.13 s to tap + 69 ms to verify); compact verification takes about **5 ms** and is roughly **1/7** the size of a full JSON dump. The OCR chain takes **326–393 ms**, about **4× faster** than the prior 1370–1588 ms measurement; settle adapts to page state (**355–1566 ms**) rather than waiting a fixed 900 ms. A combined multi-function task completed in **7 calls / 64.7 s**; all **7 noisy test pages** passed, and cross-app browser → Settings → return-to-app tasks run reliably. Fast mode thinks on the first accessibility step only. Human-like curved, slightly varied swipe paths and small randomized tap offsets complement the visual checks.

**Accessibility and background at a glance**
A draggable floating status ball shows engine state and the latest action. From the third consecutive accessibility action, a notification updates with the current step; it disappears after 10 seconds without activity. The Agent can also send task-completion notifications. On exit, the app stops the engine and its separate child processes, closes the screen, and destroys the WebView to release about **380 MB** of runtime memory. See [docs/ACCESSIBILITY.en.md](ACCESSIBILITY.en.md) and [docs/NOTIFICATIONS.en.md](NOTIFICATIONS.en.md).

**Voice input that still works in the background**
Tap the floating-ball microphone to open an editable bottom panel; recognized text appears live and can be corrected before sending to the current conversation. Recognition prefers the system service, then a cloud OpenAI-compatible API; the open-source offline plugin [dsh-asr-service](https://github.com/Soodok/dsh-asr-service) is also available. Android-side timing drives the send path, so it works with the app in the background. WebUI input is read back and de-duplicated. On some devices, a brief 1–2 frame visual remnant may still appear at send time due to system composition. See [docs/VOICE_INPUT.en.md](VOICE_INPUT.en.md).

**Use the native WebUI from a computer over LAN**
Settings → Extensions → **LAN WebUI access** exposes the phone's running WebUI at `http://<phone-IP>:3090` on the local network. Each enable generates a random **6-digit code**, copies it automatically, and displays it once. A persistent notification reminds you while access is on; its Stop button really stops the proxy, including in Normal mode, and exiting the engine stops it too. The app-layer proxy supplies the secure-context features the browser needs (random UUID, loopback checks, `/api` same-origin, and WebSocket upgrade) without modifying engine files. The upstream engine refuses `0.0.0.0` binding; LAN access is an explicit app-level switch. See [docs/LAN_WEBUI.en.md](LAN_WEBUI.en.md).

**Keep data and permissions under your control**
The engine listens only on `127.0.0.1`; sessions, credentials, and workspaces stay in the phone's private storage — whether model requests leave the device depends on the model endpoint you configure.

- Sessions and workspaces live under **`Android/data/app.dsh.mobile/files/dshdata`** on external storage — visible in a file manager and easy to copy as a backup
- Upgrading from an older build **migrates** data automatically (copy → verify entry count → delete the old copy; on a count mismatch the original is kept)
- If the external directory is unavailable the app falls back to private storage (uninstalling then loses data)
- ⚠️ **Note**: `Android/data/` is app-specific external storage and is **removed when you uninstall**. Copy it out regularly if you need it long-term; `profiles/` (which holds credentials) always stays in private storage.

The capability bridge listens only on `127.0.0.1:3083`, uses a random token generated at each launch, and injects it only into the engine environment; another app without the token gets `unauthorised`. Normal mode stays in the app sandbox, Shizuku adds adb-level commands, and Root enables full-device access. In Normal mode, a `su` gate blocks child-process escalation.

**Make narrow-screen UI feel native**
Client-side plugins let the sidebar take the full row in portrait while the conversation flow yields; landscape and wide layouts remain unchanged. Settings reflows vertically with a horizontally scrollable top navigation, and the right-side change/code-diff panel becomes a full-screen overlay on narrow screens. All three use the engine's official `dsh.client` mechanism: no engine-source edits, no overwrite on engine upgrades, and uninstall to restore. Four plugin test suites passed **30, 26, 36, and 28 assertions**. See [docs/NARROW_UI.en.md](NARROW_UI.en.md).

**Three privilege tiers, chosen explicitly**
Normal mode is the sandbox default; options whose capability isn't ready are greyed out, and switching tiers restarts the engine. Shizuku offers adb-level access without Root; Root provides full-device read/write. Choose the smallest permission level that fits the task.

## 📚 Feature deep-dives

Every capability has its own document (design trade-offs, measured numbers, troubleshooting):

| Document | What's inside |
|---|---|
| [Accessibility control](ACCESSIBILITY.en.md) | read/tap/type/swipe/long-press/drag via 21 primitives; layered vision, per-step verification; measured ~1.45 s/step |
| [SSH remote workspaces](SSH.md) | built-in @xiaopb/dsh-hardssh: remote workspaces, web terminal, tunnels, `ssh_*` tools; built from GitHub in CI |
| [Closed-loop design notes](LOCAL_CLOSED_LOOP.md) | design and evolution of the on-device decision engine |
| [Narrow-screen UI plugins](NARROW_UI.en.md) | full-width sidebar / settings reflow / full-screen right panel (three client plugins) |
| [LAN WebUI](LAN_WEBUI.en.md) | reverse proxy, 6-digit code, persistent reminder and stop chain |
| [Voice input](VOICE_INPUT.en.md) | dual recognition channels, send de-dup, panel parking, known issue |
| [Desktop pet](pet/README.md) | plugin-driven system overlay: setup and limits ([guide](pet/PET_GUIDE.md)), bridge and internals ([architecture](pet/PET_ARCHITECTURE.md)), shipped features and next steps ([roadmap](pet/PET_ROADMAP.md)) |
| [Notifications & background](NOTIFICATIONS.en.md) | AI progress, task completion, LAN reminder, clean exit |
| [Complex-scenario field notes](COMPLEX_SCENARIOS.md) | noisy pages, cross-app tasks, failure recovery, measured |
| [Fast-path picker](FAST_PATH_PICKER.md) | on-device UI element selection and discrimination |
| [Release notes archive](release-notes/) | per-release `RELEASE_NOTES_*.md` (v1.3.0+) kept out of the repo root |
