package app.dsh.mobile.engine

import android.content.Context
import android.util.Log
import java.io.File
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/**
 * Linux 容器执行器 —— 在 rootfs 内跑命令的唯一入口。
 *
 * ## 职责边界
 *
 * 本类**不**负责部署（那是 [LinuxEnvironmentManager] 的事），只负责：
 * 1. 拼出正确的 argv（`dsh_alpine ROOTFS INTERP GUEST ...`）
 * 2. 注入容器内必需的环境变量（`PATH` / `HOME` / `TMPDIR` / apk 镜像配置）
 * 3. 处理退出码与超时，把 stderr 收进结果对象
 *
 * ## 两条容易踩的规则
 *
 * **一、绝不能把宿主路径传给 guest。** 容器内的 `/tmp` 是 rootfs 里的 `/tmp`，
 * 宿主的 `/data/local/tmp` 在 guest 里**不存在**。历史上我把启动脚本写到宿主
 * `/tmp` 再让容器 `sh /tmp/x.sh`，报 `can't open '/tmp/x.sh': No such file`，
 * 排查了很久。所有要传给 guest 的文件路径都必须是 **rootfs 内的路径**。
 *
 * **二、`TMPDIR` 必须显式设成 `/tmp`。** 容器进程默认继承宿主的
 * `TMPDIR=/data/local/tmp`，而这个路径在 guest 里不存在，会让 DSH 引擎的
 * spill-local 插件直接失败（实测报 `ENOENT: mkdtemp '/data/local/tmp/dsh-spill-XXXXXX'`）。
 *
 * ## 关于 rootfs 内没有 DNS
 *
 * 容器内 musl 直连 UDP 53 被 Android netd/SELinux 拦截（实测 `nslookup` 报
 * `write to '223.5.5.5': Operation not permitted`），所以 `apk` 靠静态
 * `/etc/hosts` 解析。本类在首次执行前确保这两个文件存在且内容正确。
 */
class LinuxContainerRunner(private val ctx: Context) {

    /** 结果对象 */
    data class Result(
        val exitCode: Int,
        val stdout: String,
        val stderr: String,
        val timedOut: Boolean = false,
        val durationMs: Long = 0L,
    ) {
        val ok: Boolean get() = exitCode == 0 && !timedOut
        /** 合并输出，便于把原始报错贴给用户（纪律：跑不通必须贴原始报错） */
        fun combined(): String =
            buildString {
                if (stdout.isNotBlank()) append(stdout.trim())
                if (stderr.isNotBlank()) {
                    if (isNotEmpty()) append('\n')
                    append(stderr.trim())
                }
            }.trim()
    }

    private val env = LinuxEnvironmentManager.get(ctx)

