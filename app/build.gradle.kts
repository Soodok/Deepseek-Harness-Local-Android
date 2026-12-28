import java.io.File
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.util.Base64
import java.util.Properties
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
}

// 构建目标 ABI 可由 -Pabi=x86_64 覆盖（CI 双架构矩阵 / 模拟器测试用），默认真机 arm64
val targetAbi = (project.findProperty("abi") as String?) ?: "arm64-v8a"

// ── 自带网页内核（Gecko）开关 ─────────────────────────────────────────────
// -PwithGecko=true 时打进 GeckoView 并要求使用 LowBrowserActivity；
// 默认 false，标准包不含任何内核依赖，体积与产物与以前完全一致。
//
// 为什么不用 product flavor：本项目 CI 与发布脚本大量依赖 assembleDebug /
// assembleRelease 这类**不带变体前缀**的任务名与 APK 路径，加 flavor 会把它们
// 全部改写成 assembleStandardDebug / apk/standard/debug/...，改动面远大于收益。
// 用属性开关把「内核只出现在用户显式要求的构建里」这件事做到同样效果，
// 而默认构建保持零影响。等 low 包真的要进入发布矩阵，再迁移到 flavor。
val withGecko = (project.findProperty("withGecko") as String?) == "true"

// ── 自动更新链接：Fork 构建自动指向 Fork ─────────────────────────────────
// Soodok 上游构建原样保留；Fork 构建（GITHUB_REPOSITORY owner != Soodok）时
// 由 scripts/apply-fork-links.py 用正则把 Soodok/Deepseek-Harness-Local-Android
// 替换为 <owner>/Deepseek-Harness-Local-Android，再生成 RepoConfig.kt。
// 产物只写 build/generated，不污染工作树；可用 -PupdateRepo=OWNER/REPO 覆盖。
val updateRepoDefault = "Soodok/Deepseek-Harness-Local-Android"
val updateRepo = (project.findProperty("updateRepo") as String?)
    ?: System.getenv("GITHUB_REPOSITORY")?.takeIf { it.isNotBlank() }
    ?: updateRepoDefault
val repoConfigDir = layout.buildDirectory.dir("generated/repoConfig").get().asFile
val runtimeAssetsDir = layout.buildDirectory.dir("generated/runtimeAssets").get().asFile
val indexResDir = layout.buildDirectory.dir("generated/indexRes").get().asFile
// ── 固定 debug 签名材料（**不入库**，见 docs/RELEASE.md §3）─────────────────
// 目的不是"更安全"，而是"签名稳定"：AGP 默认 debug key 是每台机器首次构建时随机
// 生成的，CI runner 每次都是干净 HOME → 每个 edge/preview 的 debug 包签名都不同，
// 互相无法覆盖安装，自动更新在 debug 渠道上等于不存在。
//
// 但"稳定"不需要靠把私钥提交进仓库来换。解析顺序：
//   1. CI / 自定义：`DSH_DEBUG_STORE_FILE` 环境变量（CI 从 DEBUG_KEYSTORE_BASE64
//      secret 解码到构建目录后指过去）或 `-PdshDebugStoreFile=...`；
//   2. 本地：`debug-signing/dsh-debug.keystore`（已 gitignore，从团队密码库取）；
//   3. 都没有：**不覆盖** debug signingConfig，退回 AGP 默认 ~/.android/debug.keystore。
//      此时产物只与本机构建互相可覆盖 —— 日常开发够用，但不可用于分发。
//
// 与 release 的分界：release 缺私钥 = 正式包构建失败（发布物不能没有身份）；
// debug 缺私钥 = 退化为本机默认 key，不阻断任何人开发。
val debugSigningProps = Properties().apply {
    val f = rootProject.file("debug-signing/dsh-debug.properties")
    if (f.isFile) f.inputStream().use { load(it) }
}

fun debugSetting(envName: String, propName: String): String? =
    System.getenv(envName)?.takeIf { it.isNotBlank() }
        ?: (project.findProperty(propName) as String?)?.takeIf { it.isNotBlank() }
        ?: debugSigningProps.getProperty(propName)?.takeIf { it.isNotBlank() }

val debugStorePath = debugSetting("DSH_DEBUG_STORE_FILE", "dshDebugStoreFile")
val debugKeystoreFile: File? = if (debugStorePath != null) {
    // 显式指定却不存在 → 立即失败。静默回落会让人以为用的是共享 key，
    // 实际产出的是 runner 随机 key 的包（正是本机制要消灭的坑）。
    // 注意 Windows 上 "/tmp/x" 对 java.io.File 不算绝对路径，这里一并按 POSIX 绝对路径处理。
    val f = File(debugStorePath).let {
        if (it.isAbsolute || debugStorePath.startsWith("/")) it.absoluteFile else rootProject.file(debugStorePath)
    }
    if (!f.isFile) {
        throw GradleException("DSH_DEBUG_STORE_FILE 指向的 keystore 不存在：${f.absolutePath}")
    }
    f
} else {
    rootProject.file("debug-signing/dsh-debug.keystore").takeIf { it.isFile }
}
// 口令**随机生成**（scripts/make-debug-keystore.sh），故意不留默认值：
// "keystore 泄漏" + "口令是公开常量" 叠加就等于私钥泄漏。缺口令时下面直接失败。
val debugStorePassword = debugSetting("DSH_DEBUG_STORE_PASSWORD", "storePassword")
val debugKeyAlias = debugSetting("DSH_DEBUG_KEY_ALIAS", "keyAlias") ?: "dsh-debug"
val debugKeyPassword = debugSetting("DSH_DEBUG_KEY_PASSWORD", "keyPassword") ?: debugStorePassword
val debugSigningReady = debugKeystoreFile != null
// AGP 在配置期会检查 sourceSets 目录；先建空目录，任务稍后再填内容。
listOf(repoConfigDir, runtimeAssetsDir, indexResDir).forEach { it.mkdirs() }

// CI 的 ubuntu runner 通常只有 python3；本地 Windows 只有 python。构建期脚本统一走这里。
fun hasCommand(cmd: String): Boolean = runCatching {
    val p = ProcessBuilder(cmd, "--version").redirectErrorStream(true).start()
    p.waitFor() == 0
}.getOrDefault(false)
val pythonCmd = if (hasCommand("python3")) "python3" else "python"

val generateRepoConfig by tasks.registering {
    val template = file("src/main/java/app/dsh/mobile/engine/RepoConfig.kt.tmpl")
    val outFile = File(repoConfigDir, "app/dsh/mobile/engine/RepoConfig.kt")
    inputs.file(template)
    inputs.property("updateRepo", updateRepo)
    outputs.file(outFile)
    doLast {
        outFile.parentFile.mkdirs()
        val script = rootProject.file("scripts/apply-fork-links.py")
        val rc = providers.exec {
            commandLine(
                pythonCmd, script.absolutePath,
                "--repo", updateRepo,
                "--in", template.absolutePath,
                "--out", outFile.absolutePath,
            )
            isIgnoreExitValue = true
        }.result.get().exitValue
        if (rc != 0 || !outFile.isFile) {
            throw GradleException("generateRepoConfig failed (exit=$rc): $updateRepo")
        }
    }
}
tasks.named("preBuild") { dependsOn(generateRepoConfig) }
tasks.matching { it.name.startsWith("compile") && it.name.contains("Kotlin") }
    .configureEach { dependsOn(generateRepoConfig) }

// ── Release 签名（v1.4.18）────────────────────────────────────────────────
// 正式包必须用固定 keystore 签名，否则老用户无法覆盖升级。签名材料**绝不入库**
// （keystore/ 已在 .gitignore）：
//   · CI：从 RELEASE_KEYSTORE_BASE64 secret 解码到 keystore/dsh-release.keystore，
//     并把 DSH_RELEASE_* 环境变量传给 Gradle（见 .github/workflows/android-build.yml）；
//   · 本地：keystore/release.properties（与 keystore 同目录、同样不进 git）。
// 两者都没有时 releaseSigningReady=false：assembleRelease 仍能编译，只是产出
// app-release-unsigned.apk —— debug 构建与无 secret 的 fork/PR 因此不受影响。
val releaseProps = Properties().apply {
    val f = rootProject.file("keystore/release.properties")
    if (f.isFile) f.inputStream().use { load(it) }
}

fun releaseSetting(envName: String, propName: String): String? =
    // CI 里 env 变量即使 secret 未配置也会被设为空字符串（而不是不存在），
    // 必须先判空再回落到 keystore/release.properties，避免空 env 覆盖本地签名材料。
    System.getenv(envName)?.takeIf { it.isNotBlank() }
        ?: releaseProps.getProperty(propName)?.takeIf { it.isNotBlank() }

val releaseStorePath = releaseSetting("DSH_RELEASE_STORE_FILE", "storeFile")
    ?: rootProject.file("keystore/dsh-release.keystore").absolutePath
val releaseKeystoreFile: File = File(releaseStorePath).let {
    if (it.isAbsolute) it else rootProject.file(releaseStorePath)
}
val releaseStorePassword = releaseSetting("DSH_RELEASE_STORE_PASSWORD", "storePassword")
val releaseKeyAlias = releaseSetting("DSH_RELEASE_KEY_ALIAS", "keyAlias") ?: "dsh-release"
val releaseKeyPassword = releaseSetting("DSH_RELEASE_KEY_PASSWORD", "keyPassword")
    ?: releaseStorePassword
val releaseSigningReady = releaseStorePassword != null && releaseKeystoreFile.isFile

// 发布物必须有身份：显式传 `-PrequireReleaseSigning=true`（CI 发布链路 / 本地出正式包）
// 时，缺签名材料让 packageRelease **直接失败**，而不是悄悄产出 app-release-unsigned.apk
// 被误当正式包上传。
// 不传该属性时维持原来的"能编就编"：fork / PR 没有 secrets 也能正常构建。
val requireReleaseSigning =
    (project.findProperty("requireReleaseSigning") as String?)?.toBoolean() == true
tasks.matching { it.name.startsWith("packageRelease") }.configureEach {
    doFirst {
        if (requireReleaseSigning && !releaseSigningReady) {
            throw GradleException(
                "缺少 release 签名材料，拒绝产出未签名的正式包。\n" +
                    "配置 RELEASE_KEYSTORE_BASE64 / RELEASE_STORE_PASSWORD（见 docs/RELEASE.md §2），\n" +
                    "或去掉 -PrequireReleaseSigning=true（仅供内部/PR 构建）。",
            )
        }
    }
}

// ── 运行时索引验签公钥（构建期从正式 keystore 导出，不入库）──────────────
// 索引用 APK 正式签名密钥签（见 publish-release），所以验签公钥必须来自同一把 key。
// 这样 Fork 用各自的 keystore 自动得到各自的公钥，不需要提交/手工替换 PEM。
// 无签名材料（PR / 本地无 keystore）时生成空文件：App 仍可回退到「自身签名证书」验签，
// 但 debug 包无法验证 release 签名的索引（云更新入口会明确失败，不影响启动）。
val indexPubKeyProp = (project.findProperty("indexPubKey") as String?)?.takeIf { it.isNotBlank() }

fun extractPublicKeyPem(keystore: File, password: String, alias: String): String {
    val certFile = File.createTempFile("dsh-index-cert", ".pem")
    try {
        val keytoolName = if (System.getProperty("os.name").lowercase().contains("win")) "keytool.exe" else "keytool"
        val keytool = File(System.getProperty("java.home"), "bin/$keytoolName").absolutePath
        val pb = ProcessBuilder(
            keytool, "-exportcert", "-rfc",
            "-alias", alias,
            "-keystore", keystore.absolutePath,
            "-storepass:env", "DSH_INDEX_STOREPASS",
            "-file", certFile.absolutePath,
        )
        pb.environment()["DSH_INDEX_STOREPASS"] = password
        pb.redirectErrorStream(true)
        val p = pb.start()
        val output = p.inputStream.bufferedReader().readText()
        if (p.waitFor() != 0) throw GradleException("keytool exportcert failed: $output")
        val cert = CertificateFactory.getInstance("X.509")
            .generateCertificate(certFile.inputStream())
        val der = cert.publicKey.encoded
        val b64 = Base64.getMimeEncoder(64, byteArrayOf('\n'.code.toByte())).encodeToString(der)
        return "-----BEGIN PUBLIC KEY-----\n$b64\n-----END PUBLIC KEY-----\n"
    } finally {
        certFile.delete()
    }
}

