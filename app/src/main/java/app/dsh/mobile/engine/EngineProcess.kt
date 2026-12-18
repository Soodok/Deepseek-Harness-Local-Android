package app.dsh.mobile.engine

import android.util.Log
import java.io.File
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 引擎进程句柄：封装 master fd 的日志泵与退出监听。
 *
 * 日志策略：双写 —— logcat（调试）+ filesDir/engine.log 环形截断（用户可导出反馈）。
 * 退出监听跑在专用线程上阻塞 nativeWaitChild，完成后 complete future。
 */
class EngineProcess private constructor(
    private val masterFd: Int,
    private val logFile: File,
    private val suUsed: Boolean = false,
) {
    private val closed = AtomicBoolean(false)
    val exitFuture = CompletableFuture<Int>()

    /** PTY 跟踪的子进程 PID（su -c 模式下是 su 外壳；真正 node 在其子进程组） */
    val pid: Int get() = Pty.nativeChildPid()

    private val pumpThread = Thread({ pumpLoop() }, "dsh-log-pump").apply {
        isDaemon = true
        start()
    }

    private val waitThread = Thread({
        val status = Pty.nativeWaitChild()
        // ⚠️ v1.2.110：解析并记录退出原因 —— 用户反馈「进程异常退出」且升级路径必现、
        // 卸载重装正常，说明是旧数据/旧状态触发。引擎是被信号杀的（native crash、
        // OOM kill）还是正常退出，这行一眼可见；配合 boot step 日志能圈出是哪一步。
        // waitpid status：低 7 位 = 终止信号（0 = 正常退出），高 8 位 = 退出码。
        val signal = status and 0x7f
        val exitCode = status shr 8
        Log.w(
            TAG,
            "engine exited: status=$status signal=$signal exit=$exitCode" +
                (if (signal != 0) " (killed by signal, likely crash or OOM)" else ""),
        )
        exitFuture.complete(status)
    }, "dsh-waiter").apply {
        isDaemon = true
        start()
    }

    private fun pumpLoop() {
        try {
            FileInputStream(FileDescriptor().apply {
                // 反射注入 fd 是 Android 平台惯例（libcore 未提供公开构造）
                val field = FileDescriptor::class.java.getDeclaredField("descriptor")
                field.isAccessible = true
                field.setInt(this, masterFd)
            }).use { input ->
                EngineLog.append(
                    logFile,
                    "---- engine start ${System.currentTimeMillis()} ----\n" +
                        "device: ${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL} "
                        + "SDK=${android.os.Build.VERSION.SDK_INT} "
                        + "Android=${android.os.Build.VERSION.RELEASE} ${android.os.Build.VERSION.INCREMENTAL}\n",
                )
                val buf = ByteArray(4096)
                val bb = java.nio.ByteBuffer.wrap(buf)
                // ⚠️ 不能直接 `String(buf, 0, n, UTF_8)`：read() 的 4096 字节边界会把
                // 一个 UTF-8 多字节字符（中文 3 字节）从中间切开，两侧各自解出 U+FFFD。
                // 表现是 engine.log / logcat 里每隔几 KB 出现一个乱码字符，用户导出
                // 日志时看着像文件损坏。带 CONCAT 的 decoder 会把残缺字节留到下一块。
                val decoder = Charsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPLACE)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPLACE)
                val cb = java.nio.CharBuffer.allocate(8192)
                fun emitDecoded() {
                    cb.flip()
                    if (cb.hasRemaining()) {
                        val chunk = cb.toString()
                        Log.d(TAG, chunk.trim())
                        EngineLog.append(logFile, chunk)
                    }
                }
                while (!closed.get()) {
                    bb.clear()
                    val n = input.read(buf)
                    val eof = n < 0
                    bb.limit(if (eof) 0 else n)
                    do {
                        cb.clear()
                        val res = decoder.decode(bb, cb, eof)
                        emitDecoded()
                        if (res.isUnderflow) break
                    } while (true)
                    if (eof) {
                        // 收尾：把 decoder 内部最后残留的不完整序列冲出来（按 REPLACE）
                        do {
                            cb.clear()
                            val res = decoder.flush(cb)
                            emitDecoded()
                            if (res.isUnderflow) break
                        } while (true)
                        break
                    }
                }
            }
        } catch (e: IOException) {
            if (!closed.get()) Log.w(TAG, "log pump ended: ${e.message}")
        }
    }

    /**
     * 优雅停止：TERM → [graceMs] 宽限 → KILL。
     * 用户手动重启走短宽限（默认 10s 太久——引擎若对 TERM 无响应，用户要干等满 10s
     * 才等到 KILL，实测反馈「重启很久很久」）；进程内退出后立即返回，正常情况 <1s。
     * 会话 JSONL 是逐条追加落盘的，缩短宽限只影响极小的尾部窗口，且原本超时也是 KILL。
     */
    fun stop(graceMs: Long = 10_000) {
        if (!closed.compareAndSet(false, true)) return
        val t0 = System.currentTimeMillis()
        Pty.nativeSignalChild(15)
        val deadline = t0 + graceMs
        while (System.currentTimeMillis() < deadline && !exitFuture.isDone) {
            Thread.sleep(50)
        }
        val graceful = exitFuture.isDone
        if (!graceful) Pty.nativeForceKill()
        Log.i(TAG, "engine stop: ${System.currentTimeMillis() - t0}ms (graceful=$graceful, grace=$graceMs)")
        // 【v1.2.22 事故】root 模式（su -c）下 PTY 只能杀到 su 外壳，exec node 的
        // 孙进程成孤儿继续霸占 3080 → 普通引擎 EADDRINUSE 反复重启（「异常退出」循环
        // 但页面/AI 正常，服务的是孤儿）。进程组 + 子进程双保险击杀。
        if (suUsed && pid > 0) {
            // v1.2.108：改走 Privilege.runSu —— 旧实现硬编码 `su -c`（toybox 风格 su 会报
            // `invalid uid/gid '-c'` 并被 runCatching 吞掉，击杀静默失败），
            // 且自带一份**不完整**的 su 路径表（漏了 /vendor/bin、/data/adb/magisk、
            // /data/adb/ksu），Magisk/KernelSU 设备上会直接跳过击杀 → 孤儿占着 3080/3083。
            // runSu 内部用 findSu() 覆盖全部路径，并按设备实测挑可用的 su 形式。
            Privilege.runSu("kill -9 -- -$pid 2>/dev/null; pkill -9 -P $pid 2>/dev/null; true")
        }
        pumpThread.join(1_000)
    }

    companion object {
        private const val TAG = "EngineProcess"

        /**
         * 原生模式启动 node 时的中转解释器（v1.6.3）。
         *
         * 必须是**绝对路径**：`dsh_pty.c` 用 `execve(cmd, ...)`，execve 不搜索 PATH，
         * 而子进程已 chdir 到 workspaces，那里没有 sh。
         *
         * 为什么不直接 execve node：见 spawn() 非 root 分支的注释 —— App 进程
         * AT_SECURE=1 会让链接器剥掉 LD_LIBRARY_PATH，没有 RPATH 的 runtime node
         * 会在 execve 那一刻因找不到 libz.so.1 直接死。
         */
        private const val SYSTEM_SH = "/system/bin/sh"

        /**
         * 引擎启动的参数覆盖（Linux 容器模式专用）。
         *
         * 为什么需要它：原生模式与容器模式的 argv 结构完全不同 ——
         * ```
         * 原生：node --expose-internals <entry> web --patch X --no-open
         * 容器：dsh_alpine -m /eng:<host> ROOTFS INTERP node --expose-internals /eng/<entry> web ...
         * ```
         * 在原有链式 add 里插值会把两种模式搅在一起，且容器的 `-m` 参数必须
         * 出现在 rootfs 之前（位置敏感）。所以干脆整段替换。
         */
        data class Override(
            val argv: List<String>,
            val cwd: File,
            val privilegeWrapped: Boolean = false,
        )

        /**
         * fork 引擎进程。
         * @throws EngineStartException execve 失败（含 errno）
         */
        /**
         * fork 引擎进程。
         * @param suPath 非空时以 su 整体提权启动（Root 模式）：cmd=su, args=-c "<node> ..."，
         *               引擎 node 将以 uid 0 运行。null 则直接 exec node（普通/Shizuku 模式）。
         * @param override 非空时**完全替换**默认的 argv 构造（Linux 容器模式用）。
         *                 给了 override 后 [nodeBin] / [entryJs] / [patchPaths] / [extraFlags]
         *                 都不参与拼装 —— 因为容器模式的 argv 结构完全不同（要带
         *                 `dsh_alpine ROOTFS INTERP GUEST` 前缀与 `-m` bind 参数），
         *                 在原有链式 add 里插值只会把两种模式搅在一起。
         *                 容器模式也不支持 [suPath]（免 root 是它的核心价值），传了会被忽略。
         * @throws EngineStartException execve 失败（含 errno）
         */
        fun spawn(
            nodeBin: File,
            entryJs: File,
            cwd: File,
            env: Array<String>,
            logFile: File,
            suPath: String? = null,
            patchPaths: List<String> = emptyList(),
            extraFlags: List<String> = emptyList(),
            override: Override? = null,
        ): EngineProcess {
            if (override != null) {
                // Linux 容器模式：argv 与 cwd 由调用方给全，这里只负责 fork + 日志。
                //
                // ⚠️ 关于 su：容器**本身**不需要 root（seccomp 方案的核心价值就是
                // 非特权运行）。但 App 的 ROOT 模式下，原生引擎历史上以 root 身份
                // 创建了 dsh-home 里的文件（profiles/web 属主 root:root），容器以
                // App uid 去写就 EACCES。为了不破坏已有数据、也不让用户手动改权限，
                // ROOT 模式下容器同样经 su 启动 —— 这样文件属主与原生模式一致，
                // 用户切换模式时 dsh-home 不需要任何迁移。
                //
                // 注意这与「免 root 能力」不矛盾：免 root 指的是**没有 root 的设备
                // 也能用**（普通模式下 suPath 为 null，容器直接以 App uid 起），
                // 不是「有 root 也必须不用」。
                var cmd = override.argv.first()
                var args = override.argv.drop(1).toTypedArray()
                if (suPath != null && !override.privilegeWrapped) {
                    // 与原生模式同一套 su 包装约定：cmd=su 绝对路径，
                    // args 由 usableSuPrefix 给出（首个元素丢弃），内部再 exec 真命令。
                    val prefix = Privilege.usableSuPrefix() ?: throw EngineStartException("no usable su (tried -c / 0 / root -c)")
                    val inner = StringBuilder()
                    inner.append("exec ").append(shellQuote(cmd))
                    args.forEach { inner.append(' ').append(shellQuote(it)) }
                    // su 会把 HOME/PATH 重置成目标用户的，必须自己 export 一次
                    val homeVar = env.firstOrNull { it.startsWith("HOME=") }?.substringAfter('=')
                    val pathVar = env.firstOrNull { it.startsWith("PATH=") }?.substringAfter('=')
                    val dshHomeVar = env.firstOrNull { it.startsWith("DSH_HOME=") }?.substringAfter('=')
                    val tmpVar = env.firstOrNull { it.startsWith("TMPDIR=") }?.substringAfter('=')
                    inner.insert(0, buildString {
                        append("cd ").append(shellQuote(override.cwd.absolutePath))
                        if (!homeVar.isNullOrEmpty()) append(" && export HOME=").append(shellQuote(homeVar))
                        if (!pathVar.isNullOrEmpty()) append(" && export PATH=").append(shellQuote(pathVar))
                        if (!dshHomeVar.isNullOrEmpty()) append(" && export DSH_HOME=").append(shellQuote(dshHomeVar))
                        if (!tmpVar.isNullOrEmpty()) append(" && export TMPDIR=").append(shellQuote(tmpVar))
                        append(" && ")
                    })
                    cmd = suPath
                    args = (prefix.drop(1) + inner.toString()).toTypedArray()
                }
                val fd = Pty.nativeForkPty(
                    cmd = cmd,
                    args = args,
                    cwd = override.cwd.absolutePath,
                    env = env,
                    rows = 40,
                    cols = 120,
                )
                if (fd < 0) throw EngineStartException("fork failed, errno=${-fd}")
                return EngineProcess(
                    fd,
                    logFile,
                    suUsed = suPath != null || override.privilegeWrapped,
                )
            }
            var cmd = nodeBin.absolutePath
            // patchPaths：App 侧的启动层，按官方 CLI 的 repeatable `--patch` 传入：
            //   ① 内置 SSH 插件的 bundle patch（seam 切换 + SSH 入口）
            //   ② Android 适配覆盖层（沙箱模式、目录选择器、窄屏 UI 等）
            // ⚠️ 必须紧跟 `web` 之后：Launcher 只解析自己认识的 flag，遇到第一个
            // 未知参数就把后续 argv 原样交给 web app；`web --no-open --patch x`
            // 会让 --patch 落到 web app 的解析器里报 unknown option（实测 0.2.1）。
            // extraFlags：V8 参数注入点。当前由调用方传入两项：
            //   ① `--max-old-space-size`（EngineConfig.engineHeapFlag）
            //   ② 编译缓存刷盘器的 `--require`
            // ⚠️ 关于堆：**只往上放，绝不往下压**。用户真正吃内存的场景是软件编译
            // （clang/rustc/gradle），把上限压低会直接让构建 OOM 失败；
            // 而 Android 上 node 的默认上限只有 1120MB（实测，见 EngineConfig），
            // 装不下稍大的会话 —— 所以按机型上调，方向与「不限制堆」的初衷一致。
            var args = buildList {
                add("--expose-internals")
                addAll(extraFlags)
                add(entryJs.absolutePath)
                add("--profile"); add("web")
                patchPaths.forEach { add("--patch"); add(it) }
                add("--no-open")
                add("--port"); add(LocalPorts.web.toString())
            }.toTypedArray()
            if (suPath != null) {
                // Root 整体提权启动。
                //
                // ⚠️ v1.2.100：**不能固定拼 `su -c`** —— 酷安用户（Android 15）反馈
                // 「授予 root 后检测不到 su」，根因就是那台设备的 su 是 toybox 版：
                //     su: invalid uid/gid '-c'
                // 它只认位置参数（`su 0 <cmd>`），不认 `-c`。旧实现写死 -c → 引擎起不来。
                // 现在由 Privilege.usableSuPrefix() 实测挑出可用形式（-c / 0 / root -c）。
                //
                // ⚠️⚠️ 但 **cmd 必须保持绝对路径**（实测回归教训）：native 层
                // `dsh_pty.c` 用 `execve(cmd, ...)`，**execve 不搜索 PATH** —— 传裸
                // "su" 会按相对路径解析，而子进程已 chdir 到 workspaces，那里没有 su，
                // 直接 ENOENT / exit 127，Root 模式全灭。所以：
                //   · cmd   = findSu() 给的绝对路径（调用方已传入 suPath）
                //   · args  = usableSuPrefix() 给出的**参数部分**（首个元素是 "su"，丢弃）
                val inner = StringBuilder()
                inner.append("exec ").append(nodeBin.absolutePath)
                args.forEach { inner.append(' ').append(shellQuote(it)) }
                // ⚠️ v1.2.108：**su 会把 HOME 重置成目标用户的家目录**（root → "/"），
                // 我们在 env 里注入的 `HOME=$DSH_HOME` 根本穿透不过来。
                // 后果不是「少了点便利」而是**包管理工具开箱就坏** —— 内置测试实测：
                // root 模式下 `pnpm -v` 直接
                //     Error: ENOENT: mkdir '/.cache/node/corepack/v1'
                // （往只读的 / 写缓存失败），同一条链上还有 npm、`git config --global`、
                // ssh known_hosts、.npmrc。所以 su 之后必须自己 export 一次，
                // 不能指望调用方传的 env 能穿过去。PATH 同理（su 也可能重置，
                // 而引擎的 PATH 里带着 bin/ 下的全部工具）。
                val homeVar = env.firstOrNull { it.startsWith("HOME=") }?.substringAfter('=')
                val pathVar = env.firstOrNull { it.startsWith("PATH=") }?.substringAfter('=')
                val dshHomeVar = env.firstOrNull { it.startsWith("DSH_HOME=") }?.substringAfter('=')
                val bootIdVar = env.firstOrNull { it.startsWith("DSH_ANDROID_BOOT_ID=") }?.substringAfter('=')
                val bridgeTokenVar = env.firstOrNull { it.startsWith("DSH_BRIDGE_TOKEN=") }?.substringAfter('=')
                val petTokenVar = env.firstOrNull { it.startsWith("DSH_PET_BRIDGE_TOKEN=") }?.substringAfter('=')
                if (homeVar.isNullOrEmpty() || pathVar.isNullOrEmpty()) {
                    // 取不到就等于静默退回「HOME=/ 、pnpm 开箱即坏」的老 bug，
                    // 所以必须留痕：当前唯一调用方（EngineConfig.buildEnv）保证有值，
                    // 但将来新增调用方传了精简 env 时，这条日志就是唯一的线索。
                    android.util.Log.w(
                        TAG,
                        "root spawn: env missing HOME/PATH (home=${!homeVar.isNullOrEmpty()}, path=${!pathVar.isNullOrEmpty()})",
                    )
                }
                // ⚠️ v1.6.3：su 之后**也必须 export LD_LIBRARY_PATH**。
                // 与上面 HOME/PATH 同一类问题（su 重置环境），但后果更硬：
                // runtime 的 node 是 Termux 构建，DT_NEEDED 里有 libz.so.1、libcares.so
                // 等只存在于 $root/lib 的库。丢掉这个变量，bionic 在 execve 那一刻就报
                //     CANNOT LINK EXECUTABLE ".../bin/node": library "libz.so.1" not found
                // 引擎直接死，日志里只有一行 linker 报错（没有崩溃栈，极易误判成别的问题）。
                // 真机 arm64 一直没暴露是因为那份 node 自带 RPATH；换成没有 RPATH 的
                // 构建（x86_64）立刻现形。
                val libPathVar = env.firstOrNull { it.startsWith("LD_LIBRARY_PATH=") }?.substringAfter('=')
                inner.insert(
                    0,
                    buildString {
                        append("cd ").append(shellQuote(cwd.absolutePath))
                        if (!homeVar.isNullOrEmpty()) append(" && export HOME=").append(shellQuote(homeVar))
                        if (!pathVar.isNullOrEmpty()) append(" && export PATH=").append(shellQuote(pathVar))
                        if (!dshHomeVar.isNullOrEmpty()) append(" && export DSH_HOME=").append(shellQuote(dshHomeVar))
                        if (!libPathVar.isNullOrEmpty()) append(" && export LD_LIBRARY_PATH=").append(shellQuote(libPathVar))
                        if (!bridgeTokenVar.isNullOrEmpty()) append(" && export DSH_BRIDGE_TOKEN=").append(shellQuote(bridgeTokenVar))
                        append(" && export DSH_BRIDGE_PORT=${AgentBridge.PORT} DSH_WEB_PORT=${LocalPorts.web} PORT=${LocalPorts.web}")
                         if (!petTokenVar.isNullOrEmpty()) append(" && export DSH_PET_BRIDGE_TOKEN=").append(shellQuote(petTokenVar))
                         if (!bootIdVar.isNullOrEmpty()) append(" && export DSH_ANDROID_BOOT_ID=").append(shellQuote(bootIdVar))
                        append(" && ")
                    },
                )
                // ⚠️ v1.3.1：su 探测失败通常是**瞬时**的（App 被强杀后立刻重启，
                // magiskd 尚未重建会话 / 设备刚开机 daemon 未就绪）。旧实现一次探测
                // 失败就直接抛 EngineStartException，配合退避 fast-path 会让「二次启动」
                // 在前几轮必然失败。这里给两次短重试，把窗口让给 daemon 恢复。
                val prefix = Privilege.usableSuPrefix()
                    ?: run {
                        android.util.Log.w(TAG, "usableSuPrefix failed — retrying once after 1.2s (su may still be starting)")
                        Thread.sleep(1_200)
                        Privilege.usableSuPrefix()
                    }
                    ?: throw EngineStartException("no usable su (tried -c / 0 / root -c)")
                cmd = suPath                                  // 绝对路径，execve 需要
                args = (prefix.drop(1) + inner.toString()).toTypedArray()
            } else {
                // ⚠️ v1.6.3：非 root 模式**必须经 /system/bin/sh 中转**，不能直接 execve node。
                //
                // 平台行为（实测，Android 14 / x86_64 模拟器）：App 进程被 bionic 标记
                // AT_SECURE=1，链接器会**剥掉 LD_LIBRARY_PATH**。而 runtime 的 node 是
                // Termux 构建，DT_NEEDED 里 libz.so.1 / libcares.so 只存在于 $root/lib，
                // 于是直接 execve 必然：
                //     CANNOT LINK EXECUTABLE ".../bin/node": library "libz.so.1" not found
                // 引擎在 execve 那一刻就死，**没有崩溃栈**，日志里只有一行 linker 报错，
                // 极容易被误判成「runtime 没装好」或「node 二进制坏了」。
                //
                // 经 /system/bin/sh 中转后，sh 本身不是 setuid 程序 → AT_SECURE=0 →
                // 它 export 的 LD_LIBRARY_PATH 对随后 exec 的 node 生效（实测同一台机器
                // 上直连失败、经 sh 成功）。`exec` 会**替换** sh 进程，pid 不变，
                // dsh_pty.c 的 PR_SET_PDEATHSIG 依然有效，没有多一层僵尸外壳。
                //
                // 为什么真机 arm64 一直没暴露：那份 node 自带 RPATH，不依赖该变量。
                // 所以这里不是「为模拟器特判」——它让启动不依赖 runtime 是否编了 RPATH，
                // 对没有 RPATH 的构建同样是修 bug。
                val libPathVar = env.firstOrNull { it.startsWith("LD_LIBRARY_PATH=") }?.substringAfter('=')
                if (!libPathVar.isNullOrEmpty()) {
                    val inner = StringBuilder("exec ").append(shellQuote(nodeBin.absolutePath))
                    args.forEach { inner.append(' ').append(shellQuote(it)) }
                    cmd = SYSTEM_SH
                    args = arrayOf(
                        "-c",
                        "export LD_LIBRARY_PATH=" + shellQuote(libPathVar) + "; " + inner,
                    )
                }
            }
            val fd = Pty.nativeForkPty(
                cmd = cmd,
                args = args,
                cwd = cwd.absolutePath,
                env = env,
                rows = 40,
                cols = 120,
            )
            if (fd < 0) throw EngineStartException("fork failed, errno=${-fd}")
            return EngineProcess(fd, logFile, suPath != null)
        }

        /** POSIX sh 单引号转义（防注入/路径含空格） */
        private fun shellQuote(s: String): String {
            if (!s.contains(Regex("[\\s\"'\\\\]"))) return "'$s'"
            return "'" + s.replace("'", "'\\''") + "'"
        }
    }
}

class EngineStartException(message: String) : Exception(message)