    /**
     * 在 rootfs 内执行一条命令。
     *
     * @param guestPath rootfs 内的程序路径，如 `/bin/busybox` 或 `/usr/bin/node`
     * @param args      传给该程序的参数（rootfs 内的路径语义）
     * @param timeoutMs 超时；超时后强杀进程树
     * @param workdir   rootfs 内的工作目录（null = 不切换）
     * @param extraEnv  额外环境变量（形如 `KEY=VALUE`）
     */
    fun run(
        guestPath: String,
        args: List<String> = emptyList(),
        timeoutMs: Long = 60_000L,
        workdir: String? = null,
        extraEnv: List<String> = emptyList(),
        stdin: String? = null,
        /**
         * 跳过 [ensureReady]。
         *
         * ⚠️ 这是给**基础包安装自己**用的逃生门。ensureReady() 会触发
         * ensureBootstrapPackages()，而后者又要调 run() 去跑 apk ——
         * 不加这个开关就是 run → ensureReady → bootstrap → run 的无限递归，
         * 表现为启动卡住、后台线程打转、.dsh-bootstrap 永远写不出来。
         * 那条路径上的 rootfs / 运行器 / 配置文件都已由外层 ensureReady 检查过。
         */
        skipReady: Boolean = false,
        option: LinuxRootfsCatalog.Option = env.activeOption(),
        /**
         * 逐行回调（可选）。非 null 时每读到一行就回调一次，用于「装包/下载要给
         * 用户看进度」的长任务 —— 这些命令可能跑几分钟，只在结束时返回结果的话
         * 界面上只能干转圈，用户既不知道还在动、也不知道卡在哪一步。
         *
         * 回调在读取线程上执行，**不得做 UI 操作**（调用方自行 runOnUiThread）。
         * 抛异常会被吞掉并继续读流，不会中断子进程。
         */
        onLine: ((String) -> Unit)? = null,
    ): Result {
        if (!skipReady && !ensureReady(option)) {
            return Result(-2, "", "Linux environment not ready (rootfs deploy failed)")
        }

        // 动态链接器必须跟随**当前发行版**：Alpine 用 musl 的 ld-musl-*，
        // glibc 用 ld-linux-*。传错的话容器连第一个程序都起不来
        // （musl interp 加载 glibc 二进制报 "LOADER: preload FAIL"）。
        val rootfs = env.rootfsDir(option)
        val argv = when (Sandbox.resolve(ctx)) {
            // ★有 root 时走内核原生 chroot：没有 seccomp filter、没有 SIGSYS
            //   路径翻译，实测 stat 快 3.6×、open 快 1.9×（见 LinuxSandbox 的
            //   对照表）。argv 契约完全不同 —— 不传 interp（内核按 ELF 自己的
            //   PT_INTERP 装载），也不需要 runner 二进制。
            Sandbox.CHROOT -> {
                // v1.7.8：chroot 的 bind 表是「显式 mount --bind」，不像 seccomp
                // loader 那样自动读 -m 表 —— 所以 /eng 必须在这里显式补一条，
                // 否则容器里没有 scr/dev/loop，`dev linux exec` 一律 127。
                val eng = EngineConfig.engineRoot(ctx)
                val extra = if (eng.isDirectory) listOf("/eng" to eng) else emptyList()
                val built = ChrootArgv.build(
                    rootfs,
                    listOf(guestPath) + args,
                    extra,
                    extraEnv = extraEnv,
                )
                if (built == null) {
                    // su 在这一刻失效（授权被撤销 / 用户拒绝）→ 如实退回 seccomp，
                    // 不假装用 root。Sandbox.resolve 已探测过一次，这里兜住
                    // 「探测通过但真用的时候权限没了」的竞态。
                    Log.w(TAG, "chroot arg build failed at exec time — falling back to seccomp")
                    buildList {
                        addAll(EngineConfig.linuxContainerArgv(ctx, rootfs, option.interpPath))
                        add(guestPath)
                        addAll(args)
                    }
                } else {
                    Log.d(TAG, "exec via ${ChrootArgv.describe(built)}")
                    built
                }
            }
            Sandbox.SECCOMP -> buildList {
                addAll(EngineConfig.linuxContainerArgv(ctx, rootfs, option.interpPath))
                add(guestPath)
                addAll(args)
            }
        }
        val t0 = System.currentTimeMillis()
        return exec(argv, rootfs, timeoutMs, workdir, extraEnv, stdin, onLine)
            .copy(durationMs = System.currentTimeMillis() - t0)
    }

    /**
     * 便利方法：在 rootfs 内跑 shell 片段。
     *
     * shell 路径按发行版选：Alpine 只有 busybox 的 `sh`（没有 /bin/sh 实体，
     * 但 /bin/sh -> busybox 的链接存在）；glibc 发行版有 dash 的 `/bin/sh`，
     * 且**没有 busybox**。用 `/bin/sh` 两边都能跑。
     */
    fun shell(
        script: String,
        timeoutMs: Long = 60_000L,
        workdir: String? = null,
        extraEnv: List<String> = emptyList(),
    ): Result = run("/bin/sh", listOf("-c", script), timeoutMs, workdir, extraEnv)

