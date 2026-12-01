package app.dsh.mobile

/**
 * 关于页「致谢者」与「仓库引用」的数据源（v1.6.0）。
 *
 * 收录有实际依赖、功能接线或可核对署名的项目。
 * 名称一律用仓库原名（英文）：i18n 门禁禁止 Kotlin 字符串字面量里出现 CJK，
 * 而且这些名字本身就是项目标识，翻译反而更难对上。
 */
object RepoCredits {

    /**
     * 贡献者。
     *
     * **收录口径：有可核对的贡献痕迹** —— 三仓（本仓 / dsh-asr-service /
     * dsh-linux-runtime）的提交作者，或本仓的 PR 作者（GitHub API 可查）。
     * 只在聊天里提过建议、或我凭印象记得「好像谁做过」的名字**不收**：
     * 致谢写错人比漏写更糟，用户也认不出来该感谢谁。
     *
     * 2026-11-13 按此口径重核：删掉 0 提交 0 PR 的 PyGuy2（三个仓库都查过），
     * 补上漏掉的 jahdaganj01ki-oss（PR #4）。
     */
    val CONTRIBUTORS: List<String> = listOf(
        "Soodok — project lead: Android shell, engine integration, UI, releases",
        "XiaoPb — pet bridge & mobile-layout plugins, WebView back-stack bridge, assets",
        "xiaowu8848 — theme: dynamic-colour flicker and palette rebuild fixes",
        "xiaoming132887 — build: duplicate META-INF/DEPENDENCIES and packaging fixes",
        "qingjian0 — startup dependency and parallelism regression probe",
        "Masspedro — plugin-market MCP console entry, plugin-install root-cause write-up",
        "henryz78 — data export (issue #31, step 1)",
        "zazha093 — Thai locale",
        "jahdaganj01ki-oss, jahdaganj02ki-sketch — three-language UI, screen-orientation tri-state",
        "skynit — login-dialog rendering diagnosis (WebView compositing), with device evidence",
        "dsh community — plugin ecosystem, bug reports and hands-on testing",
    )

    enum class Category { BUNDLED, OPTIONAL, REFERENCE }

    data class Repo(val name: String, val url: String, val category: Category = Category.BUNDLED)

