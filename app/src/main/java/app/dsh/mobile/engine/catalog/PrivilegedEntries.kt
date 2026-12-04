package app.dsh.mobile.engine.catalog

import app.dsh.mobile.engine.EndpointCatalog

/**
 * 桥端点目录的数据段：需要特权通道的端点：Shizuku(shell) / 系统级(root) / Linux 容器 / 任务化执行 / 扩展与诊断。
 *
 * 纯数据，无逻辑。新增端点只在对应分组里登记一次；
 * 一致性由 EndpointCatalog.verifyAgainst() 在启动时兜底，
 * 等价性由 EndpointCatalogGoldenTest 逐字段锁住。
 */
internal val privilegedGroups: List<Triple<String, String, List<EndpointCatalog.Entry>>> = listOf(
        Triple(
            "Shizuku（shell）", "ADB shell 身份（uid 2000）—— 不需要 root，但能力有边界", listOf(
                e(
                    "shz", "GET|POST", "/dev/shz", "Shizuku / ADB shell 通道：状态查询与命令执行",
                    cap = "shizuku",
                    perm = "Shizuku 服务在运行 + 本应用已授权",
                    params = "op=status|exec；exec 需 cmd=<命令>，可选 timeout_ms（1000~120000，默认 10000）",
                    body = "{\"op\":\"exec\",\"cmd\":\"pm list packages | wc -l\"}",
                    examples = listOf(
                        "shz status",
                        "shz exec \"settings get secure android_id\"",
                        "shz uidump",
                        "shz appdocs com.android.providers.telephony db mmssms.db",
                    ),
                    limits = "① **是 HTTP 端点，不是门脚本直连**：Shizuku 是 App 进程持有的 binder，" +
                        "引擎子进程拿不到，只能经桥中转 —— 这是它与 root 门脚本最本质的区别。" +
                        "\n② 身份是 uid 2000 / u:r:shell:s0。能：读别的 App 的 databases 与 shared_prefs、" +
                        "sqlite3 查询、uiautomator dump、input 事件、pm/am/cmd、settings put、" +
                        "读 /data/misc/bluetooth、kill 进程。不能：iptables（需 root）、写 SELinux 策略、" +
                        "读属主为具体 uid 且非 world-readable 的文件。" +
                        "\n③ 不需要 confirm：shell 权限本身有边界，破坏面远小于 uid 0，" +
                        "再加 dry-run 只会让每次调用多一轮往返。" +
                        "\n④ 超时硬性（默认 10s）：Shizuku binder 卡住不会自己回来，" +
                        "实测会把桥请求线程一起挂住。" +
                        "\n⑤ 与 cap.root 独立授权：有 root 的用户也可能选 Shizuku（不想让引擎以 uid 0 常驻）。" +
                        "\n⚠️ 陷阱：`su 2000 -c cmd` **不等于** shell —— uid 切到 2000 但 SELinux 域仍是 " +
                        "u:r:su:s0，权限看起来大得多。验证 shell 边界必须用真实 adb shell。",
                ),
            )
        ),
        Triple(
            "系统级（root）", "进程 / 文件 / 属性 / 服务 / 包 —— 需要 ROOT 模式", listOf(
                e(
                    "root", "CLI", "gates/root", "系统级操作门脚本（不是 HTTP 端点，直接命令行调用）",
                    cap = "root",
                    perm = "必须 ROOT 权限模式（引擎以 uid 0 / u:r:ksu:s0 运行）",
                    params = "info | ps | kill | cat | ls | rm | undo | cp | mv | chmod | chown | " +
                        "prop | svc | pm | settings | net | mount | journal | uidump | appdata | content | appops | " +
                        "binder | sendevent | exec | help",
                    examples = listOf(
                        "root info",
                        "root ps QQ",
                        "root settings get secure android_id",
                        "root prop get ro.product.model",
                        "root net iptables",
                        "root journal 200 filter=AndroidRuntime",
                        "root uidump",
                        "root appdata com.tencent.mm db EnMicroMsg.db",
                        "root content query content://settings/system projection=name:value",
                        "root appops get com.tencent.mm",
                        "root binder list filter=clipboard",
                        "root binder call clipboard 1 confirm=1",
                        "root sendevent /dev/input/event0 1 116 1",
                    ),
                    limits = "① 不是桥端点：和 hid 同源，由门脚本在引擎进程（root）里直接执行，不经 App 进程的 su。" +
                        "\n② 危险操作默认 dry-run：rm / exec / prop set / pm uninstall 必须显式 confirm=1。" +
                        "\n③ rm 不是真删除：移到 /data/local/tmp/dsh-root-trash/<batch>/，root undo <batch> 可恢复。" +
                        "\n④ kill 拒绝 init(1) / zygote / system_server / surfaceflinger / servicemanager / logd / vold / netd，以及自己。" +
                        "\n⑤ 绝不改 SELinux 策略（不碰 setenforce / supolicy）：改了整机失去保护，且大概率开机失败。" +
                        "\n⑥ 全部输出是单行 JSON，方便直接解析。" +
                        "\n⑦ content / appops 写操作默认 dry-run：insert/update/delete 与 appops set/reset 都要 confirm=1。" +
                        "\n⑧ content 与 appdata 共用同一档隐私开关（cap.appdata）；appops 受 cap.root 约束。" +
                        "\n⑨ content 没有 --limit（命令本身不支持），要少取行只能靠 where 收窄或 sort 定序后自己截断。" +
                        "\n⑩ appops set 是**以系统身份替别的 App 授权**，用户不会收到任何提示 —— 只在明确需要时用。" +
                        "\n⑦ uidump 走 uiautomator，是无障碍之外的第二条读屏通道（WebView/Flutter/游戏/自绘界面" +
                        "常无无障碍节点）。开销 300~900ms，是兜底不是默认；scr dump 在无障碍树为空时已自动回落，" +
                        "只有要原始 XML 才直接调。" +
                        "\n⑧ appdata 要**另一个独立开关** cap.appdata：root 打开了也不等于允许读 —— 那是隐私边界不是控制权。" +
                        "只读：SELECT/WITH 之外全部拒绝，二进制文件拒绝返回，路径遍历与非法包名拒绝；" +
                        "不给 SQL 时只回表名/行数/列名，不泄数据。每次成功读取都会发用户可见通知。",
                ),
            )
        ),
        Triple(
            "Linux 容器", "手机里那个完整 Linux —— 状态、发行版、执行命令", listOf(
                e(
                    "linux/status", "GET", "/dev/linux/status",
                    "容器总览：当前发行版/是否部署/引擎模式/磁盘/已装包数",
                    cap = "linux",
                    limits = "① 整组 Linux 能力受一个开关（cap.linux），默认关闭 —— " +
                        "因为同组里的 exec 等价于给一个容器内 shell。\n" +
                        "② `deployed=false` 表示 rootfs 还没解包，此时 exec 会返回 409。\n" +
                        "③ `engine_mode=native` 说明现在引擎跑在原生侧，容器只是躺着没被使用。",
                    examples = listOf("dev linux/status"),
                ),
                e(
                    "linux/distros", "GET", "/dev/linux/distros",
                    "全部可选容器（含 flavor）：体积、是否已部署、是否激活",
                    cap = "linux",
                    limits = "① 同一 family 的多条**共享一个 rootfs 目录**（见 shared_rootfs 字段），" +
                        "切换 flavor 只改下次启动装哪些额外包，不复制文件。\n" +
                        "② 已装的额外包**不会**因为切回 BASE 而被删掉。\n" +
                        "③ extracted_bytes 是解压后占用，拿它跟 free_bytes 比再决定要不要装。",
                    examples = listOf("dev linux/distros"),
                ),
                e(
                    "linux/switch", "POST", "/dev/linux/switch",
                    "切换激活的容器形态",
                    cap = "linux",
                    params = "family=<必填，如 alpine|alpine323|ubuntu>；flavor=<可选，base|dev|gui>",
                    body = "{\"family\":\"alpine\",\"flavor\":\"gui\"}",
                    limits = "① 只改选择，**不动任何文件** —— 已部署的别的发行版仍在磁盘上。\n" +
                        "② 切完要重启引擎才生效。\n" +
                        "③ 目标未部署时会先做磁盘检查，不够返回 507。",
                    examples = listOf(
                        "dev linux/switch family=alpine flavor=gui",
                        "dev linux/switch family=alpine323",
                    ),
                ),
                e(
                    "linux/deploy", "POST", "/dev/linux/deploy",
                    "部署/重新部署当前容器",
                    cap = "linux",
                    params = "force=false（默认）。force=true 会**删掉整个 rootfs 重装**",
                    body = "{\"force\":false}",
                    limits = "① 已部署且 force=false 时直接返回 already_deployed，不做任何事。\n" +
                        "② force=true 会 purge 用户装过的所有包 —— 只在容器彻底坏掉时用。\n" +
                        "③ 首次部署 Alpine 约 1~3 秒（本地资产）；Ubuntu/3.23 要联网下载，30 秒量级。",
                    examples = listOf("dev linux/deploy", "dev linux/deploy force=true"),
                ),
                e(
                    "linux/exec", "POST", "/dev/linux/exec",
                    "在容器里跑一条命令，返回 stdout/stderr/exit_code",
                    cap = "linux",
                    params = "cmd=<必填>；timeout_ms=<可选，默认 30000，上限 120000>",
                    body = "{\"cmd\":\"uname -m && cat /etc/alpine-release\"}",
                    limits = "① **不是 pty**：read/vi 这类要交互的命令会立刻拿到 EOF。\n" +
                        "② 容器里拿不到 DSH_BRIDGE_TOKEN，所以**不能在容器里再调 bridge 端点**。\n" +
                        "③ 硬超时 120 秒；长任务用 `nohup ... &` 起后台再轮询，别阻塞等。\n" +
                        "④ stdout 与 stderr 分开返回，不合并 —— 便于区分「没输出」与「报错了」。",
                    examples = listOf(
                        "dev linux/exec cmd='uname -m'",
                        "dev linux/exec cmd='apk add --no-progress curl' timeout_ms=60000",
                    ),
                ),
            )
        ),
        Triple(
            "任务化执行", "把编译这类长活离机跑：提交 → 轮询 → 取产物", listOf(
                e(
                    "jobs/submit", "POST", "/dev/jobs",
                    "提交一个容器内任务，立即返回 jobId；执行在后台，最多 2 个并发",
                    cap = "linux",
                    body = "{\"cmd\":\"make -j2\",\"workdir\":\"/ws\",\"timeout_ms\":600000,\"label\":\"build\"}",
                    limits = "① 整组受 cap.linux 门控，与 /dev/linux/exec 同一个开关。\n" +
                        "② 返回 **202** 不是 200 —— 意思是「已受理」，不是「已完成」。\n" +
                        "③ 同时最多 2 个任务在跑（WORKERS=2），超出的排队等；队列里的状态是 queued。\n" +
                        "④ 单任务硬超时默认 5 分钟、上限 20 分钟，到点标记 state=timeout。\n" +
                        "⑤ 容器没部署时直接 409，先调 /dev/linux/deploy。",
                    examples = listOf(
                        "dev api POST /dev/jobs '{\"cmd\":\"make -j2\",\"label\":\"build\"}'",
                    ),
                ),
                e(
                    "jobs/list", "GET", "/dev/jobs",
                    "最近的任务（默认 20 条，含 state / exit_code / 耗时 / 输出字节数）",
                    cap = "linux",
                    limits = "① 按 jobId 倒序（jobId 前缀是时间戳），新的在前。\n" +
                        "② 只保留最近 50 个任务目录，多余的按开始时间删最老的**已终态**任务。\n" +
                        "③ state 取值：queued / running / success / failed / timeout / cancelled / error。\n" +
                        "④ `error` 是任务体自身抛异常（不是命令退出码非零），message 在 error 字段。",
                    examples = listOf("dev jobs", "dev api GET '/dev/jobs?limit=5'"),
                ),
                e(
                    "jobs/get", "GET", "/dev/jobs/get",
                    "单个任务的详情（必须带 id）",
                    cap = "linux",
                    limits = "① id 必填，缺了返 400；不存在的 id 返 404。\n" +
                        "② 详情里没有日志正文 —— 日志走 /dev/jobs/log，避免每次轮询搬几百 KB。",
                    examples = listOf("dev api GET '/dev/jobs/get?id=job-20261114-...'"),
                ),
                e(
                    "jobs/log", "GET", "/dev/jobs/log",
                    "读任务日志尾部（默认 stdout 最后 200 行）",
                    cap = "linux",
                    limits = "① 默认读 stdout，`stream=stderr` 读错误流。\n" +
                        "② 只读尾部，最多往回扫 512 KB；`lines` 夹在 1..2000。\n" +
                        "③ 单条日志文件上限 8 MiB，超了截断并追加 `[truncated: ...]` 标记 —— " +
                        "一条 `yes` 不该有写满磁盘的权力。\n" +
                        "④ 任务还没产生输出时返回空字符串，不是 404。",
                    examples = listOf(
                        "dev api GET '/dev/jobs/log?id=job-...&lines=50'",
                        "dev api GET '/dev/jobs/log?id=job-...&stream=stderr'",
                    ),
                ),
                e(
                    "jobs/cancel", "POST", "/dev/jobs/cancel",
                    "请求取消任务（协作式：当前命令返回后标记 cancelled）",
                    cap = "linux",
                    limits = "① **不承诺立刻终止**：置标志位，命令返回后才标终态。\n" +
                        "② 已终态的任务返 409，并带上真实 state（不要在 UI 里假装成功）。\n" +
                        "③ 取消后即使命令成功了，state 也是 cancelled —— 谁下的令谁负责。",
                    examples = listOf("dev api POST /dev/jobs/cancel '{\"id\":\"job-...\"}'"),
                ),
                e(
                    "jobs/artifact", "GET", "/dev/jobs/artifact",
                    "取任务产物（编译出的二进制等），返回 base64 + sha256",
                    cap = "linux",
                    limits = "① path 相对任务目录；`..` 穿出目录会被拒（规范比对，不是字符串找 `..`）。\n" +
                        "② 单文件上限 **8 MiB** —— bridge 响应只能是字符串，base64 会膨胀 33%。" +
                        "更大的产物走 /dev/open-file 或 peersync。\n" +
                        "③ 必须用返回的 sha256 校验：JSON 里塞 base64 一旦被中间层改动，" +
                        "拿到手的二进制会静默损坏。",
                    examples = listOf(
                        "dev api GET '/dev/jobs/artifact?id=job-...&path=out/app'",
                    ),
                ),
            )
        ),
        Triple(
            "扩展与诊断", "环境自检", listOf(
                e(
                    "ext/list", "GET", "/ext/list", "已安装的扩展（android-buildtools / rust / vim 等）",
                    limits = "① 只列环境扩展（android-buildtools / rust / vim 这类），不含插件 —— 插件看 plugin_list。\n② 列表来自已落盘的扩展目录，正在安装中的项可能还没出现。\n③ 每项都带 mode（native / linux）与 available。两种模式的状态**来自不同数据源**（Termux marker 文件 / 容器包数据库），所以看到 red 不等于设备上没有 —— 先读 mode 再下结论。\n④ available=false 时看 note 给的原因（该发行版仓库里没有这些包，或条目只在 Linux 模式可用）；rootOnly=true 表示能装但没 root 用不了。",
                ),
                e(
                    "plugin/list", "GET", "/plugin/list", "已安装的插件",
                    limits = "① 只列已安装插件，不含插件市场里可装但未装的项（那是 /market/catalog.json）。\n② 插件启停状态要看对应 profile 的配置，不只看这里。",
                ),
                e(
                    "diag", "GET", "/diag", "桥自诊断：端口 / token / 无障碍 / 各能力开关",
                    limits = "① 这是排查用的总览：端口 / token 状态 / 数据目录 / 运行时信息。\n② token 字段只报**是否已生成**，绝不返回明文 —— 不要试图从这里拿 token。\n③ 引擎没起来时它仍能返回（桥在 App 进程），所以「diag 通」不等于「引擎就绪」。",
                ),
            )
        ),
)