    /**
     * 在容器内执行 argv 并收集输出。
     *
     * ⚠️ 并发控制：[SEM] 限制同时最多 3 个容器进程。不是性能考虑，而是
     * **稳定性**：Android 12+ 的 phantom process killer 在进程数超过约 32 时
     * 会杀 rootfs 进程；而且实测同时跑 3 个满负载引擎会把设备内存压到接近
     * OOM（15016MB 里用掉 14547MB，设备直接重启）。
     */
    private fun exec(
        argv: List<String>,
        rootfs: File,
        timeoutMs: Long,
        workdir: String?,
        extraEnv: List<String>,
        stdin: String?,
        onLine: ((String) -> Unit)? = null,
    ): Result {
        var permit = false
        return try {
            // ★等待许可的最长时间 = min(timeoutMs, SEM_WAIT_MAX_MS)。
            //
            // 原来直接用 timeoutMs（默认 60 秒），后果是：只要许可被占满，
            // 这次调用就白等 60 秒才开始干活。而这个 Semaphore 会被**冻死**的
            // 子进程长期占住 —— Android 的 Cgroup Freezer 在息屏/后台会把整个
            // 进程组冻在 do_freezer_trap，容器子进程跟着冻住、永不退出。
            // 实测：Ubuntu 模式 spawn 固定卡 60195ms，就是在这里等满了一整个
            // timeoutMs（当时有 4 个 quirks 容器残留，wchan 全是 do_freezer_trap）。
            //
            // 抢不到许可说明有别的容器在跑，等 8 秒已经足够让正常的短命调用让出；
            // 再久就是「冻死的残留」，等下去毫无意义 —— 直接如实报错。
            val waitMs = minOf(timeoutMs, SEM_WAIT_MAX_MS)
            permit = SEM.tryAcquire(waitMs, TimeUnit.MILLISECONDS)
            if (!permit) {
                return Result(
                    -3,
                    "",
                    "concurrency limit reached (waited ${waitMs}ms, >${SEM.availablePermits()} container processes)",
                )
            }
            doExec(argv, rootfs, timeoutMs, workdir, extraEnv, stdin, onLine)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            Result(-4, "", "interrupted: ${e.message}")
        } finally {
            if (permit) SEM.release()
        }
    }