val generateIndexPubKey by tasks.registering {
    val outFile = File(indexResDir, "raw/runtime_index_pub.pem")
    val explicit = indexPubKeyProp?.let { rootProject.file(it) }
    val keystore = releaseKeystoreFile
    val password = releaseStorePassword
    val alias = releaseKeyAlias
    outputs.file(outFile)
    outputs.upToDateWhen { false }
    doLast {
        outFile.parentFile.mkdirs()
        val pem = when {
            explicit != null && explicit.isFile -> explicit.readText()
            keystore.isFile && !password.isNullOrBlank() -> try {
                extractPublicKeyPem(keystore, password, alias)
            } catch (e: Exception) {
                logger.warn("index pubkey: cannot export from keystore: ${e.message}")
                ""
            }
            else -> ""
        }
        outFile.writeText(pem.ifBlank { "\n" })
        if (pem.isBlank()) {
            logger.lifecycle("index pubkey: none (cloud runtime updates disabled for this build)")
        } else {
            logger.lifecycle("index pubkey: generated from release keystore (${pem.length} bytes)")
        }
    }
}
tasks.named("preBuild") { dependsOn(generateIndexPubKey) }
tasks.matching { it.name.startsWith("merge") && it.name.endsWith("Resources") }
    .configureEach { dependsOn(generateIndexPubKey) }
tasks.matching { it.name.startsWith("process") && it.name.endsWith("Resources") }
    .configureEach { dependsOn(generateIndexPubKey) }