    val REPOS: List<Repo> = listOf(
        // —— 指定的前五个 ——
        Repo("DeepSeek Harness (upstream host)", "https://github.com/deepseek-ai/DeepSeek-Harness"),
        Repo("DSH Mobile (this app)", "https://github.com/Soodok/Deepseek-Harness-Local-Android"),
        Repo("DSH Linux Runtime (container rootfs)", "https://github.com/Soodok/dsh-linux-runtime"),
        Repo("DSH ASR Service (offline recognition companion app)", "https://github.com/Soodok/dsh-asr-service", Category.OPTIONAL),
        Repo("dsh-mobile-layout (Web UI plugin)", "https://github.com/XiaoPb/dsh-mobile-layout"),

        // —— 引擎与运行时：引擎本体、包管理、端侧推理 ——
        Repo("Node.js (engine runtime, 24.x)", "https://github.com/nodejs/node"),
        Repo("pnpm (offline package manager shim)", "https://github.com/pnpm/pnpm"),
        Repo("ripgrep (engine file search)", "https://github.com/BurntSushi/ripgrep"),
        Repo("Bash (engine shell)", "https://www.gnu.org/software/bash/"),
        Repo("OpenSSL (runtime crypto libraries)", "https://github.com/openssl/openssl"),
        Repo("PCRE2 (ripgrep regex library)", "https://github.com/PCRE2Project/pcre2"),
        Repo("SQLite (runtime database library)", "https://sqlite.org/"),
        Repo("llama.cpp (local embeddings extension)", "https://github.com/ggml-org/llama.cpp", Category.OPTIONAL),
        Repo(
            "bge-small-zh-v1.5 GGUF (on-device embedding model)",
            "https://huggingface.co/CompendiumLabs/bge-small-zh-v1.5-gguf",
            Category.OPTIONAL,
        ),
        Repo("sherpa-onnx (DSH ASR Service dependency)", "https://github.com/k2-fsa/sherpa-onnx", Category.OPTIONAL),
        Repo("ONNX Runtime (DSH ASR Service dependency)", "https://github.com/microsoft/onnxruntime", Category.OPTIONAL),

        // —— 工具链与 rootfs ——
        Repo(
            "Termux packages (engine runtime and extension source)",
            "https://github.com/termux/termux-packages",
        ),
        Repo("termux-app (terminal-view widget)", "https://github.com/termux/termux-app"),
        Repo("Alpine Linux aports (container rootfs upstream)", "https://gitlab.alpinelinux.org/alpine/aports"),
        // Linux 工作台「GUI」形态装的是 Xvfb / xterm / xdotool / libX11 / libXtst ——
        // 全属 X.Org。没有它们点「开始画面」会报 Xvfb: not found。
        Repo("X.Org (optional container GUI)", "https://gitlab.freedesktop.org/xorg/xserver", Category.OPTIONAL),
        Repo("Ubuntu base rootfs (glibc container)", "https://cdimage.ubuntu.com/ubuntu-base/releases/", Category.OPTIONAL),
        Repo("curl (Linux container HTTP client)", "https://curl.se/", Category.OPTIONAL),

        // —— 系统集成：应用直接调用的能力来源 ——
        Repo("Shizuku (permission SDK)", "https://github.com/RikkaApps/Shizuku"),
        Repo("KernelSU (external root solution)", "https://github.com/tiann/KernelSU", Category.OPTIONAL),
        Repo("cloudflared (Termux tunnel extension)", "https://github.com/cloudflare/cloudflared", Category.OPTIONAL),

        // —— 直接依赖的 Android 库 ——
        Repo("Kotlin Coroutines", "https://github.com/Kotlin/kotlinx.coroutines"),
        Repo("Java-WebSocket", "https://github.com/TooTallNate/Java-WebSocket"),
        Repo("Apache MINA SSHD (in-app SSH server)", "https://github.com/apache/mina-sshd"),
        Repo("EdDSA-Java (SSH Ed25519 support)", "https://github.com/str4d/ed25519-java"),
        Repo("XZ for Java (archive handling)", "https://github.com/tukaani-project/xz"),
        Repo(
            "ML Kit Text Recognition (on-device OCR)",
            "https://developers.google.com/ml-kit/vision/text-recognition/v2/android",
        ),
        Repo(
            "Material Components for Android",
            "https://github.com/material-components/material-components-android",
        ),

        // Flutter also provides the full Dart package license list.
        Repo("Flutter", "https://github.com/flutter/flutter"),
        Repo("material_ui", "https://pub.dev/packages/material_ui"),
        Repo("file_selector", "https://pub.dev/packages/file_selector"),
        Repo("dartssh2", "https://pub.dev/packages/dartssh2"),
        Repo("Font Awesome Free (community icons, CC BY 4.0)", "https://github.com/FortAwesome/Font-Awesome/tree/6.7.2/svgs/brands"),

        Repo("dsh-pet-bridge (desktop pet bridge)", "https://github.com/XiaoPb/dsh-pet-bridge", Category.OPTIONAL),
        Repo("dsh-pet-mobile-assets (downloadable pet assets)", "https://github.com/XiaoPb/dsh-pet-mobile-assets", Category.OPTIONAL),
        Repo("dsh-solution-explorer (build-dependent plugin)", "https://github.com/XiaoPb/dsh-solution-explorer", Category.OPTIONAL),
        Repo("dsh-hardssh (build-dependent SSH plugin)", "https://github.com/XiaoPb/dsh-hardssh", Category.OPTIONAL),

        Repo("dsh-pet-android (adapted pet physics, MIT)", "https://github.com/Tony-Chen-Stark/dsh-pet-android", Category.REFERENCE),
        Repo("edge-tts (Edge TTS protocol reference)", "https://github.com/rany2/edge-tts", Category.REFERENCE),
    )
}