    private fun doExec(
        argv: List<String>,
        rootfs: File,
        timeoutMs: Long,
        workdir: String?,
        extraEnv: List<String>,
        stdin: String?,
        onLine: ((String) -> Unit)? = null,
    ): Result {
        val pb = ProcessBuilder(argv)
        pb.redirectErrorStream(false)

        // 容器内环境：显式覆盖宿主的路径类变量（见类注释第二条）
        val e = pb.environment()
        e["PATH"] = CONTAINER_PATH
        e["HOME"] = "/root"
        e["TMPDIR"] = "/tmp"
        e.remove("TMP")
        e.remove("TEMP")
        e.remove("ANDROID_DATA")
        e.remove("ANDROID_ROOT")
        e.remove("LD_PRELOAD")
        e.remove("LD_LIBRARY_PATH")
        // ★PYTHONHOME / PYTHONPATH：宿主 python 扩展的路径，容器里的 python3
        //   拿到它会去找**不属于自己**的标准库（issue #134 的第二根因）。
        //
        //   背景：`EngineConfig.buildEnv` 为扩展中心的 python 扩展设了
        //   `PYTHONHOME=<engineRoot>/extensions/python`（Termux 编译的 3.14，
        //   编译期 prefix 硬编码成 Termux 路径，必须显式指）。这个变量随引擎
        //   进程环境一路继承；容器里的 `/usr/bin/python3` 是**发行版自己的**
        //   3.12/3.13，读到它就去扩展目录找 `encodings`，找不到即：
        //       ModuleNotFoundError: No module named 'encodings'
        //       Fatal Python error: init_fs_encoding: failed to get the Python
        //       codec of the filesystem encoding
        //   于是**所有走 import 的标准库全废**（asyncio/json/ctypes/zipfile/
        //   shutil/tarfile/http…），而 `python3 -V` 仍然正常打印版本
        //   （-V 不加载 encodings —— 这也是这条最难被常规冒烟测试抓到的原因）。
        //
        //   后果：python3-minimal 的 postinst（内部 `python3 -m compileall`）
        //   只要一次 import 失败就以非 0 退出 → `dpkg --configure -a` 报
        //   post-installation script error → 整批包停在 iU，且**每轮都撞同一
        //   堵墙**，所以「多跑几轮就收敛」根本不会发生。
        //
        //   两条入口都要覆盖：本类走 `ProcessBuilder`（继承 App 进程环境），
        //   loader 走 `dsh_alpine.c` 的 `env_drop_host()`；漏任一条就漏一半场景。
        //
        //   ★按**值**判定，不是无条件 remove：第一版按名字一律摘，实测把用户
        //   在容器内自己 `export PYTHONHOME=/tmp/mine` 也吃掉了（内层 sh 拿到
        //   空值）—— 那是合法用法。真正要丢的那一份值必然以宿主前缀开头
        //   （`activeRoots` 返回的是宿主 File，即 `/data/user/0/…`）。
        listOf("PYTHONHOME", "PYTHONPATH").forEach { k ->
            e[k]?.let { v -> if (looksLikeAndroidHostPath(v)) e.remove(k) }
        }
        // ★DNS 免 root 桥接：容器内 musl 把 DNS 端口硬编码成 53，而 53 是特权
        //   端口（App uid 绑不上），所以由 loader 双向改写端口（见 dsh_alpine.c
        //   的 sendto/recvfrom 分支），端口号从这里读。
        //
        //   ★这段以前只在 LinuxEngineLauncher 里注入，于是「引擎自己」能联网，
        //   而所有走本执行器的路径（扩展安装 `apk add`、终端里 `wget`/`curl`、
        //   包管理器 `apk update`）通通解析失败，报的是
        //       WARNING: updating and opening http://mirrors.aliyun.com/...:
        //       temporary error (try again later)
        //   —— 看起来像镜像站挂了，实际是 DNS 包发到 53 无人监听。实测补上这
        //   一个变量后 `apk update` 立刻成功（26337 个包可达）。
        //
        //   extraEnv 里的同名值优先（调用方显式指定时以它为准）。
        //
        // v1.7.13：端口取不到时**当场重绑一次**。真机实测过「日志说代理在跑、
        // 15353 早已无人监听」的状态（见 LinuxDnsProxy.socketsAlive 的注释）：
        // 那种情况下 currentPort() 返回 0，旧代码就静默不注入变量，容器里解析
        // 全部失败，而报错只显示 temporary error —— 用户完全看不出是 DNS。
        // start() 幂等且失败代价是一次 bind 系统调用，比让整条链路哑掉便宜得多。
        val dnsPort = LinuxDnsProxy.currentPort().takeIf { it > 1023 }
            ?: runCatching { LinuxDnsProxy.start(ctx) }.getOrDefault(0).takeIf { it > 1023 }
        dnsPort?.let {
            e["DSH_DNS_PORT"] = it.toString()
        }
        extraEnv.forEach { kv ->
            val i = kv.indexOf('=')
            if (i > 0) e[kv.substring(0, i)] = kv.substring(i + 1)
        }
        // ★每次执行带一个唯一标记，超时清理时按它回收整棵进程树。
        //   Android 的 /proc/<pid>/task/<pid>/children 不存在（app uid 实测 ENOENT），
        //   而且 loader 会自我重执行、guest 再 fork 子进程，父进程死后子进程被 init
        //   收养（PPID=1），仅靠 destroy() 或父子链都杀不干净 —— 孤儿会继续占端口。
        //   标记经环境变量写进 /proc/<pid>/environ，子孙（不同 libc 都保留未知变量）
        //   都会继承；清理时扫描 /proc 按标记精确回收，不会误伤并发的其它容器。
        val execId = "dshx-" + android.os.Process.myPid() + "-" + execSeq.incrementAndGet()
        e["DSH_EXEC_ID"] = execId
        if (workdir != null) {
            // 宿主要能看到这个目录才能真正设 cwd：rootfs 内路径 → 宿主路径
            val hostDir = File(rootfs, workdir.trimStart('/'))
            if (hostDir.isDirectory) pb.directory(hostDir)
        }

        val proc = try {
            pb.start()
        } catch (ex: Exception) {
            return Result(-5, "", "failed to start container: ${ex.message}")
        }

        // ★ stdin 必须与 stdout/stderr 的读取**并发**，不能「先写完 stdin 再起读线程」。
        // 旧实现就是那个顺序：子进程只要在读完 stdin 之前产出超过管道缓冲（64KB）
        // 的输出，就会阻塞在 write，而我们阻塞在 write(stdin) —— 双方互等，永久死锁。
        // 更糟的是 Semaphore 许可被这条死锁的调用永久占住，之后所有容器操作都只能
        // 等满 8s 报「concurrency limit reached」，现场表现为「Linux 工作区整个失灵」。
        val tIn = if (stdin != null) {
            Thread {
                runCatching { proc.outputStream.use { it.write(stdin.toByteArray()) } }
            }.apply { isDaemon = true; start() }
        } else {
            runCatching { proc.outputStream.close() }
            null
        }

        val outSb = StringBuilder()
        val errSb = StringBuilder()
        val tOut = Thread {
            runCatching {
                proc.inputStream.bufferedReader().use { r ->
                    val buf = CharArray(8192)
                    while (true) {
                        val n = r.read(buf)
                        if (n < 0) break
                        synchronized(outSb) {
                            // 上限保护：容器内程序若刷屏（实测 apk 在失败重试时会
                            // 无限输出），无上限累积会 OOM（实测要 76MB 分配）。
                            // 只保留前 FINAL 字节，超出丢弃但继续读（不能停读，
                            // 否则管道写满会把子进程卡死）。
                            if (outSb.length < OUT_CAP) outSb.append(buf, 0, n)
                        }
                        // ★流式回调：装包/下载这类长任务要靠它给用户看进度。
                        //   回调异常必须吞掉 —— 界面侧一个小 bug 不该让整条
                        //   装包命令失败。
                        //
                        //   ⚠️ 必须传**原始块**，不能 trimEnd()。这里是一块可能
                        //   只含半行、也可能含多行的字节流，换行符就是行边界。
                        //   早先 trimEnd() 掉尾部换行，下游按 "\n" 切行的缓冲
                        //   永远等不到分隔符（实测 pending 一直涨、lines 恒为 0，
                        //   进度窗只有标题没有内容）。要展示时由调用方自己处理。
                        if (onLine != null) {
                            runCatching { onLine(String(buf, 0, n)) }
                        }
                    }
                }
            }
        }.apply { isDaemon = true; start() }
        val tErr = Thread {
            runCatching {
                proc.errorStream.bufferedReader().use { r ->
                    val buf = CharArray(8192)
                    while (true) {
                        val n = r.read(buf)
                        if (n < 0) break
                        synchronized(errSb) {
                            if (errSb.length < OUT_CAP) errSb.append(buf, 0, n)
                        }
                        // stderr 也走同一条回调：apk/dpkg 的失败原因全在 stderr，
                        // 只回 stdout 的话用户在进度窗里看不到任何报错线索。
                        // 同样不 trimEnd（见 stdout 那段的说明）。
                        if (onLine != null) {
                            runCatching { onLine(String(buf, 0, n)) }
                        }
                    }
                }
            }
        }.apply { isDaemon = true; start() }

        val finished = proc.waitFor(timeoutMs, TimeUnit.MILLISECONDS)
        if (!finished) {
            // 强杀整棵进程树：容器的 execve 会 fork 子进程（自我重执行 + guest 子进程），
            // 只 kill 父进程会留下孤儿抱住 PTY/端口（实测 proot 残留占端口导致
            // EADDRINUSE，下一轮直接失败）
            killTree(proc, execId)
            tIn?.join(500)
            tOut.join(1000)
            tErr.join(1000)
            return Result(-1, outSb.toString(), errSb.toString(), timedOut = true)
        }

        // 等输出线程收尾：进程退出后管道会 EOF，但线程可能尚未读完缓冲区
        tIn?.join(1000)
        tOut.join(2000)
        tErr.join(2000)
        return Result(proc.exitValue(), outSb.toString(), errSb.toString())
    }

