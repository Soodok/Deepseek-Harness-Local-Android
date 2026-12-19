# Local builds and runtime measurements

[Home](../README_EN.md) · [Device integration](device.en.md)

These historical measurements depend on device, cache and runtime version. See the [test protocol and per-run data](STARTUP_MEASUREMENT.md) for context.

## Measured performance

All figures come from real-device / emulator testing, not theory:

| Metric | Measured | Environment |
|---|---|---|
| **Cold start to engine ready** | **3.4 s** | OnePlus 15T (Android 16), real device |
| **Cold start, mainstream phones** | **5 – 6 s** | Mid-range devices from various OEMs |
| **Cold start, weakest device** | **13 s** | Unisoc watch with **3 GB RAM** |
| **Cold start, emulator** | **2.2 – 2.7 s** | x86_64 / 2.5 GB RAM |
| **Memory with parallel services** | **< 400 MB** | Engine + multiple toolchains running together |
| **Android compatibility** | **8.0 → 16** | Requires WebView ≥ Chrome 85 (APIs polyfilled; Chrome 96 verified) |
| **APK size** | **full ~161 MB / lite ~34 MB** | Full bundles Node.js; noruntime downloads it on first launch |
| **Runtime zip** | **130.8 MB → 418.1 MB unpacked, 15292 files** | Same zip for both package flavours |

### Why it is this fast

Most Android agent setups cannot be fast for a **structural** reason: they build a
Linux environment on the device (Termux + apt), run a proot container
(glibc rootfs, 500 MB – 2 GB), or ship a frozen Termux snapshot. All three have to
*prepare* a lot before the engine can start — unpack a rootfs, mount pseudo
filesystems, bootstrap a package index.

DSH Mobile has **no layer in between**:

| Approach | What sits between you and the engine | Cold start |
|---|---|---|
| Termux, manual setup | Perl/bash boot chain + apt + env init | minutes |
| proot + Ubuntu | kernel → proot → glibc → distro → Node | 10 s+, fails on weaker devices |
| Frozen snapshot | unpack rootfs → fix paths → start | tens of seconds |
| **DSH Mobile** | **— straight `execve` of bionic Node** | **~3 s** |

The entire runtime dsh needs is compiled to **Android-native (bionic) binaries and
shipped inside the APK**. The runtime does not need to "boot" — it is already there.
Cold start really only does three things: unpack (first launch only), start Node,
wait for the loopback port.

That a 3 GB Unisoc watch runs this at all is the architecture proving itself:
proot + glibc would not even fit its rootfs in that much RAM.

## 🔨 Compiling on the Phone

This is the part we most want to emphasise, and the part where most alternatives fall
short — **the broadest compilation environment**. Others either let you run scripts or
leave you to wrestle a toolchain together yourself. Here it is one tap, then you compile.

**20 toolchains, one-tap install, ready to build.**

> The Extension Center carries **57 entries** across 8 categories (build, cross-compiling, debugging, reverse analysis, language runtimes, system & multimedia, terminal tools, networking). **These 20 toolchains are the compiling-related ones**; the rest are capability packages the agent calls directly — reverse engineering (radare2, jadx, binwalk and friends), networking (tailscale, wireguard, frp), debugging (gdb, strace, valgrind).

### Not "can run a script" — a complete build chain

| Category | Toolchain | Binaries |
|---|---|---|
| **C / C++** | Clang / LLVM | `clang` `clang++` **`make`** |
| **JVM** | OpenJDK 17 | `java` **`javac`** `jar` |
| **Android build** | android-buildtools | `aapt` `aapt2` **`apksigner`** **`gradle`** `d8` |
| **Build system** | CMake | `cmake` |
| **Rust** | Rust | `rustc` `cargo` |
| **Go** | Go | `go` `gofmt` |
| **Python** | Python | `python3` `pip3` |
| **Other languages** | Ruby / PHP / Lua / Perl | `ruby` `gem` `php` `lua` `perl` |
| **Version control** | Git | `git` |
| **Archiving** | Archivers | `zip` `unzip` `xz` |
| **Media** | FFmpeg / ImageMagick | `ffmpeg` `ffprobe` `magick` `convert` |
| **Database** | SQLite | `sqlite3` |
| **Remote** | OpenSSH / ADB | `ssh` `scp` `adb` `fastboot` |
| **Local inference** | llama.cpp | `llama-server` `llama-cli` `llama-embedding` |
| **Editor** | Vim | `vim` |