android {
    namespace = "app.dsh.mobile"

    // 内核宿主实现按开关二选一：gecko 版真正接 GeckoView，nogecko 版是同名空壳，
    // 这样 AndroidManifest 可以无条件声明 LowBrowserActivity，标准包也不会缺类。
    sourceSets.getByName("main") {
        java.srcDir(if (withGecko) "src/gecko/java" else "src/nogecko/java")
    }
    // CI 上 compileSdk=35；本地 SDK 只有 33/36/36.1 时可临时降/升到此值，
    // compileSdk 仅决定编译期 API 可见性，不影响运行时行为（targetSdk=28 才是生效阈值）。
    compileSdk = 36

    // NDK 版本**写死**，别依赖 AGP 默认值。AGP 8.5.2 的默认就是 26.1.10909125，但
    // 默认值会随 AGP 升级漂移；而 CI 按版本号判断"是否已就绪"（见
    // .github/workflows/android-build.yml 的 native 组件预装步骤）。写死之后
    // 本地 / CI / 文档三处的版本号才对得上，构建产物也可复现。
    ndkVersion = "26.1.10909125"

    buildFeatures {
        // 需要 BuildConfig.HAS_GECKO：MainActivity 据此把启动交给 LowBrowserActivity。
        // 默认构建的字段值是 false，行为与之前完全一致。
        buildConfig = true
    }

    defaultConfig {
        applicationId = "app.dsh.mobile"
        buildConfigField("boolean", "HAS_GECKO", withGecko.toString())
        minSdk = 26
        // 关键决策：targetSdk 28 —— sideload 分发，豁免 Android 10+ 的 W^X 限制，
        // 允许从 filesDir 直接 execve bionic 二进制（Termux 同款策略）。
        targetSdk = 28
        // v1.6.0-beta.1（2026-11-11）：无障碍记忆系统 v2（录制→剪枝→向量检索→重放→修正→面板）。
        // versionCode 必须大于已发布的 375（v1.5.5-beta.1），否则已在跑旧版的用户会被判降级。
        // v1.6.0-beta.2（2026-11-12）：API 暴露面补全（79 条隐形端点登记、反向对账修前缀过滤、
        // 7 个 GET 端点吃 query、5 条用户数据路由、蓝牙/HID/包可见性/精确闹钟四类就绪判据修正）。
        // v1.6.0-beta.3（2026-11-13）：扩展中心多版本状态改为条目级判定
        // （ExtensionVersionPlan），换版本必须先卸载当前版本。
        // v1.6.0-beta.4（2026-11-13）：并行会话的改动归一 —— 强调色覆盖资源层取色 +
        // 阻断 AppCompat 改写 uiMode、Linux 装包成功标记逐包核验 + glibc 发行版 Node
        // 走官方包 + DNS 代理 socket 存活自愈、loader PATH 搜索链在 bind 挂载点断链。
        // v1.6.0-beta.5（2026-11-13）：双端会话同步 v1 落地 —— 撤回 PR #105 的 .jsonl 协议
        // （实测 0/503 命中、zstd 前缀快进 0/20 不成立），改为整文件 sha256 + 三方比较；
        // 同时收回全局明文 HTTP 放开，network_security_config 恢复仅放行回环。
        // v1.6.0-beta.6（2026-11-13）：双端同步入口暂时隐藏（PEERSYNC_UI_ENABLED=false）——
        // 电脑侧还要自己起 tools/peersync/pc-sync-server.mjs，门槛太高；
        // PeerSyncActivity 与 /dev/peersync 全部保留，改回 true 即恢复。
        // v1.6.0-beta.7（2026-11-13）：1.6.0「用起来变卡」的性能回归 ——
        // TurnWatcher 每 1.5 秒给每次会话写入都整份解压 zstd（29.5 MB 会话 → 233 MB
        // 明文 / 1.8 秒 / 子进程峰值 799 MB），现改为三道闸 + 按帧序号增量，
        // 常态开销降到几百字节；目录遍历也按 5 轮节流。
        // versionCode 继续单调递增：375 → 376 → 377 → 378 → 379 → 380 → 381 → 382 → 383 → 384。
        // v1.6.0-beta.8（2026-11-14）：独立 Flutter 原生聊天界面与 Android host bridge。
        // v1.6.0-beta.9（2026-11-14）：Claude 风格视觉复做、手机几何与交互回归。
        // v1.6.0-beta.10（2026-11-14）：极简炭黑对话页面与演示消息身份修复。
        // v1.6.0-beta.11 / beta.12（2026-11-14 13:40 / 13:45）：模型/文件/权限选择，局部玻璃面板与异步派发修复。
        // v1.6.0-beta.13 (2026-11-14): 悬浮运行环境顶栏、Bionic/Alpine 状态与 SSH 管理入口。
        // v1.6.0-beta.14 / beta.15（2026-11-14 15:48 / 16:12）：结构化工具UI与审查修复后的预览。
        // v1.6.0-beta.34（2026-11-16）：对话正文只显示人类正文与助手回复，system/developer
        // 及注入型 user/message 不再平铺（仍完整保留在 journal 与 Web 日志里）；
        // 回合失败改为可读原因，缺凭据时明确提示登录或添加 API Key。
        // v1.6.0-beta.35（2026-11-16 21:00）：主会话左上角改为会话抽屉入口（真实子会话仍用返回箭头）；
        // 模型胶囊 34dp 表面/48dp 触控；自绘原生模糊玻璃 + 页面柔光背景；
        // 子代理入口按真实目录出现/消失；发送与停止合并为同一槽位（停止防连点、失败可重试）。
        // v1.6.0-beta.36 (2026-11-17 14:04): model labels, turn notices, compact settings and persisted display size.
        // v1.6.0-beta.42 (2026-11-17 21:28): the Connection channel nests the
        // plugin's own {ok,value} inside its {ok,value}; both layers are unwrapped.
        // v1.6.0-beta.45 (2026-11-17 23:20): Web 端编辑态挂在分叉会话上、取消编辑
        // 把草稿还回输入框，并在输入区画出可取消的编辑横条。
        // v1.6.0-beta.46 (2026-11-18 00:20): 编辑横条改浮在输入卡片上方（原先留在零高
        // 锚点的常规流里，压住输入框文字、点不中）；主题色改用 rc.2 真实存在的
        // --dsw-alias-* 令牌（原 --dsh-ink/--dsh-paper 在浅色主题下是白字压浅蓝）。
        // v1.6.0-beta.47 (2026-11-18 00:40): 回答身份改读 data.finalNode（rc.2 真实形状），
        // 修好 Web 端分享误报"没有正文"与重新输出/撤回定位不到回合。
        // v1.6.0-beta.48 (2026-11-18 00:50): 新增 ShareBridge（DshAndroidShare）——WebView
        // 没有 navigator.share，应用的「系统分享」现在走真实 ACTION_SEND + FileProvider。
        // v1.6.0-beta.49 (2026-11-18 01:36): 原生端撤回/编辑/重新输出前向 Host 现查回合表
        // （原先只在页面绑定那一刻读一次，页面打开后才结束的回合不在表里，确认框会谎报
        // "这一段没有改动文件"，而 Host 其实有该回合的文件快照）。
        // v1.6.0-beta.50 (2026-11-18 02:16): 冲突响应兼容——turn-rewind 的 conflict 结果把
        // conflicts 放在顶层（没有 files 键），原来只读 files.conflicts，导致提示
        // "这些文件在这一轮之后被改过，没有覆盖：" 后面没有任何文件名。
        // v1.6.0-beta.51 (2026-11-18 03:12): 撤回改成「先 fork 会话，成功之后才还原文件」。
        // 旧顺序是先回滚文件再 fork：fork 一失败，文件已经被改回去而会话没分叉，界面报
        // 失败却已造成不可见的改动，且重试时自己写回去的内容会被当成"回合之后被外部改过"。
        // v1.6.0-beta.52 (2026-11-18 03:45): 失败原因说人话——插件与原生端都把 kebab 错误码
        // （session-busy 这类）换成一句可读文案；不认识的错误保留原文，不编造原因。
        // v1.6.0-beta.56 (2026-11-18 07:10): 入淡的起点交给宿主报告的首帧显示事件。
        // beta.55 把计时挂到 Dart 的 post-frame，但冷启时这一页要 5–8 秒才真正可见，
        // 那时 260ms 早跑完（实测 v1.mp4 逐帧 31.5 → 233.6）。现在原生侧
        // onFlutterUiDisplayed → MethodChannel "firstFrameShown" → LaunchFade 起跳，
        // 并保留 consumeFirstFrame 兜住"订阅晚于事件"的时序。
        // v1.6.0-beta.55 (2026-11-18 06:35): 入淡从「首帧被看见之后」开始计时。
        // beta.54 已经挂上 LaunchFade，但动画在 initState 里 forward()：冷启时首页要等
        // SurfaceView 拿到 buffer 才被看见，那时 260ms 早已跑完，第一眼就是不透明
        // （实测 w3.mp4 逐帧 31.6 → 230.3，一跳到底）。改挂 post-frame 回调后，
        // 屏幕上先出现一帧完全透明（透出 Web 页），再从它开始浮上来。
        // v1.6.0-beta.54 (2026-11-18 06:15): 入场淡化画到 Flutter 自己身上。
        // beta.53 把窗口设成 translucent + 透明底，解决了「整屏纯色 1.9-4 秒」，
        // 但逐帧量（x4.mp4，20fps 采样）显示内容仍是一次硬切：44.5 → 218 只隔一帧。
        // 原因是 Flutter 画在独立的 SurfaceView 图层里，由 SurfaceFlinger 单独合成，
        // 不跟随宿主窗口的 activityOpenEnterAnimation。现在改成内容首帧 alpha=0，
        // 260ms decelerate 浮到 1（LaunchFade），窗口保持透明，底下 Web 页透出来。
        // v1.6.0-beta.53 (2026-11-18 04:45): 原生对话页改用专用主题 + 浅色启动图 + 淡入淡出。
        // 原先沿用全站 Theme.Dsh，深色系统下 windowBackground 是 #101418，Flutter 引擎冷启到
        // 第一帧之间显示这层近黑背景，实测逐帧亮度从 45 掉到 16.5 并持续 1.9 秒（sw2.mp4），
        // 然后硬切成浅色会话页 —— 与「Web 自然消散、原生渐变浮现」正好相反。
        // v1.6.0-beta.57 (2026-11-18 07:35): 改用 TextureView 渲染（NativeChatActivity.getRenderMode）。
        // 这是「原生渐变浮现」六轮失败的真正分水岭：SurfaceView 的画面由 SurfaceFlinger
        // 单独合成在独立图层上，不参与宿主窗口 alpha——于是 Dart 侧把 opacity 从 0 淡到 1、
        // 窗口动画怎么配都没用，屏幕上永远是第一帧整块出现（beta.53~beta.56 三次录屏逐帧
        // 亮度 31.5 → 228~233 单帧跳变）。TextureView 是普通 View，合成进窗口图层，
        // alpha 才真正作用到内容上。
        // v1.6.0-beta.58 (2026-11-18 09:40): 入场改「Web 截屏底图」方案。
        // beta.53~beta.64 试遍窗口淡入淡出、TextureView、Dart 侧 alpha、窗口 alpha 阶梯，
        // 逐帧亮度取证全是单帧硬切（31.5 → 228~233）。真正的空窗来自 WebView 切后台后
        // 不再合成、而窗口又是 translucent 透明底，屏幕上留一段纯黑（beta.52 sw2.mp4
        // 亮度 45 → 16.5 持续 1.9 秒）。现在点击那一刻用 PixelCopy 拍下 Web 那一屏，
        // 随 Intent 带进原生页铺在最上层，冷启全程显示「刚才那一页」，首帧画好后再用
        // 260ms 溶掉底图 —— alpha 叠在已经画完的静态画面上，不再受冷启动帧率牵连。
        // v1.6.0-beta.59 (2026-11-18 09:50): 底图溶解改手写台阶 + 720ms。
        // beta.58 底图确实顶住了冷启（logcat: backdrop attached 1080x2340，录屏里那段
        // 纯黑空窗变成「刚才那一页」），但 260ms 的 ViewPropertyAnimator 实际拖到 614ms
        // 才回调 onAnimationEnd，中间一帧都没上屏 —— 底图撤得太快，屏幕上仍是一次硬跳。
        // 现在每 60ms 直接把 alpha 降一级（共 12 级），卡住也不会永远挂着。
        // v1.6.0-beta.60 (2026-11-18 10:05): 给底图取图加耗时日志，定位点击瞬间的 ANR 归因
        // （PixelCopy 手上还是 10MB Bitmap 分配，需要数据说话，不猜）。
        // beta.65~beta.77 收敛路径（最终形态，逐帧录屏取证见 docs/reports 的 validation 3.8）：
        // · 覆盖层必须是 TYPE_APPLICATION_PANEL 独立子窗口，且撤层时不能 recycle bitmap
        //   （否则 Canvas: trying to use a recycled bitmap 崩溃）。
        // · 就绪判据只信「中心区亮度」PixelCopy 采样；「与底图不同」会把纯黑误判成已画好。
        // · backdropImage 读落盘 PNG，不读还挂在 post 队列里的 Bitmap。
        // · 交接顺序：precacheImage → endOfFrame → releaseBackdrop → 再开始淡。
        //   少任一步都会先露出空白页或多留一层覆盖。
        // · 淡化按渲染帧推进 12 步（Ticker），不按墙钟：冷启动 3~5 帧/秒，
        //   AnimationController 的墙钟折算会让第一个 tick 直接到 1.0，仍是一帧硬切。
        // v1.6.0-beta.78 (2026-11-18 15:5x): 输入区改真透明玻璃悬浮（专用 composerGlass：
        // 8px 局部模糊、alpha .34 填充、无描边无外阴影，减少动效/高对比走 .97 fallback），
        // 发送/停止圆面 36dp 图标 20dp、权限与附件圆面 34dp（glyph 20/18dp），触控仍由
        // 48dp 目标兜底；原生 TurnNotice 默认单行小字号摘要，整行点开才有原因/建议/代码/
        // 脱敏详情/复制；Web 端把官方 conversation.chat.node 的 turn-error 那一格换成
        // 同一套折叠提示（只换渲染器，脱敏沿用上游 displayFailure）。
        // v1.6.0-beta.79 (2026-11-18): 消息视口上下边缘渐变模糊；首末与无障碍模式归零。
        // v1.6.0-beta.80 (2026-11-19): 顶部栏与输入区改为真正悬浮在对话之上（玻璃采样到正文，
        // 输入区高度按可用空间封顶，正文可滚动贯通到两个浮层之下）。
        // v1.6.0-beta.86 (2026-11-19): 模糊层只覆盖带内侧 71%，其余交给遮盖尾段，带尾硬跳移到遮盖仍不透明处。
        // v1.6.0-beta.87 (2026-11-20): Extend transcript softening to the composer gutters.
        // v1.6.0-beta.90 (2026-11-21 05:24): ARM64 release validation for staggered menu reveal and accepted-send/edit haptic feedback.
        // v1.6.0-beta.91 (2026-11-21): Compact native chat, automatic recovery, and bundled SSH validation.
        // v1.6.0-beta.92 (2026-11-21): Native chat feedback and readiness-gated transition.
        // v1.6.0-beta.93 (2026-11-22): Center the native new-chat starter cards.
        // v1.6.0-beta.94 (2026-11-22): Android emulator feedback acceptance baseline.
        // v1.6.0-beta.95 (2026-11-22): Reuse the native SSH form in settings.
        // v1.6.0-beta.96 (2026-11-22): Keep the captured Web backdrop in full-window coordinates.
        // v1.6.0-beta.97 (2026-11-22): Route hosted settings to Android management pages.
        // v1.6.0-beta.98 (2026-11-22): Refresh the welcome greeting on the hour.
        // v1.6.0-beta.99 (2026-11-22): Skip rebuilding the native chat on unchanged Host snapshots.
        // v1.6.0-beta.100 (2026-11-22): Render assistant chart blocks and preserve unsupported source.
        // v1.6.0-beta.101 (2026-11-22): Add native custom model provider setup.
        // v1.6.0-beta.102 (2026-11-23): Show answer actions only after successful turn completion.
        // v1.6.0-beta.103 (2026-11-23): Add native provider editing, removal, and model discovery.
        // v1.6.0-beta.104 (2026-11-23): Add the Host command for one-time approval.
        // v1.6.0-beta.105 (2026-11-23): Match the Host prompt ordering contract.
        // v1.6.0-beta.106 (2026-11-23): Return CLI approval decisions in the Host Bash result format.
        // v1.6.0-beta.107 (2026-11-24): Integrate mainline display controls and native account layout.
        // v1.6.0-beta.108 (2026-11-24): Apply native locale and permission settings, reveal pending approvals, and show empty workspace sessions.
        // v1.6.0-beta.109 (2026-11-24): Carry the native session back to Web and support explicit Ask skip.
        // v1.6.0-beta.110 (2026-11-25): Continuous tool-call stack, redesigned welcome, MIUI settings, in-panel runtime switch.
        // v1.6.0-beta.111 (2026-11-25): In-conversation search with lazy hit seeking, actionable error cards, zero-cost closed search chrome.
        // v1.6.0-beta.112 (2026-11-25): Group multi-step tool activity, refine the welcome screen, and defer permission alerts until ready.
        // v1.6.0-beta.113 (2026-11-25): Preserve execution and history across paging; fit short-screen welcome and scope reconnect actions.
        // v1.6.0-beta.114 (2026-11-26): Collapse workspace groups and choose the next new-session workspace from the welcome screen.
        // v1.6.0-beta.115: Consume the workspace on successful creation and keep long selectors above the composer.
        // v1.6.0-beta.119 (2026-11-26): Add the native Flutter entry to existing pet settings.
        // v1.6.0-beta.120 (2026-11-26): Preserve fade timing on slow foreground frames.
        // v1.6.0-beta.140 (2026-11-27 17:48 +08:00): Refine native-chat tools and register authorized workspace directories.
        // v1.6.0-beta.142 (2026-11-28): Tighten tool output disclosure and preserve full-output access.
        // v1.6.0-beta.145 (2026-11-28): Fold step reasoning into compact tool rows.
        // v1.6.0-beta.146 (2026-11-28): Move native tool detail actions into header menus.
        // v1.6.0-beta.147 (2026-11-28): Reduce compact native tool row height.
        // v1.6.0-beta.148 (2026-11-28): Unify native-chat settings and simplify Linux setup.
        // v1.6.0-beta.151 (2026-11-28 14:14 +08:00): ARM64 validation build for compact tool and thought rows.
        // v1.6.0-beta.155 (2026-11-28): Native transcript and runtime restart validation.
        // v1.6.0-beta.156 (2026-11-28): Keep settings entry points in Flutter and clarify pet readiness.
        // v1.6.0-beta.157 (2026-11-28): Native attachment upload, reply links, and workspace text editing.
        // v1.6.0-beta.160 (2026-11-28): Refresh the native welcome page layout.
        // v1.6.0-beta.161 (2026-11-28 18:18 +08:00): Validate Flutter settings layout, background, and Linux setup.
        // v1.6.0-beta.162 (2026-11-28 18:24 +08:00): Verify the centered welcome layout on ARM64.
        // v1.6.0-beta.163 (2026-11-28 18:33 +08:00): Restore the WebUI settings entry points.
        // v1.6.0-beta.164 (2026-11-28 18:53 +08:00): Verify the redesigned Flutter About page.
        // v1.6.0-beta.165 (2026-11-28 18:59 +08:00): Verify the launcher and community icons on Flutter About.
        // v1.6.0-beta.166 (2026-11-28 19:04 +08:00): Refine the welcome tiles, whale, and mode transition.
        // v1.6.0-beta.167 (2026-11-28 19:12 +08:00): Verify corrected community icon rendering.
        // v1.6.0-beta.168 (2026-11-28 19:31 +08:00): Reuse unsent chats and refine conversation search.
        // v1.6.0-beta.169 (2026-11-28): Resolve managed Home workspace paths in the file editor.
        // v1.6.0-beta.170 (2026-11-28): Preserve prompt identity on unconfirmed delivery and back up portable preferences.
        // v1.6.0-beta.171 (2026-11-28): Add reasoning effort selection for native chat models.
        // v1.6.0-beta.172 (2026-11-28): Read reasoning efforts from the Host catalog's nested field.
        // v1.6.0-beta.174 (2026-11-28 21:34 +08:00): Refine continuous corners and floating sheet insets.
        // v1.6.0-beta.176 (2026-11-28 21:41 +08:00): Local x86_64 validation of floating chrome.
        // v1.6.0-beta.180 (2026-12-01): Fix the native permission catalog refresh race.
        // v1.6.0-beta.182 (2026-12-04): Remove duplicate native handoff fading and compact the chat chrome.
        // v1.6.0-beta.184 (2026-12-05): Repair profile access, fast-mode routing and mobile statistics panels.
        // v1.6.0-beta.186 (2026-12-05 10:33 +08:00): Refine native welcome controls and avoid reusing archived blanks.
        // v1.6.0-beta.187 (2026-12-05 10:52 +08:00): Group the native welcome greeting and modes.
        // v1.6.0-beta.188 (2026-12-05 16:11 +08:00): Align welcome workspace control and reset archive navigation.
        // v1.6.0-beta.189 (2026-12-05 16:41 +08:00): Preserve the DeepSeek mark's aspect ratio.
        // v1.6.0-beta.190 (2026-12-05 17:49 +08:00): Shorten only the welcome mark's vertical profile.
        // v1.6.0-beta.191 (2026-12-05): DSH Go style polish, code blocks, and full-suite regression fixes.
        // v1.6.0-beta.192 (2026-12-05): Turn titles and execution timeline; Google/minimal/wallpaper palettes; plain backdrop.
        // v1.6.0-beta.193 (2026-12-06): New turns pin to the top while output streams; row entrance and status cross-fade motion.
        // v1.6.0-beta.194 (2026-12-10): Merge the onboarding line — four-step first run, model onboarding
        // (DeepSeek one-tap / own key / other provider), unified glass DshDialog, settings de-duplication.
        // v1.6.0-beta.195 (2026-12-11): DeepSeek account sign-in read the wrong stream shape;
        // the one-shot onboarding choice is now kept until the action really ran.
        // v1.6.0-beta.196 (2026-12-12): Glass panels no longer sit under an Opacity layer;
        // the entry fade used to break their backdrop blur until the last frame.
        // v1.6.0-beta.197 (2026-12-12): The tool-run group mark follows the share of
        // finished steps that succeeded (>=65% normal, 25-65% warn, <25% bad) instead
        // of turning red for any single failure.
        // v1.6.0-beta.198 (2026-12-14): Every tool step renders through the process
        // card, so plugin steps unknown to the client fold like commands do; terminal
        // control codes are stripped before display, copy and the full page.
        // v1.6.0-beta.199 (2026-12-14): Settings pages share one grouped row style;
        // the session drawer, chat bubbles and long-message folding are unified, and
        // tool output renders in monospace with terminal codes stripped.
        // v1.6.0-beta.200 (2026-12-14): Every settings page reads radii, type and
        // timings from the design tokens, and the token gate no longer exempts them.
        // v1.6.0-beta.201 (2026-12-14): Integrate mainline runtime 0.3 and extension center.
        // v1.6.0-beta.202 (2026-12-15): Drawer groups fold with their rows, titles step
        // up a size, menus and fields take the shared radius, and the model sheet no
        // longer repeats the current model.
        // v1.6.0-beta.203 (2026-12-15): The header deck remembers the card in front,
        // turns its symbols on a wheel and morphs between them through water drops.
        // Mainline release history prior to the native chat merge.
        // v1.6.0-beta.12（2026-11-14）：Linux 工作台画面起不来 —— 三处真因
        // （pkill -f 自杀 / Xvfb 写死 :99 撞残留 socket / -nolock 非 root 无效）
        // 重写四条启动链路：行首锚定停进程 + pidfile、99..119 现挑 display 号、
        // 等真实帧落地才报成功、display 号落 bind 目录供 inputd 复用。
        // v1.6.0-beta.13（2026-11-14）：MD3 形态层真分叉（圆角/描边/胶囊/正圆图标底）
        // + 动态取色不再重建 Activity（去掉 DynamicColors 的 Resources 覆盖）
        // + 弹窗不再 show 后换背景（背景 inset 造成首帧跳变）。
        // v1.6.0-beta.14（2026-11-14）：本版把 beta.12 / beta.13 攒下的改动一起发出去 ——
        // ① Linux 工作台画面起不来（pkill 自杀 / Xvfb 写死 :99 / 假成功）四条链路重写；
        // ② MD3 从「只改颜色」补上形态分叉（7 个 dimension 令牌 + 弹窗主题 + 去掉 show 后换背景）；
        // ③ 动态取色不再重建 Activity（SystemAccent 直读 system_accent1，relaunch 0 次）；
        // ④ 首次启动跟随系统语言（#109）；⑤ 容器里 C 编译的两层根因；⑥ 插件坏 lockfile 自愈。
        // v1.6.0-beta.15（2026-11-15）：扩展「下载失败」误报（#115 / #116）——
        // ① 软链落点守卫把相对 target 按扩展根解析（应为链接父目录），deb 里最常见的
        //    bin/x -> ../lib/x/x 全被判越界静默跳过 → bin/ 没有主程序但负载完好；
        // ② 启动期按安装清单 + 上游已知布局补回存量扩展缺失的入口链；
        // ③ binutils 补声明名 → 上游名别名（ar→gar / nm→gnm / objdump→gobjdump /
        //    strip→gstrip / ld→ld.bfd），健康检查不再永远报 Main executables missing (5)。
        // v1.6.0-beta.16（2026-11-17）：Linux 工作台画面起不来 —— 第四个真因
        // 「Xvfb 的 XKB 输出目录不存在」。Xvfb 把 xkbcomp 的输出写死到
        // XKB_OUTPUT_DIR=/var/lib/xkb/，Alpine rootfs 里没有这个目录 →
        // xkbcomp 返回 1 → Xvfb 报 Failed to activate virtual core keyboard
        // 直接退出，一个 socket 都不建，界面上就是「点了开始画面没反应」。
        // 部署期（ensureXkbOutputDir）+ 运行期（startFrameServer）各补一次
        // mkdir，失败回显带 xkb 目录状态。
        // v1.6.0-beta.18（2026-11-19）：收掉卡片上的四条 issue ——
        // ① #123 全屏模式拆三档（仅状态栏 / 状态栏 + 导航栏）；隐藏导航栏时底部让位
        //    同步归零，否则那条白带还在（两件事必须一起改）。
        // ② #122 内置 mobile-layout 0.4.5 → 0.4.12：上游 README 逐版本登记里
        //    0.4.4–0.4.6 在 0.2.2-rc.1 上「❌ 不兼容」，实测正是设置页被接管后
        //    标题/页签/内容裁切、关不掉。
        // ③ #108 TRANSPORT 文案补上请求体字节数 —— 只做诊断，不动错误码与重试策略。
        // ④ #118 fast_mode / #119 用量浮层在 beta.17 之前已修但没发出去，随本版出包。
        // versionCode 继续单调递增：375 → … → 392 → 393 → 394。
        // v1.6.0-beta.19（2026-11-19）：只修 beta.18 的一个漏 ——
        // #108 的「请求体字节数」只在「上游已有 transportDetail」那条分支生效，
        // 而 CI 的 npm 原料走的是「上游还没有第一层」那条，打完第一层就 return，
        // 第二层永远补不上。beta.18 的 Release 因此只修了一半。
        // 同时给探针补了「第一层分支也必须转第二层」的结构判据（能打红）。
        // v1.6.0-beta.22（2026-11-21）：Linux 容器「装包装上了但状态写不进去」——
        // loader 的 linkat 不对 /proc /dev /sys 透传，apk 用 O_TMPFILE 落名的整条
        // 路径全 ENOENT：索引写不进（apk update 报带索引 URL 的 No such file）、
        // 数据库写不进（apk add 末尾 System state may be inconsistent）。
        // 同版顺手修掉工作台标记自愈的假绿：删掉 .dsh-bootstrap.gui 后重开页面，
        // 标记被按 8 个包名写回、flavorPackagesReady() 恒真，页面显示已就绪而
        // 点「开始画面」得到 Xvfb: not found。
        // v1.6.0-beta.24（2026-11-21）：Linux 工作台「点开始画面无反应」的第六处静默失败 ——
        // setuid shim 补 accept→accept4 兜底。替身 .so 在 App 域直发裸 syscall 取证：
        // accept(202) 被 zygote 那层 seccomp 判成 -EPERM（恒 -1），accept4(242) 在
        // 同条件同 fd 上直接成功。Xvfb 的监听套接字走 os/access.c 的 accept()，于是
        // 死循环刷 _XSERVTransSocketUNIXAccept: accept() failed：一个客户端都接不进来、
        // x11frsrv 连不上、dshframe.bin 永不落盘、UI 侧只剩 DSHFRAME_FAIL no-frame。
        // run-as / adb shell 域的 Seccomp 是 0/1 层、accept 不被拦，所以「同脚本同 uid
        // 手跑成功、App 跑失败」在本地永远复现不出来。
        // v1.6.0-beta.25（2026-11-21）：复核阶段收掉三处 ——
        // 1) loader 的 legacy rename/link 透传分支传未初始化栈缓冲（透传命中时
        //    交给内核的是随机内存，实测 /proc/self/fd/1 变成空串）；改为开关变量，
        //    透传命中时直接传原指针。gcc -O2 -Wall -Wextra 不报这个问题。
        // 2) renameat/renameat2 缺 /proc /dev /sys 透传守卫（与 symlinkat/linkat
        //    不对称）；aarch64 的 BPF 树同样 trap 这两条，属 arm64 活跃缺口。
        // 3) shim 的 NEEDED 里带 libm.so（AGP 的 CMAKE_C_STANDARD_LIBRARIES 追加
        //    -latomic -lm，-nostdlib 拦不住）；加 -Wl,--as-needed 后消掉，
        //    产物 3264 → 3240 B，dynamic 段只剩 SONAME。
        // 同时修两条假绿断言：探针 L2 对全文 find 首次命中（删掉 accept() 里的 242
        // 兜底后仍假绿），改为先切函数体再断言；E2 缺「stillMissing 右值必须来自
        // probe」的锚点（换成 emptyList() 时全绿，正是上次事故的原样）。
        // v1.6.0-beta.26（2026-11-21）：自身复核又抓到第三处同源坑 —— legacy
        // rename/link 的 SELinux 复制兜底 ldr_copy_link(ofd, ob, nfd, nb) 仍用
        // 未初始化缓冲，只有「link 被拒 + 透传命中」时才会走到，比前两处更难复现。
        // 改成 use_op/use_np，并给 _test_linux_apt_nonroot.py 补 B4/B4b/B4c/B5/B5b
        // 五条契约断言（含"守卫必须在 bind_map 之前"），对源码逐条做单变量变异反验。
        // 注意：本次 dsh_alpine.c 的改动只碰兜底调用实参，aarch64 产物字节不变
        // （md5 仍 5da598e3…，已实测两次重编同 md5）；x86_64 产物随源码重出
        // 58888 B / md5 91cb5f95…。
        // v1.6.0-beta.27（2026-11-21）：插件「装什么都失败」的两个真因。
        // 1) 内置插件暂存 tgz 被删后，pnpm 报的是
        //    Could not install from ".../xxx-staged.tgz" as it does not exist，
        //    既不含 ERR_PNPM_LOCKFILE_MISSING_DEPENDENCY 也不含 Broken lockfile
        //    （真机 grep 计数为 0），旧实现五个自愈分支全不命中，错误原样甩给用户。
        //    现在有独立判据 isMissingLocalTargetError + 独立分支：从 APK 资产重建
        //    （过 sha256）后重试同一 spec；ensureAll 开机也先补一遍，不必等失败。
        // 2) 安装按钮摘要把 file:// 路径当原因（真机截图 60 字符断在 node_mod）：
        //    summarize 的兜底改为「有行号留文件名:行号，否则 unknown」，永不返回裸路径。
        // 同版顺手修两处既有缺陷：ReportActivity 的 MaterialButton 用 Button 接
        // （view_types 探针红）与缺 onResume 重应用方向（responsive 探针红）。
        // 两个探针此前在 main 上就是红的，现 162/162 全绿。
        // v1.6.0-beta.28（2026-11-21）：容器终端「能开但联网全废」——DNS 桥接端口
        // 第三次漏接线。musl 的 getaddrinfo 把端口写死成 53，容器 resolv.conf 只写
        // 不带端口的 nameserver 127.0.0.1，真实端口靠 loader 按 DSH_DNS_PORT 双向
        // 改写；而终端会话的 env 长期只有五项（PATH/HOME/TMPDIR/TERM/DSH_HOME），
        // buildEngineArgv 的十九项一个没进去。后果不是变慢而是彻底失效：53 是特权
        // 端口、App uid 绑不上，查询永远没人应答，现场表现为
        //     ERROR: tree-2.2.1-r0: temporary error (try again later)
        // 看起来像镜像站故障。真机单变量对照：终端内 export DSH_DNS_PORT=<port>
        // 后同一条 apk add 立即 OK: 81 MiB in 40 packages，unset 立刻退回原错误。
        // 同版给 _test_linux_terminal_in_container.py 补 K1-K5 五条断言，并先把源码
        // 切成 buildTerminalArgv 函数体再断言 —— 旧探针在整份文件里找
        // `DSH_DNS_PORT=`，而 buildEngineArgv 里本来就有，终端漏传它也全绿。
        // v1.6.0-beta.29（2026-11-21）：引擎被系统杀掉时写一半留下的原子写锁会把
        // 下一次启动拖死。dsh-atomic-write 在目标文件旁建 `<文件>.lock`（内容 pid）
        // 再 rm，进程死在中间就留下残锁；上游 takeOverExitedLock 只认「死 pid」
        // 一种，其余四种（活着的无关 pid 复用 / 空文件 / 坏内容 / 残留 takeover 凭据）
        // 一律等到超时 —— 实测把 1 写进 .credentials.yaml.lock 后冷启，40.5 秒后
        // `startup failed: 1 required plugin did not activate (connection)` 整引擎失败。
        // 新增 StaleLockHealer，挂在 parallel-preflight（spawnEngine 之前），白名单
        // 目录逐层枚举、session.lock 永不触碰、有引擎在跑就整体跳过。判定用三类
        // 正面证据而不是猜：活 DSH（cmdline 命中 engine 路径）不删、记录解析不出 pid
        // 直接删、mtime 超过 20 秒直接删；剩下含糊的保留并留日志。
        // 同版 _test_stale_lock_heal.py 守 22 条断言 + 13 个单测，四组变异全部能打红。
        // v1.6.0-beta.30（2026-11-21）：容器网络"通不了"的第一性成因——loader 的
        // linkat 不认 /proc/self/fd/N。真机实测（PLZ110 / Android 16 / aarch64，同一
        // 进程同一 fd）：open/stat/readlink 该路径全成功，linkat 用它做源却一律 ENOENT，
        // 连"完全不翻译、原样透传内核"也 ENOENT —— 不是翻译错了，是本机内核在 linkat
        // 里不对 /proc 路径做符号链解析。受害者是所有走 O_TMPFILE + linkat 落名的程序：
        // apk 的索引落盘（报 WARNING …APKINDEX.tar.gz: No such file or directory，
        // 文案带 URL、极易误判成镜像故障）与 apk 写数据库（报 System state may be
        // inconsistent: failed to write database）、dpkg 的 status-old 备份。
        // 修法：源路径命中 is_proc_self_fd 时解析出 fd 号，改走 linkat(fd, "", …,
        // AT_EMPTY_PATH)；失败仍落回原翻译路径，不把新拒绝放大到旧行为。
        // 同版 _test_dsh_alpine_source_sync.py 补 10 条形状断言（55 → 64），四组变异全红。
        // 真机 A/B：旧 loader（38,832 B）apk update 无 OK 行 + add 报数据库错；
        // 新 loader（43,224 B）apk update → OK: 27443 distinct packages available、
        // apk add --no-cache jq → OK: 336.1 MiB in 108 packages，零 WARNING 零 error。
        // v1.6.0-beta.32（2026-11-21）：x86_64 lane 的 loader 产物漂移补上守门。
        // 真机 PLZ110 反复掉线期间，模拟器（AVD dsh34 / x86_64 / Android 14 / qemu）
        // 成了容器修复的主验收环境 —— 而 jniLibs/x86_64/libdsh_alpine.so 一直不在
        // 任何断言里：改了 dsh_alpine.c 只重编 arm64，那份 x86_64 静静躺着旧逻辑，
        // 探针照旧全绿，装到模拟器上又是「源码对了、行为不对」（11-05 的老坑换条腿）。
        // 本轮把 x86_64 产物重编（+4b63f09e 的 linkat 修复）并给
        // _test_dsh_alpine_source_sync.py 补 [7] 段 12 条：ELFCLASS64 / e_machine=62 /
        // ET_EXEC / 无 PT_INTERP / 不引 libc.so / 含 DSH_DEFAULT_PATH / 无调试残留 /
        // 与 arm64 不是同一份字节流（防「cp arm64 到 x86_64 目录」的假补齐）/
        // 产物不早于源码。64 → 76 checks。两组变异各打红自己的那几条。
        // 本地重建复现：同源码同参数编出 59,496 B / md5 129912edb0bc58ceae4ebb07569f1e52，
        // 与入库产物字节一致 → 证明该产物确由当前源码产出（不是凭空拷来的）。
        // 模拟器实测（App 域 u:r:untrusted_app_27，Seccomp 2，dsh-alpine 与 App 主进程同域）：
        // apk update → OK: 26337 distinct packages available（零 WARNING 零 error）；
        // apk add --no-cache curl → OK: 91 MiB in 42 packages、容器内 curl 拉 APKINDEX → 200；
        // apk add --no-cache jq → OK: 92 MiB in 44 packages（含 oniguruma），jq --version → jq-1.8.2。
        // v1.6.0-beta.34（2026-11-22）：App 域「管道全废」的真因 —— Android 外层
        // seccomp 拦 pipe(22)、放行 pipe2(293)，只看号不看 IP（与 poll/select/
        // fork/dup2 同族，第五个）。实测（模拟器 x86_64 / Android 34，App 域容器内
        // python3 走 musl libc 裸 syscall 交替各 3 次）：
        //     syscall(22)  pipe  -> rc=-1 errno=1 EPERM            3/3（fds 保持 0,0）
        //     syscall(293) pipe2 -> rc=0  fds=(17,18)(19,20)(21,22)  3/3
        // 负对照同时成立：adb shell / su 0 / run-as 三个域里 `echo hi | cat` 全正常。
        // 用户侧表现：busybox ash 任何管道都 `can not create pipe: Bad file
        // descriptor`(rc=2)，于是 a|b、strace -o（open_dummy_desc 先要 pipe）、
        // Xvfb（用 pipe/socketpair 起子进程）全部废掉 —— 这也解释了此前一直误判
        // 为「XKB 编译失败」的「点开始画面无反应 / /tmp/.X11-unix 没 socket」。
        // 修法：LEGACY_X86_64 加 pipe（只拦 x86_64 —— aarch64 通用 ABI 无 __NR_pipe，
        // musl 在那里本来就走 pipe2），handler 加 pipe → pipe2(fds, 0) 翻译，
        // 语义完全等价（flags=0 即无 O_CLOEXEC/O_NONBLOCK）。
        // 探针 76 → 89 checks：新增 [8] 段 13 条，覆盖「树 + 翻译 + 顺序 + 生成器」
        // 四件事（含内联树与生成器逐行一致、aarch64 树不得泄漏 SYS_pipe）。
        // 两组变异各打红自己的那几条：删 GEN 里的 pipe → 4 红；改掉源码分支 → 6 红。
        // 产物：arm64-v8a 43,224 B / md5 652aeaee9fe4e8ef3f5b48d14a6ed66f（未变，
        // aarch64 树一字未动）；x86_64 59,496 → 59,560 B / md5
        // 129912edb0bc58ceae4ebb07569f1e52 → 7c970f78950081ee8ae09b2902219be1。
        // v1.6.0-beta.35（2026-11-22）：「装完 xvfb 却起不来」的真因 —— Xorg 起子进程
        // 前先做 setgid(getgid())/setuid(getuid())，App 域 seccomp 把这两个号拦成
        // EPERM，于是 System()/Popen 的 fork 子进程 exit(127)、**从未 execve**。
        // strace 实证（模拟器 x86_64 / Android 34 / App 域 / 经 loader，xv3.log）：
        //   9357  getgid() = 10197 → setgid(10197) → SIGSYS __NR_setgid
        //   → rt_sigreturn = -1 EPERM → exit_group(127)，零次 execve
        // 被拦的号（各 3 次实测）：setuid(105)/setgid(106)/setreuid(113)/setregid(114)/
        // setresgid(119)/setfsuid(122)/setfsgid(123)；**只有 setresuid(117) 放行**。
        // setresgid 也被拦 → "gid 版等价翻译"这条路是死的，只能语义短路。
        // 用户侧症状：Xvfb 报 XKB: Failed to compile keymap / Failed to activate
        // virtual core keyboard: 2，/tmp/.X11-unix 永远没有 socket —— 长期被误判成
        // xkeyboard-config 装坏或 xkbcomp 找不到；实际问题在子进程没起来。
        // 修法：identity syscall 语义短路 —— 参数为 -1 或等于当前 uid/gid 时返回 0
        // （与内核逐位等价，容器内 uid==euid==gid==egid 恒成立），其余老实 -EPERM；
        // setfsuid/setfsgid 按内核契约返回旧值；setgroups 故意不放行（它天然 EPERM）。
        // 探针 89 → 106 checks（[9] 段 17 条），两组变异各打红自己那几条。
        // 产物：arm64-v8a 43,016 B / md5 2348ea8cbdf25d74a76688f1f3f313e6；
        // x86_64 60,696 B / md5 2445a467279a7bb493791ab359edab79。
        // v1.6.0-beta.36（2026-11-22）：Xvfb「进程活着、socket 在、画面永远不出现」
        // 的第二层真因 —— accept(43) 被 App 域 seccomp 拦成 EPERM，Xorg 的 Xtrans
        // 收不到任何客户端连接。beta.35 修的 setgid 短路解决的是「子进程起不来」，
        // 这一版解决的是「客户端连不上」，两个坑先后都得修。
        // 端到端实证（模拟器 x86_64 / Android 34 / App 域 / 经 loader）：
        //   Xvfb :71 起得来、bind 成功、python 客户端 connect OK 0.00s，
        //   但 recv 8 字节超时（服务端永不 accept）；x71.log 每秒刷
        //     _XSERVTransSocketUNIXAccept: accept() failed
        //   裸 syscall 对照（每组都带真实可用参数，各 3 次）：
        //     accept(43)=EPERM / accept4(288)=fd 16（先让客户端连上仍 EPERM）
        //     epoll_create(213)=EPERM / epoll_create1(291)=fd
        //     eventfd(284)=EPERM / eventfd2(290)=fd 13
        //     inotify_init(253)=EPERM / inotify_init1(294)=fd 14
        //     signalfd(282)=EPERM / signalfd4(289)=fd（signalfd4 用 8 字节 sigset）
        // 修法：五条老号 → 现代等价号的语义翻译（全部内核层面等价，非近似）：
        //   accept(fd,a,l) == accept4(fd,a,l,0)；epoll_create(size) == create1(0)
        //   且 size<=0 自己返回 -EINVAL（内核虽忽略 size 但仍校验 >0）；
        //   eventfd(v) == eventfd2(v,0)；inotify_init() == inotify_init1(0)；
        //   signalfd(fd,m,f) == signalfd4(fd,m,8,f)。
        // 树：x86_64 237 → 257 条（拦截 syscall 52 → 57，x86_64 独有 19 → 24）；
        // aarch64 树 153 条一字未动（通用 ABI 没有这五条老号）。
        // 探针 106 → 148 checks（[10] 段 42 条）：源码分支 / 译到正确现代号 /
        // 被 #if x86_64 包住（按「最近的 #if 才是它」判，不用固定窗口）/
        // 排在 a0 截断前 / 生成器 LEGACY 与 must 双登记 / 两 arch 树泄漏反向。
        // 变异：删 accept→accept4 的 flags=0 → 1 红；删 epoll size 校验 → 1 红；
        // 改 create1 传常量 → 1 红；去掉 #if → 5 红；生成器删 accept → 4 红。
        // ★踩坑记录：探针原先用 strip_c_comments 预处理生成器，而生成器注释里有
        //   走 *4/*1 版本 这种文字（含 /* 无 */），剥离器把后面整个文件当块注释吞掉，
        //   于是「明明改了却报没改」。现改为截 LEGACY_X86_64 与 must 两个块分别查。
        // 产物：arm64-v8a 43,016 B / md5 2348ea8cbdf25d74a76688f1f3f313e6（未变）；
        // x86_64 60,696 → 61,096 B / md5 2445a467279a7bb493791ab359edab79 →
        // 22fd47d66c99d23c4fadfd37780d9502。
        // v1.6.0-beta.37（2026-12-04）：端点目录数据按主题拆到 engine/catalog/（主文件 2600 -> 510 行，
        // golden 逐字段锁死等价性，设备侧 /dev/help 178 条 0 差异）；设置页扩展补链迁移改为进程内
        // 只跑一次，扩展计数移出主线程并加代次守卫；发布页只发 arm64（x86_64 与 debug 仍构建、不上传）。
        // v1.6.0-beta.43 (2026-12-14): Guard overlay resume and localize memory statistics.
        // v1.6.0-beta.44 (2026-12-14 17:46 JST): Keep stopped calls blocked until they return.
        // v1.6.0-beta.45 (2026-12-14 17:59 JST): Keep the previous action off memory pages.
        // v1.6.0-beta.46 (2026-12-14 20:39 JST): Refresh the importer and support bundled Web profiles.
        // v1.6.0-beta.206 (2026-12-15 10:37 JST): Switch native conversations between Remote Hub devices.
        // v1.6.0-beta.207 (2026-12-15 11:15 JST): Keep local message extensions off Hub peers.
        // v1.6.0-beta.208 (2026-12-15 13:29 JST): Search native models and separate sponsored API services.
        // v1.6.0-beta.209 (2026-12-15 20:15 JST): Fix Linux container timeout/orphan cleanup (DSH_EXEC_ID tagged reaping), timer field truthfulness, faccessat2/openat2 translation for app-domain seccomp, gai.conf IPv4 preference and dpkg half-configured auto-heal.
        // v1.6.0-beta.210 (2026-12-16 03:20 JST): Loader security hardening — guest path normalization (dotdot/dirfd/symlink confinement), /proc host-pid isolation (kill/ptrace/pidfd/process_vm/sigqueue), signal mask reset and job-signal ignore, own process group.
        // v1.6.0-beta.211 (2026-12-16 03:50 JST): Fix symlinkat stack-buffer lifetime (ln -s ENAMETOOLONG) and normalize linkat/renameat guest paths.
        // v1.6.0-beta.213 (2026-12-19 14:12 JST): Ship the temporary native panel handoff to the full Web UI so installed plugin panels remain usable while the embedded island is unfinished.
        // v1.6.0-beta.214 (2026-12-15 15:53 JST): Restore chat gestures, tool capsules, file badges and notice details.
        // v1.6.0-beta.215 (2026-12-15 16:31 JST): Compact default, sticky chat surface and sortable panel shortcuts.
        // v1.6.0-beta.216 (2026-12-15 17:16 JST): Restore settings category tints and compact web panel shortcuts.
        // v1.6.0-beta.217 (2026-12-15 18:36 JST): Add a direct model price comparison and verification partner link.
        // v1.6.0-beta.218 (2026-12-20 00:03 JST): Verify the explicit WebUI onboarding path in CI.
        // v1.6.0-beta.219 (2026-12-20 00:21 JST): Verify the selected state exposed by the onboarding card.
        // 2026-12-28 06:20 -08:00: integrate backup, chat, runtime and Linux fixes.
        versionCode = 630
        // v1.5.0 起进入 1.5 系列：设备能力（蓝牙报文/WiFi 底层/定时提醒）+ AI 开关 UI。
        // versionName 允许带后缀（Android 不校验格式）。v1.5.0 起 CI 支持两种 tag 形态
        // （见 android-build.yml:68-86）：v1.5.0（正式版，prerelease: false）与
        // v1.5.0-beta.2（试发行，prerelease: true），但 tag 必须与 versionName 完全拼得上
        // （publish-release 的 `test "$GITHUB_REF_NAME" = "v$V"`），所以打 tag 前先确认这里。
        // 2026-11-16 17:40: conversation body excludes internal context; readable turn failures.
        versionName = "1.6.0-beta.255"

        ndk {
            abiFilters += listOf(targetAbi)
        }
        externalNativeBuild {
            cmake {
                cppFlags += "-std=c11"
                arguments += "-DANDROID_STL=none"
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    // 构建期生成的 RepoConfig.kt（Fork 自动改自动更新链接）
    sourceSets.getByName("main").kotlin.srcDir(repoConfigDir)
    // 构建期生成的 runtime/hardssh 资产（runtime.zip、runtime/MANIFEST.json、hardssh/）
    sourceSets.getByName("main").assets.srcDir(runtimeAssetsDir)
    // 构建期从正式 keystore 导出的索引验签公钥
    sourceSets.getByName("main").res.srcDir(indexResDir)

    // 正式签名在材料齐全时启用；缺失时保持 unsigned（不阻断 debug/PR 构建）。
    signingConfigs {
        // 固定 debug 签名（v1.4.37）：只有拿到共享 key 时才覆盖 AGP 默认签名。
        //
        // 拿不到（新克隆的开发者 / 无 secret 的 fork PR）时**故意不碰**
        // signingConfigs.debug —— 让 AGP 走 ~/.android/debug.keystore。
        // 这时的包签名是"本机稳定"的：本机连装多个版本没问题，但不能覆盖
        // CI 打出来的 edge/preview 包（要覆盖就先卸载一次，或从团队密码库
        // 取 debug-signing/dsh-debug.keystore 放到本地）。
        //
        // 密钥本体与口令**都不入库**（见 docs/RELEASE.md §3）。debug key 即便
        // 泄露也不该被当成安全边界 —— 但如果能不出现在公开仓库里，就没理由放进去。
        if (debugSigningReady && debugKeystoreFile != null) {
            val pass = debugStorePassword ?: throw GradleException(
                "找到 debug keystore（${debugKeystoreFile.absolutePath}）但缺少口令。\n" +
                    "口令不再有公开默认值：本地写在 debug-signing/dsh-debug.properties 的 " +
                    "storePassword=（该文件已 gitignore），CI 用 DEBUG_STORE_PASSWORD secret。\n" +
                    "见 docs/RELEASE.md §3。",
            )
            getByName("debug") {
                storeFile = debugKeystoreFile
                storePassword = pass
                keyAlias = debugKeyAlias
                keyPassword = debugKeyPassword
            }
        } else {
            logger.lifecycle(
                "⚠️ 未配置共享 debug 签名密钥，本次 debug 包使用本机默认 key" +
                    "（无法覆盖 edge/preview 包）。配置方法见 docs/RELEASE.md §3。",
            )
        }
        if (releaseSigningReady) {
            create("release") {
                storeFile = releaseKeystoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    // 单测里 android.util.Log 等 stub 返回默认值而不是抛 "not mocked"
    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            // 调试用开关：-PdebuggableRelease=true 时给 release 包开 android:debuggable，
            // 让 `adb run-as app.dsh.mobile` 能读 files/engine/engine.log、能替换引擎目录。
            // 签名与 versionCode 都不变，因此可以 `adb install -r` 覆盖正式包、数据不丢。
            // CI 不传该属性 → 正式产物仍是 debuggable=false。
            isDebuggable = (project.findProperty("debuggableRelease") == "true")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (releaseSigningReady) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlin {
        compilerOptions {
            jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
        }
    }
    lint {
        // targetSdk 28 会触发大量 lint 提示（前台服务类型、通知权限等），
        // 这些是刻意的兼容性决策，不阻断构建。
        abortOnError = false
    }

    packaging {
        // 7bd3ced6（PC 用 ssh 直连 Linux 容器）引入 org.apache.sshd:2.14.0 后，
        // sshd-core 与 sshd-common 各带一份 META-INF/DEPENDENCIES，mergeDebugJavaResource
        // 直接报 "2 files found with path 'META-INF/DEPENDENCIES'" —— **HEAD 因此构建不过**。
        // 这是 Apache 依赖清单文本，运行期无用，排除即可（AGP 官方推荐做法）。
        resources.excludes += "META-INF/DEPENDENCIES"
        jniLibs {
            // 真 PTY 终端：使用本仓库重编的 16 KB 页对齐 libtermux.so（jniLibs/ 下），
            // 覆盖 terminal-view AAR 依赖带入的 4 KB 页旧库（Android 15+ 16KB 页内核需对齐）。
            pickFirsts += listOf("**/libtermux.so")
        }
    }
}





// ── runtime / hardssh 资产（v1.4.20：生成式，不再改工作树）──────────────
// full:      把 runtime.zip 嵌入 assets（离线包）
// noruntime: 不嵌入；APK 首启按 MANIFEST 的 urls 下载运行时
// 两种形态都带 assets/hardssh/（内置插件，启动时由 HardsshInstaller 安装）
//
// 参数:
//   -Ppackage=full|noruntime（默认 full）
//   -PruntimeZip=<zip>        显式指定运行时 zip（CI 用）
//   -PruntimeVersion=<id>     运行时版本（noruntime 建议显式传；full 可从 BUILD.json 推）
//   -PruntimeUrlBase=<url>    下载前缀（tag: .../download/<tag>；否则默认 latest:
//                             .../releases/latest/download，本地构建即此默认，保证能下载）
//   -PproxyBase=https://gh-proxy.org/
//   -PhardsshDir=<dir>        内置插件目录（CI 用；默认找 src/main/assets/hardssh）
//   -Pabi=arm64-v8a|x86_64
// 输出: build/generated/runtimeAssets/{runtime.zip,hardssh/,runtime/MANIFEST.json}
val packageMode = ((project.findProperty("package") as String?) ?: "full").lowercase()
require(packageMode == "full" || packageMode == "noruntime") {
    "package must be full or noruntime, got: $packageMode"
}
val runtimeZipProp = (project.findProperty("runtimeZip") as String?)?.takeIf { it.isNotBlank() }
val runtimeVersionProp = (project.findProperty("runtimeVersion") as String?)?.takeIf { it.isNotBlank() }
val runtimeBuiltAtProp = (project.findProperty("runtimeBuiltAt") as String?)?.toLongOrNull() ?: 0L
val runtimeShaProp = (project.findProperty("runtimeSha256") as String?)?.takeIf { it.isNotBlank() }
val runtimeSizeProp = (project.findProperty("runtimeSize") as String?)?.toLongOrNull() ?: 0L
val runtimeUnpackedProp = (project.findProperty("runtimeUnpacked") as String?)?.toLongOrNull() ?: 0L
val hardsshDirProp = (project.findProperty("hardsshDir") as String?)?.takeIf { it.isNotBlank() }
// v1.5.0：内置「用户态插件」（mobile-layout 等）以 tgz 随 APK 分发，App 首启用
// `dsh plugin add <tgz>` 装进 profile，之后由 WebUI 插件管理页接管（可开关/升级/卸载）。
// 目录需含 bundle.json（version/tgz/sha256）与对应 .tgz。
//   -PmobileLayoutTgzDir=<dir>      CI 用（scripts/pack-profile-plugin.sh 的产物）
//   -PsolutionExplorerTgzDir=<dir>  同上，解决方案浏览器
//   本地覆盖优先级：-P 参数 > local-overrides/<资产目录名>/ > src/main/assets/<资产目录名>/
val mobileLayoutDirProp = (project.findProperty("mobileLayoutTgzDir") as String?)?.takeIf { it.isNotBlank() }
val solutionExplorerDirProp = (project.findProperty("solutionExplorerTgzDir") as String?)?.takeIf { it.isNotBlank() }
val remoteHubDirProp = (project.findProperty("remoteHubTgzDir") as String?)?.takeIf { it.isNotBlank() }

/**
 * 内置「用户态插件」资产表：assetRoot → 外部传入目录（可为 null）。
 *
 * 加一个新插件 = 这里加一行 + ProfilePluginProvisioner.REGISTRY 加一行 +
 * CI 的 pack job 加一步。App 侧与构建侧都不再为每个插件单独写逻辑。
 */
val bundledProfilePlugins: List<Pair<String, String?>> = listOf(
    "mobile-layout" to mobileLayoutDirProp,
    "solution-explorer" to solutionExplorerDirProp,
    "remote-hub" to remoteHubDirProp,
)
val proxyBaseProp = (project.findProperty("proxyBase") as String?) ?: "https://gh-proxy.org/"
val runtimeUrlBaseProp = (project.findProperty("runtimeUrlBase") as String?)?.takeIf { it.isNotBlank() }

fun inferredRuntimeUrlBase(): String {
    if (!runtimeUrlBaseProp.isNullOrBlank()) return runtimeUrlBaseProp
    val refType = System.getenv("GITHUB_REF_TYPE")
    val refName = System.getenv("GITHUB_REF_NAME")?.replace("/", "-")
    // 本地构建（无 CI 环境变量、未显式传 -PruntimeUrlBase）默认指向 latest 稳定运行时，
    // 这样本地编译出的 noruntime 包能通过签名索引（runtime-index.json，同样指向 latest）
    // 解析出 sha256 并下载，避免「编译出来的版本没有下载源」的问题。
    // CI 里 tag 构建钉到具体 tag；main / 分支 / PR 也指向 latest。
    return when {
        refType == "tag" && !refName.isNullOrBlank() ->
            "https://github.com/$updateRepo/releases/download/$refName"
        else ->
            "https://github.com/$updateRepo/releases/latest/download"
    }
}

val prepareRuntimeAssets by tasks.registering {
    val abi = targetAbi
    val mode = packageMode
    val projRoot = rootProject.projectDir
    val outDir = runtimeAssetsDir
    val urlBase = inferredRuntimeUrlBase()
    val unpinned = urlBase.contains("/latest/")
    val zipOverride = runtimeZipProp?.let { file(it) }
    val hardsshOverride = hardsshDirProp?.let { file(it) }
    val mobileLayoutOverride = mobileLayoutDirProp?.let { file(it) }
    val solutionExplorerOverride = solutionExplorerDirProp?.let { file(it) }
    val remoteHubOverride = remoteHubDirProp?.let { file(it) }
    // ★合并（2026-11-09）：两条线对「内置插件 tgz 放哪」给了不同答案 ——
    //   main 走通用 bundledProfilePlugins（mobile-layout 与 solution-explorer 同一套逻辑，
    //   来源 = -P 参数 > local-overrides/<资产名>/ > src/main/assets/<资产名>/）；
    //   feat 把 mobile-layout 的 tgz 挪进 vendor/mobile-layout/（避开 AGP 对 src/main/assets
    //   的自动合并，否则与本任务复制进 runtimeAssetsDir 的同一份触发 Duplicate resources）。
    //   两者不冲突也不等价：通用循环是结构，vendor/ 只是一个额外来源。
    //   故保留通用循环，并在它的候选列表里加入 vendor/<资产名>（见下方 pluginOverrides）。
    val legacyProfilePluginsDir = File(projRoot, "vendor")
    val legacyZip = file("src/main/assets/runtime.zip")
    val legacyHardssh = file("src/main/assets/hardssh")
    outputs.dir(outDir)
    // 运行时 zip / 版本 / URL 都通过属性传入，Gradle 无法可靠推断输入；每次都重建。
    outputs.upToDateWhen { false }
    doLast {
        outDir.deleteRecursively()
        outDir.mkdirs()

        // MainActivity and RuntimeInstaller share the build-generated polyfill asset.
        val polyfillScript = File(projRoot, "scripts/patch-webview-polyfill.py")
        val polyfillOut = File(outDir, "js/legacy-webview-polyfill.html")
        val polyfillRc = providers.exec {
            commandLine(pythonCmd, polyfillScript.absolutePath, "--asset-out", polyfillOut.absolutePath)
            isIgnoreExitValue = true
        }.result.get().exitValue
        if (polyfillRc != 0 || !polyfillOut.isFile) {
            throw GradleException("WebView polyfill asset generation failed (exit=$polyfillRc)")
        }
        logger.lifecycle("runtime: generated WebView polyfill asset (${polyfillOut.length()} bytes)")

        val manifestScript = File(projRoot, "scripts/write-runtime-manifest.py")
        val runtimeOut = File(outDir, "runtime.zip")

        if (mode == "full") {
            val bakMain = File(
                projRoot,
                if (abi == "x86_64") "_runtime_bak/rt-x86_64-zodded.zip" else "_runtime_bak/rt-arm64-zodded.zip",
            )
            val bakRaw = File(
                projRoot,
                if (abi == "x86_64") "_runtime_bak/rt-x86_64-current.zip" else "_runtime_bak/rt-arm64-work.zip",
            )
            // -PruntimeZip 指到不存在的文件时必须在**这里**就说清楚。否则下面的
            // zipText 只会返回空串，报出「lacks the PTC patch / lacks the WebView
            // polyfill」这类假结论，把人引向「补丁丢了」而不是「路径写错了」
            // （2026-12-07 实测踩到：探针把 zip 写到 E:\e\tmp 却传了 E:\tmp）。
            if (zipOverride != null && !zipOverride.isFile) {
                throw GradleException(
                    "runtime: -PruntimeZip points to a missing file: ${zipOverride.absolutePath}",
                )
            }
            val src = zipOverride
                ?: listOf(bakMain, bakRaw, legacyZip).firstOrNull { it.isFile }
                ?: throw GradleException(
                    "runtime: full package needs a runtime zip. Pass -PruntimeZip=<path> or run " +
                        "scripts/build-runtime.sh --abi $abi --out _runtime_bak/rt-$abi.zip",
                )

            fun zipText(zipFile: File, entry: String): String = runCatching {
                ZipFile(zipFile).use { zf ->
                    val e = zf.getEntry(entry) ?: return@use ""
                    zf.getInputStream(e).bufferedReader().readText()
                }
            }.getOrDefault("")

            fun zipHas(zipFile: File, entry: String): Boolean = runCatching {
                ZipFile(zipFile).use { zf -> zf.getEntry(entry) != null }
            }.getOrDefault(false)

            fun zfEntries(zipFile: File): List<String> = runCatching {
                ZipFile(zipFile).use { zf -> zf.entries().asSequence().map { it.name }.toList() }
            }.getOrDefault(emptyList())

            // 补丁必须在运行时流水线里完成；这里只验，不现场打（避免云端与包内产物分叉）。
            val ptc = zipText(src, "lib/node_modules/@deepseek-ai/dsh-ptc-runtime-node/lib/index.js")
            val ptcOk = ptc.contains("\"LD_LIBRARY_PATH\"") &&
                ptc.contains("Inject the runtime library path unconditionally") &&
                ptc.contains("OPENSSL_CONF") &&
                ptc.contains("SSL_CERT_FILE") &&
                ptc.contains("\"MAGICK_CONFIGURE_PATH\"") &&
                // v1.4.33（issue #65）：bootstrap 路径映射兜底。缺了它时
                // processPathFromHostPath 返回 undefined → 每次 run_code 都报
                // "PTC runtime bootstrap is unavailable"，而文件其实就在那儿。
                ptc.contains("[dsh-android] bootstrap path fallback")
            if (!ptcOk) {
                throw GradleException(
                    "runtime: ${src.name} lacks the PTC patch. Build it with scripts/build-runtime.sh; " +
                        "APK builds must not patch runtime.zip anymore.",
                )
            }
            val poly = zipText(src, "lib/node_modules/@deepseek-ai/dsh-web-frontend/dist/index.html")
            // Do not hardcode the polyfill version here (v1.6.3, 4th site).
            // The same constant used to live in four places (patch script /
            // build-runtime.sh / runtime-build.yml / here); bumping it to v5 broke
            // CI three times in a row. Only patch-webview-polyfill.py owns the
            // version - every validator must accept any vN.
            val polyVer = Regex("legacy-webview polyfill v[0-9]+").find(poly)?.value
            // [capability-coverage] 需求跟着**前端真实用到的 API** 走（issue #129 复发类）。
            // 只断言三个与 canParse 无关的标记，会让「polyfill 退回 v4 + 前端已用
            // URL.canParse」的包**全绿发出**，在旧 WebView 上必崩；而无条件要求
            // canParse 又会把「前端没用过 + v4 补丁」的正确产物假红（x86_64 实测 0 处）。
            // 逐文件读、命中即止：前端 assets 合计约 4.6 MB，拼成一个字符串再
            // contains 会把构建期的内存与耗时放大十倍，而这些 API 几乎总在头几个文件里。
            val frontendAssets = zfEntries(src)
                .filter { it.startsWith("lib/node_modules/@deepseek-ai/dsh-web-frontend/dist/assets/") }
                .filter { it.endsWith(".js") }
            fun frontendUses(api: String): Boolean = runCatching {
                ZipFile(src).use { zf ->
                    frontendAssets.any { name ->
                        val entry = zf.getEntry(name) ?: return@any false
                        zf.getInputStream(entry).bufferedReader().use { it.readText().contains(api) }
                    }
                }
            }.getOrDefault(false)
            // 右侧必须是 polyfill 里的**定义原文**（def(...) 用单引号），不是 API 名字：
            // polyfill 顶部的版本注释里也写着这些名字，只判名字会把「定义被删、
            // 注释还在」判成绿（2026-12-07 的负向对照正是这么假绿过一次）。
            val capabilityCases = listOf(
                "URL.canParse" to "def(URL, 'canParse'",
                "URL.parse" to "def(URL, 'parse'",
                "Promise.withResolvers" to "def(Promise, 'withResolvers'",
                "AbortSignal.any" to "def(AbortSignal, 'any'",
                "AbortSignal.prototype.throwIfAborted" to "def(AbortSignal.prototype, 'throwIfAborted'",
                "structuredClone" to "globalThis.structuredClone =",
                "Object.hasOwn" to "def(Object, 'hasOwn'",
                "Object.groupBy" to "def(Object, 'groupBy'",
                "Array.fromAsync" to "def(Array, 'fromAsync'",
                "String.prototype.replaceAll" to "def(String.prototype, 'replaceAll'",
                "Array.prototype.at" to "def(Array.prototype, 'at'",
                "Array.prototype.findLast" to "def(Array.prototype, 'findLast'",
            )
            val coverageMissing = capabilityCases.filter { (api, mark) ->
                frontendUses(api) && !poly.contains(mark)
            }.map { it.first }
            val polyOk = polyVer != null &&
                poly.contains("throwIfAborted") &&
                poly.contains("AbortSignal.any") &&
                poly.contains("Promise.withResolvers") &&
                coverageMissing.isEmpty()
            if (!polyOk) {
                throw GradleException(
                    "runtime: ${src.name} lacks the WebView polyfill" +
                        (if (polyVer != null) " (found $polyVer but capability markers are missing)" else "") +
                        (if (coverageMissing.isNotEmpty())
                            " (polyfill misses API(s) the frontend uses: ${coverageMissing.joinToString()})" else "") +
                        ". Build it with scripts/build-runtime.sh.",
                )
            }
            logger.lifecycle("runtime: webview polyfill $polyVer [capability-coverage] assets=${frontendAssets.size}")

            // 白屏两条补丁（反馈 80fd70d6a5c9 / issue #138）必须**在包里**才算修：
            // collect 里接一次线不代表产物带补丁。build-runtime.sh 的 verify_zip 已经
            // 断言这两条，但 APK 侧此前只验 PTC / polyfill / sharp —— 2026-12-07 实测：
            // 用 beta.36 arm64 的原始 zip 打 debug 包**全绿**，而那个包里两条补丁都没有，
            // 装上去白屏照旧。所以这里补齐同样两条。
            val noStoreOk = zipText(src, "lib/node_modules/@deepseek-ai/dsh-host-frontend-static/lib/index.js")
                .contains("no-store")
            val diagOk = zipText(src, "lib/node_modules/@deepseek-ai/dsh-client-modules/lib/index.js")
                .contains("[diagnostics: script tags: ")
            if (!noStoreOk || !diagOk) {
                throw GradleException(
                    "runtime: ${src.name} lacks the cold-start white-screen patch(es): " +
                        (if (!noStoreOk) "frontend-static no-store " else "") +
                        (if (!diagOk) "client-modules diagnostics " else "") +
                        "- run scripts/patch-frontend-static-no-store.py / " +
                        "scripts/patch-client-modules-diagnostics.py against the runtime.",
                )
            }
            logger.lifecycle("runtime: white-screen patches present (no-store + diagnostics)")

            // issue #108：the packaged runtime must include its user-facing recovery copy.
            val ctxCopyOk = zipText(src, "lib/node_modules/@deepseek-ai/dsh-client-ui-chat/lib/client.js")
                .contains("message.failure.contextWindowExceeded")
            if (!ctxCopyOk) {
                throw GradleException(
                    "runtime: ${src.name} lacks the context-window copy patch (issue #108): " +
                        "run scripts/patch-ui-chat-context-window-copy.py against the runtime.",
                )
            }
            logger.lifecycle("runtime: ui-chat context-window copy present")
            // issue #142: require both lifecycle reconciliation and the bounded parked wait.
            val connCb = zipText(src, "lib/node_modules/@deepseek-ai/dsh-client-connection/lib/client.browser.js")
            val netRecoverOk = connCb.contains("netReconcile") &&
                connCb.contains("pageshow") && connCb.contains("Promise.race")
            if (!netRecoverOk) {
                throw GradleException(
                    "runtime: ${src.name} lacks the client-connection network recover patch (issue #142): " +
                        "run scripts/patch-client-connection-network-recover.py against the runtime.",
                )
            }
            logger.lifecycle("runtime: client-connection network recover present")
            // [sharp] On Android the ONLY loadable sharp variant is the wasm fallback
            // (@img/sharp-wasm32), reached via the android-arm64 case that
            // scripts/patch-sharp-android.py adds. Without it every message carrying an
            // image fails the whole turn as "DeepSeek Messages transport failed:
            // Could not load the sharp module using the android-arm64 runtime".
            // Patching alone is not enough - the asset must actually be inside the zip.
            // (2026-11-30: users reported this 6-7 times; the rolling runtime shipped
            //  with the patch but the wasm package was missing.)
            val wasmEntry = zfEntries(src).firstOrNull {
                it.startsWith("lib/node_modules/@img/sharp-wasm32/lib/") && it.endsWith(".node.wasm")
            }
            val wasmOk = wasmEntry != null &&
                zipHas(src, "lib/node_modules/@img/sharp-wasm32/index.cjs") &&
                zipHas(src, "lib/node_modules/@img/sharp-wasm32/versions.json") &&
                zipHas(src, "lib/node_modules/@emnapi/runtime/package.json")
            val sharpPatchOk = zipText(src, "lib/node_modules/sharp/dist/sharp.mjs")
                .contains("case \"android-arm64\"")
            if (!wasmOk || !sharpPatchOk) {
                throw GradleException(
                    "runtime: ${src.name} lacks the sharp Android fallback " +
                        (if (!sharpPatchOk) "(no android-arm64 case: the patch was not applied) "
                         else "(no @img/sharp-wasm32 asset) ") +
                        "- every message with an image would fail the whole turn. Build it with scripts/build-runtime.sh.",
                )
            }
            logger.lifecycle("runtime: sharp wasm fallback ${wasmEntry!!.substringAfterLast('/')}")

            src.copyTo(runtimeOut, overwrite = true)
            logger.lifecycle("runtime: embedded ${src.name} (${runtimeOut.length() / 1048576} MB)")
        } else {
            if (legacyZip.isFile) {
                throw GradleException(
                    "noruntime build: app/src/main/assets/runtime.zip exists and would be packaged. " +
                        "Move it out of the source tree (or build the full package instead).",
                )
            }
            logger.lifecycle("runtime: noruntime package — no runtime.zip embedded")
        }

        // 内置 SSH 插件（与 runtime 解耦）
        val hsSrc = hardsshOverride ?: legacyHardssh
        val hsOut = File(outDir, "hardssh")
        if (hsSrc.isDirectory) {
            hsSrc.copyRecursively(hsOut, overwrite = true)
            check(File(hsOut, "lib/index.js").isFile) {
                "hardssh bundle is incomplete: ${hsOut.absolutePath}"
            }
            check(File(hsOut, "node_modules/ssh2/package.json").isFile) {
                "hardssh bundle is missing ssh2: ${hsOut.absolutePath}"
            }
            logger.lifecycle("hardssh: embedded ${hsSrc.absolutePath}")
        } else {
            logger.warn("hardssh: no bundle at ${hsSrc.absolutePath}; SSH workspace will be unavailable")
        }

        // 内置用户态插件 tgz（v1.5.0）：原样进 assets，App 首启交给 `dsh plugin add`。
        // 本地调试把 tgz 丢进 local-overrides/<资产目录>/ 即可覆盖，无需改 CI。
        val pluginOverrides = mapOf(
            "mobile-layout" to mobileLayoutOverride,
            "solution-explorer" to solutionExplorerOverride,
            "remote-hub" to remoteHubOverride,
        )
        for ((assetRoot, overrideDir) in bundledProfilePlugins) {
            val src = listOfNotNull(
                pluginOverrides[assetRoot],
                File(projRoot, "local-overrides/$assetRoot").takeIf { it.isDirectory },
                // vendor/<资产名>/：feat 线把 mobile-layout 的 tgz 入库到这里，
                // 不放 src/main/assets/ —— 后者会被 AGP 自动合并一次，而本任务又把它
                // 复制进 runtimeAssetsDir，两份同名条目直接触发 "Duplicate resources"。
                File(legacyProfilePluginsDir, assetRoot).takeIf { it.isDirectory },
                file("src/main/assets/$assetRoot").takeIf { it.isDirectory },
            ).firstOrNull { it.isDirectory }
            val dst = File(outDir, assetRoot)
            if (src != null) {
                src.copyRecursively(dst, overwrite = true)
                check(File(dst, "bundle.json").isFile) {
                    "$assetRoot: bundle.json missing in ${src.absolutePath} " +
                        "(run scripts/pack-profile-plugin.sh)"
                }
                check(dst.listFiles()?.any { it.name.endsWith(".tgz") } == true) {
                    "$assetRoot: no .tgz in ${src.absolutePath}"
                }
                logger.lifecycle("$assetRoot: embedded ${src.absolutePath}")
            } else {
                logger.warn(
                    "$assetRoot: no tgz bundle (searched ${overrideDir ?: "-"}, " +
                        "${File(projRoot, "local-overrides/$assetRoot").absolutePath}, " +
                        "${File(legacyProfilePluginsDir, assetRoot).absolutePath}, " +
                        "${file("src/main/assets/$assetRoot").absolutePath}); " +
                        "this profile plugin will not be preinstalled",
                )
            }
        }

        // MANIFEST.json（生成到 build/，不再改写 src/main/assets）
        val manifestOut = File(outDir, "runtime/MANIFEST.json")
        val args = mutableListOf(
            pythonCmd,
            manifestScript.absolutePath,
            "--out", manifestOut.absolutePath,
            "--package", mode,
            "--abi", abi,
            "--repo", updateRepo,
            "--runtime-url-base", urlBase,
            "--proxy-base", proxyBaseProp,
        )
        if (hsSrc.isDirectory) args += listOf("--hardssh-dir", hsOut.absolutePath)
        if (mode == "full") args += listOf("--runtime-zip", runtimeOut.absolutePath)
        runtimeVersionProp?.let { args += listOf("--runtime-version", it) }
        // builtAt 对两种包都要传：noruntime 的 MANIFEST 也要写全运行时身份，
        // 否则 App 装完运行时只能记下 builtAt=0（见 write-runtime-manifest.py 注释）。
        if (runtimeBuiltAtProp > 0) args += listOf("--runtime-built-at", runtimeBuiltAtProp.toString())
        if (unpinned) {
            args += "--unpinned"
        } else {
            runtimeShaProp?.let { args += listOf("--runtime-sha256", it) }
            if (runtimeSizeProp > 0) args += listOf("--runtime-size", runtimeSizeProp.toString())
            if (runtimeUnpackedProp > 0) args += listOf("--runtime-unpacked", runtimeUnpackedProp.toString())
        }

        val rc = providers.exec {
            commandLine(args)
            isIgnoreExitValue = true
        }.result.get().exitValue
        if (rc != 0 || !manifestOut.isFile) {
            throw GradleException("write-runtime-manifest.py failed (exit=$rc)")
        }
        logger.lifecycle("manifest: ${manifestOut.absolutePath} (package=$mode, abi=$abi)")
    }
}
tasks.named("preBuild") { dependsOn(prepareRuntimeAssets) }
tasks.matching { it.name.startsWith("merge") && it.name.endsWith("Assets") }
    .configureEach { dependsOn(prepareRuntimeAssets) }

dependencies {
    implementation(project(":flutter"))
    // 自带网页内核：只在 -PwithGecko=true 时进依赖图，标准包不受任何影响。
    //
    // 选 GeckoView 而不是 Cefrium 的依据（同机实测，见
    // docs/reports/2026-12-04-builtin-browser-feasibility.md §五之九）：
    //   arm64 release 空壳包 85.5 MB vs 154.8 MB、连续运行不崩 vs 每次启动必崩。
    // 版本与 DSH-APP/DSHA 的 low 变体保持一致，那套宿主代码（MIT）可直接借鉴。
    if (withGecko) {
        // ★ 必须排掉 GeckoView 带的 kotlin-stdlib 2.2.x：本项目 Kotlin 编译器是 1.9.24，
        //   读到 2.2.0 的 metadata 会直接 "incompatible version of Kotlin" 报错，
        //   连本文件里的基本语法都解释不了（报的错会指到 apply/gravity 这些无关行）。
        //   GeckoView 的对外 API 全是 Java，运行时只需一个能用的 stdlib。
        implementation("org.mozilla.geckoview:geckoview-$targetAbi:143.0.20251003115653") {
            exclude(group = "org.jetbrains.kotlin", module = "kotlin-stdlib")
        }
    }
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    // 扩展中心解包链路：Termux .deb 的 data.tar.xz 解码（纯 Java 实现，~110KB）
    implementation("org.tukaani:xz:1.10")
    // Shizuku 官方 API（m1.25）：bind 服务才能触发授权弹窗与真实 adb-shell 能力
    // aidl 提供 IShizukuService/IRemoteProcess（进程执行），api 提供授权与 binder 封装
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
    implementation("dev.rikka.shizuku:aidl:13.1.5")
    // 微软 Edge 神经网络语音合成（v1.2.78）：客户端直连，需 WebSocket 客户端
    implementation("org.java-websocket:Java-WebSocket:1.6.0")
    // 远程 SSH 开发环境（v1.7.2）：让 PC 用 `ssh -p 2222` 直接进 Linux 容器，
    // VS Code Remote-SSH 也能连。**不依赖容器内的 dropbear** —— 实测 dropbear
    // 能装能监听（0.0.0.0:2222 真的在宿主网络命名空间里），但它的登录子进程
    // 在 exec 登录 shell 时打 REEXEC: preload FAIL（loader 自我重执行路径的边角），
    // 而容器内普通 fork+exec、pty+setsid+dup2+execv 全都实测正常 —— 说明那是
    // dropbear 特有的启动序列踩到了 loader 的限制。
    //
    // 所以改为在 App 进程内跑 SSH 服务端，每条命令直接走 LinuxContainerRunner
    // （产线已用 40+ 轮的稳定路径），完全绕开容器内的进程启动边角。
    //
    // 为什么 MINA SSHD 而不是自己写协议：SSH 的密钥交换、加密、通道多路复用、
    // 认证协商都极易写错，而 VS Code Remote-SSH 会用到不少边角（肤纹、多通道、
    // 窗口调整、exit-status）。用成熟实现，我们只写「收到 exec 请求后丢给容器」。
    //
    // 排除项说明：
    //  · sshd-sftp 不引 —— 它要额外的文件系统抽象，而 scp/sftp 可以在容器内
    //    用 `ssh exec` 跑 `cat` 代替（VS Code Remote-SSH 不用 sftp）；
    //  · bcrypt/pkcs11/slf4j 都不需要：用明文密码 + 现有 benyHeader 认证。
    implementation("org.apache.sshd:sshd-core:2.14.0") {
        // Android 没有 slf4j 绑定，留着只会启动时刷一堆 no-op 警告
        exclude(group = "org.slf4j", module = "slf4j-api")
    }
    // Android 没有 java.security 的 Ed25519 实现（API 33 才有），MINA SSHD 默认
    // 会尝试用它来生成 host key。加这个纯 Java 实现兜底，否则在 Android 12/13
    // 上生成 host key 会抛 NoSuchAlgorithmException。
    implementation("net.i2p.crypto:eddsa:0.3.0")
    // 离线语音识别已移除（v1.2.75）：small 模型质量差、大模型 228MB 不划算。
    // 语音通道 = 系统识别 → 云端 API（免费或自建，OpenAI 兼容），见 CloudAsr。
    // 离线 OCR（v1.2.123）：ML Kit 中文文本识别 bundled 版——模型随 APK 分发，
    // 不依赖 Google Play 服务（国内 ROM 可用）。无障碍节点树缺失的场景
    // （WebView 不暴露节点、自绘/Canvas 界面）从截图提取文字作为 dump 兜底。
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    // 真 PTY 终端（对齐 DSHA）：Termux 拆出的 terminal-view / terminal-emulator
    // （Apache 2.0）。坐标是 JitPack 多模块真实 groupId（com.termux.termux-app）。
    // AAR 自带的 jni/.../libtermux.so 为 4 KB 页对齐，Android 15+ 的 16 KB 页内核
    // 真机上 dlopen 会失败 —— 本仓库用 scripts/termux-jni 重编了同版本 16 KB 页
    // 对齐的 libtermux.so（jniLibs/ 下），由 packaging.pickFirsts 覆盖 AAR 旧库。
    implementation("com.termux.termux-app:terminal-view:0.118.0")
    // Material 3（v1.5.x）：设置页外观先做 MD3 试点。组件（MaterialCardView /
    // MaterialButton / Slider 等）随库分发，不依赖 Play 服务，国内 ROM 可用。
    // 1.12.0 是最后一个 compileSdk 34 可用的稳定线，与本仓库 compileSdk 36 兼容。
    //
    // ★合并说明（2026-11-09）：两侧都有这条依赖但来源不同 ——
    //   main 经 PR #97 的 MD3 界面需要它；feat 的 MD3 设置页重构也需要它。
    //   合并后 MD3 主题整包保留，因此这条依赖必须留下，否则 MaterialCardView /
    //   MaterialAlertDialogBuilder 等全部编译不过。
    implementation("com.google.android.material:material:1.14.0")

    // 纯 JVM 单元测试（v1.6）：`EndpointCatalog.search()` 这类不碰 Android API
    // 的逻辑必须能在本机跑，不能只靠 py 探针读源码 —— 探针只能证明「代码长这样」，
    // 证明不了「跑起来是这个结果」。junit4 + 纯 kotlin stdlib 足够，不引 Robolectric。
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303") // JVM tests need a real JSON parser.
}

// ---------------------------------------------------------------------------
// 把 Kotlin 编译器自身的 classpath 打印成绝对路径（v1.7.15）。
//
// 为什么需要它：`scripts/run-a11y-jvm-test.sh` 需要 kotlin-compiler-embeddable
// 及它的运行时依赖才能在本机直接驱动 K2JVMCompiler。原实现是去 Gradle 缓存里
// 按 artifact 名猜路径 —— 但 `gradle :app:dependencies` **只解析元数据、不下载
// artifact**，干净 runner 上缓存里只有 pom 没有 jar，脚本于是整体 SKIP。
// 版本号更不能写死：kotlinCompilerClasspath 里 kotlin-reflect 是 1.6.10、
// annotations 是 13.0，与项目的 Kotlin 1.9.24 无关。
//
// `configuration.files` 会强制下载 artifact，再把绝对路径打印出来，
// 是唯一不依赖缓存布局的做法。用法（工作流里就是这么调的）：
//   gradle -p . -q :app:printKotlinCompilerClasspath > /tmp/kcp.txt
//   KOTLIN_CP_FILE=/tmp/kcp.txt bash scripts/run-a11y-jvm-test.sh
tasks.register("printKotlinCompilerClasspath") {
    group = "verification"
    description = "打印 kotlinCompilerClasspath 的 jar 绝对路径（供 run-a11y-jvm-test.sh 使用）"
    val jars = configurations.named("kotlinCompilerClasspath")
    doLast {
        jars.get().files
            .filter { it.name.endsWith(".jar") }
            .forEach { println(it.absolutePath) }
    }
}