    /**
     * 杀整棵进程树（先 TERM 后 KILL）。
     *
     * 不能依赖 /proc/<pid>/task/<pid>/children —— Android 上不存在该文件，旧实现
     * 所以永远只杀了直接子进程。这里改两条腿：
     *   1. 杀之前按 /proc/<pid>/stat 的 PPID 快照递归收子孙（父死前它们还挂在树上）；
     *   2. 额外按 DSH_EXEC_ID 扫描 /proc/<pid>/environ，回收已被 init 收养的孤儿。
     *   注意：Kotlin 的块注释可嵌套，注释里不能写带星号的 proc 路径，
     *   上面两行因此必须用 <pid> 而不是星号通配。
     * TERM 给 300ms 优雅退出，存活者 SIGKILL；返回前等一拍，确保端口已释放。
     */
    private fun killTree(proc: Process, execId: String) {
        val root = pidOf(proc)
        val victims = LinkedHashSet<Int>()
        if (root != null) {
            victims += root
            descendantsOf(root, victims)
        }
        victims += taggedProcesses(execId)
        victims.remove(android.os.Process.myPid())
        runCatching { proc.destroy() }
        for (p in victims) sendSignal(p, 15 /*SIGTERM*/)
        waitGone(victims, 300)
        val rest = LinkedHashSet<Int>()
        rest += victims.filter { isAlive(it) }
        rest += taggedProcesses(execId)
        rest.remove(android.os.Process.myPid())
        for (p in rest) if (isAlive(p)) sendSignal(p, 9 /*SIGKILL*/)
        runCatching { proc.destroyForcibly() }
        waitGone(rest, 300)
    }