### Three build chains, all verified on a real phone

**① Native C / C++** — clang + make + cmake. Produces `.so` files and builds NDK projects.

**② Java / Android** — OpenJDK 17 + gradle + aapt2 + apksigner + d8. **This is a genuinely
complete chain that produces an APK**; we used it to build this project's own extensions on
the phone.

There is a trap on this path worth knowing: the gradle launcher bundled inside
`android-buildtools` is **broken out of the box** on Android's toybox environment —
`/system/bin/xargs` is the toybox build and does not strip quotes, so it passes
`"-Xmx64m"` to the JVM verbatim and you get `Could not find or load main class "-Xmx64m"`.
The bundled JDK also hardcodes `user.home` and `java.io.tmpdir` to fixed paths from some
external environment. We patch all of this at install time (issue #86); it now works on
first use.

**③ More languages** — rustc / cargo, go, python, ruby, php, lua, perl. Each installs from
its own closure, with SHA-256 verification and atomic publication.

### Compatibility: two legs, no gap

Of the three pillars, compatibility is the easiest to overlook and the most practical:

| What you need to run | Which path |
|---|---|
| Standard Node / Python / Go / Rust / C toolchains | **Native bionic** (2.3 s start, local toolchain ready to use) |
| Prebuilt CLIs published only for glibc | **Linux container** (Ubuntu rootfs, dependencies via `apt`) |
| Arbitrary system software via `apk add` / `apt install` | **Linux container** (Alpine or Ubuntu) |
| glibc-only libraries such as jemalloc / libnuma | **Linux container** (complete glibc 2.39 userland) |

**Both paths share the same engine code, the same `$DSH_HOME`, and the same workspaces.**
Switching paths needs no reinstall, no reconfiguration, and no second app.

Getting both working while keeping second-level startup is the hardest part of this
project. **We made both work out of the box.**

### When you need glibc: Linux Workspace

**Optional, off by default.** It is a **self-built rootless userland container**:

| Property | How it is done |
|---|---|
| No `ptrace` | seccomp BPF traps selected syscalls + `SIGSYS` handler |
| No user namespaces | Fixed base `0x2000000000`, `ET_EXEC` non-PIE, self-written ELF loader |
| No `chroot` | Userland path translation; `/proc` `/sys` `/dev` passed through from the host |
| No Root required | Runs entirely inside the app sandbox |
| Bidirectional port mapping | seccomp rewrites both guest-side and host-side ports |

On first start the container takes over the guest userland via `self-reexec`; from then on
it is an ordinary Linux process tree.

Two rootfs choices:

| Distro | libc | Package manager | Source | Compressed | Unpacked |
|---|---|---|---:|---:|---:|
| **Alpine 3.22** | musl | `apk` | **Bundled in the APK, works offline** | 3,979,016 B | 8,510,313 B |
| **Ubuntu 24.04 base** | glibc 2.39 | `apt` | Downloaded on first use | 29,936,675 B | 100,784,109 B |

Measured: container start **31 ms**; Ubuntu cold start **2.6 – 4.2 s**; Alpine cold start
**around 0.1 s**. Ubuntu is an order of magnitude slower than Alpine, which is determined by
the distribution's own overhead (glibc + init script chain), not a loader defect.

**Note**: this is not a security sandbox. It provides compatibility and performance;
it does **not** isolate untrusted code.

### If it builds, it runs

Build it, then start a local service and preview it in the in-app WebView:

> "Create a project in the current workspace, compile it, start a dev server, and send me the 127.0.0.1 preview link."

The Agent will actually do it: create the directory → write code → `make` / `gradle build` →
start the service → hand you the loopback link.

For web projects, open the local HTTP address in the in-app preview.