    /** TERM/KILL 用：API 27 起有 sendSignal；旧系统退回 killProcess（SIGKILL）。 */
    private fun sendSignal(pid: Int, sig: Int) {
        if (pid <= 1 || pid == android.os.Process.myPid()) return
        if (android.os.Build.VERSION.SDK_INT >= 27) {
            runCatching { android.os.Process.sendSignal(pid, sig) }
        } else {
            runCatching { android.os.Process.killProcess(pid) }
        }
    }

    private fun waitGone(pids: Collection<Int>, ms: Long) {
        val end = System.currentTimeMillis() + ms
        while (System.currentTimeMillis() < end && pids.any { isAlive(it) }) {
            runCatching { Thread.sleep(20) }
        }
    }

    /** 进程还活着（僵尸算已死：它不会占端口/句柄） */
    private fun isAlive(pid: Int): Boolean {
        val st = runCatching { File("/proc/$pid/stat").readText() }.getOrNull() ?: return false
        val state = st.substringAfterLast(") ").trim().firstOrNull() ?: return false
        return state != 'Z' && state != 'X' && state != 'x'
    }

    /** 按 PPID 快照递归收集 pid 的全部子孙 */
    private fun descendantsOf(root: Int, out: MutableSet<Int>) {
        val children = HashMap<Int, MutableList<Int>>()
        val dirs = runCatching { File("/proc").listFiles() }.getOrNull() ?: return
        for (d in dirs) {
            val pid = d.name.toIntOrNull() ?: continue
            if (pid <= 1) continue
            val ppid = runCatching {
                File(d, "stat").readText().substringAfterLast(") ", "")
                    .trim().split(' ').getOrNull(1)?.toIntOrNull()
            }.getOrNull() ?: continue
            children.getOrPut(ppid) { ArrayList() }.add(pid)
        }
        val queue = ArrayDeque<Int>()
        queue.add(root)
        while (queue.isNotEmpty()) {
            for (c in children[queue.removeFirst()].orEmpty()) {
                if (out.add(c)) queue.add(c)
            }
        }
    }

    /** 扫描 /proc，返回环境里带 DSH_EXEC_ID=<execId> 的进程（本次执行的后代/孤儿） */
    private fun taggedProcesses(execId: String): List<Int> {
        val needle = "DSH_EXEC_ID=$execId"
        val dirs = runCatching { File("/proc").listFiles() }.getOrNull() ?: return emptyList()
        val hits = ArrayList<Int>()
        for (d in dirs) {
            val pid = d.name.toIntOrNull() ?: continue
            if (pid <= 1 || pid == android.os.Process.myPid()) continue
            val env = runCatching {
                File(d, "environ").readBytes().toString(Charsets.UTF_8)
            }.getOrNull() ?: continue
            if (env.split('\u0000').any { it == needle }) hits.add(pid)
        }
        return hits
    }

    private fun pidOf(proc: Process): Int? = runCatching {
        val f = Process::class.java.getDeclaredField("pid").apply { isAccessible = true }
        f.getInt(proc)
    }.getOrNull()

    // ==================== 就绪保障 ====================

    /**
     * 确保 ①rootfs 已部署 ②运行器已落地且是固定基址 ET_EXEC ③apk 配置就位。
     *
     * 每次调用都会做（都是廉价的文件判断，不是全量扫描）：
     * 真正的解包只发生一次（[LinuxEnvironmentManager.ensureDeployed] 幂等）。
     */
    fun ensureReady(option: LinuxRootfsCatalog.Option = env.activeOption()): Boolean {
        // ① 运行器
        val runner = EngineConfig.deployLinuxRunner(ctx)
        if (runner == null) {
            Log.e(TAG, "runner not in APK")
            return false
        }
        if (!EngineConfig.isFixedBaseLinuxRunner(runner)) {
            Log.e(TAG, "runner is not a fixed-base ET_EXEC — refusing to run (ASLR would break the BPF allowlist)")
            return false
        }

        // ② rootfs
        val st = env.ensureDeployed(option)
        if (st.state != LinuxEnvironmentManager.State.READY) {
            Log.e(TAG, "rootfs not ready: ${st.state} ${st.detail}")
            return false
        }

        // ③ 发行版配置（hosts + resolv.conf + 镜像源）：幂等，内容不一致才写。
        //    配置本身在 ensureDeployed 里写过；这里重复一次是为了覆盖
        //    「rootfs 早就部署好、但之后 resolv.conf 被别的程序覆盖」的情况。
        runCatching { env.writeDistroConfigPublic(option) }
            .onFailure { Log.w(TAG, "distro config failed: ${it.message}") }

        // ★基础包（bash / curl / ca-certificates）**不在这里装**。
        //
        // 它们是部署阶段的产物：ensureDeployed() 会在解包后同步装完并写
        // `.dsh-bootstrap` 标记。启动路径只做纯本地文件判断，一次联网都不做。
        //
        // 早先这里挂了个后台线程每次启动都调 ensureBootstrapPackages()，
        // 看似「幂等所以没代价」，实际代价是：一旦上次没装成（Ubuntu 侧
        // apt-key 失败 ⇒ 标记永不出现），每次冷启就重跑整套联网流程，
        // Ubuntu 因此要 63 秒、Alpine 只要 0.1 秒。
        // **启动路径上不许有任何可能联网的动作。**
        return true
    }

    companion object {
        private const val TAG = "LinuxRunner"

        /** killTree 按 DSH_EXEC_ID 环境标记回收孤儿；序号只需要进程内唯一。 */
        private val execSeq = java.util.concurrent.atomic.AtomicLong(0L)

        /** 换行符常量，避免字符串转义被改代码时误伤。 */
        private const val NL = "\n"

        /**
         * 输出累积上限（字符数，约 256K）。
         *
         * 容器内程序失败重试时可能无限刷屏 —— 实测 `apk update` 在 App 进程里
         * 遇到网络错误后持续重试，Java 侧累积到 76MB 直接 OOM。这里只保留前
         * [OUT_CAP] 字符，超出丢弃但**继续读**（不能停读，否则管道写满会把子进程
         * 卡死）。诊断信息都在开头，截断尾部无损失。
         */
        private const val OUT_CAP = 256 * 1024

        /**
         * 容器内 PATH。
         *
         * /eng/bin 必须在前（v1.7.8 复查）：门脚本（scr / dev / loop / notify…）
         * 装在 engineRoot/bin，EngineConfig.linuxContainerArgv 也已把 /eng 挂进
         * 执行器容器。此前这里只有发行版目录，于是 `dev linux exec "scr dump"`
         * 报 127 not found —— 而同一个命令由引擎自己跑却正常（引擎的 PATH 首位
         * 就是 /eng/bin），两边表现不一致极难定位。
         *
         * chroot 模式下 /eng 尚未挂载，该目录在 PATH 里不存在会被静默跳过，
         * 不影响其它命令解析。
         */
        private const val CONTAINER_PATH =
            "/eng/linux-bin:/opt/node/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games"

        /**
         * 这个环境变量的值是不是**宿主的** Android 路径。
         *
         * 与 `dsh_alpine.c` 的 `looks_like_host_path()` 同源（两边都要有，因为它们
         * 覆盖两条独立的容器入口：本类走 `ProcessBuilder` 继承 App 进程环境，
         * loader 走引擎/终端的 exec）。
         *
         * 用途：决定 `PYTHONHOME` / `PYTHONPATH` 要不要从容器环境里摘掉。
         * **只看值、不看名字**：宿主那份必然以 `/data/`、`/system/` 等前缀开头；
         * 用户在容器内自己 `export PYTHONHOME=/tmp/mine` 时值是别的形状，
         * 不该被误伤（第一版按名字无条件 remove 就踩了这个坑，实测内层 sh
         * 拿到空值）。
         */
        private fun looksLikeAndroidHostPath(v: String?): Boolean {
            if (v.isNullOrEmpty()) return false
            val pfx = listOf(
                "/data/", "/system/", "/system_ext/", "/product/", "/odm/",
                "/vendor/", "/apex/", "/storage/emulated/", "/mnt/",
            )
            return pfx.any { v.startsWith(it) }
        }

        private val SEM = Semaphore(3)

        /**
         * 等容器许可的上限。见 [exec] 里的说明：死亡许可会永久占位，
         * 等满 timeoutMs（60s）只会把启动拖成 60 秒。
         */
        private const val SEM_WAIT_MAX_MS = 8_000L

        @Volatile
        private var instance: LinuxContainerRunner? = null

        fun get(ctx: Context): LinuxContainerRunner =
            instance ?: synchronized(this) {
                instance ?: LinuxContainerRunner(ctx.applicationContext).also { instance = it }
            }
    }
}
