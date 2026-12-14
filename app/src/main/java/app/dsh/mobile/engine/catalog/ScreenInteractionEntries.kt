package app.dsh.mobile.engine.catalog

import app.dsh.mobile.engine.EndpointCatalog

/**
 * 桥端点目录的数据段：屏幕与交互 / 任务记忆 / 权限自助。
 *
 * 纯数据，无逻辑。新增端点只在对应分组里登记一次；
 * 一致性由 EndpointCatalog.verifyAgainst() 在启动时兜底，
 * 等价性由 EndpointCatalogGoldenTest 逐字段锁住。
 */
internal val screenInteractionGroups: List<Triple<String, String, List<EndpointCatalog.Entry>>> = listOf(
        Triple(
            "屏幕与交互", "读屏、点按、弹窗、录屏", listOf(
                e(
                    "screenshot", "GET", "/screenshot", "截一张屏（PNG）——MCP 里会作为图片直接进对话",
                    perm = "需要无障碍服务在运行，且服务具备 canTakeScreenshot（开关一次服务即可授予）",
                    params = "max=<最长边像素，256..4096，默认原图>；save=1（保存到 files/screens 只回路径，自动清理到最近 12 张）",
                    examples = listOf(
                        "scr shot",
                        "dev api GET /screenshot?max=1024",
                        "dev api GET /screenshot?save=1",
                    ),
                    limits = "① 走 AccessibilityService.takeScreenshot，**不弹系统授权框**；代价是 API 30+ 才支持。" +
                        "\n② 默认返回 base64（一屏 PNG ≈ 100~200KB）——当文本读极浪费上下文。" +
                        "要看画面请用 MCP 的 screenshot 工具（image 块直接进对话），要落盘留证加 save=1。" +
                        "\n③ 读屏被敏感视图策略挡住时，截出来的是遮挡后的画面，不是黑屏 —— 这是系统行为。" +
                        "\n④ 悬浮窗（包括本应用自己的）会被一起截进去。" +
                        "\n⑤ 失败最常见的原因是服务缺少截图能力：到系统设置里把无障碍服务关掉再打开即可。",
                ),
                e(
                    "windows", "GET", "/dev/windows", "枚举当前所有可交互窗口（包名/类型/层级/bounds）",
                    cap = "status",
                    perm = "需要无障碍服务在运行",
                    params = "无参数（一次快照）",
                    limits = "① 只回答「有哪些窗口、谁在前台、各自多大」，不含窗口里的文本 —— " +
                        "要文本用 scr dump（无障碍树）或 root uidump（uiautomator，更完整但慢 300~900ms）。" +
                        "\n② 窗口本身没有包名，包名取自它的根节点；系统窗口（状态栏/导航栏）根节点常为 null，" +
                        "此时 pkg 是空串且 root_available=false，**不要**因此判定「读不到窗口」。" +
                        "\n③ 依赖 FLAG_RETRIEVE_INTERACTIVE_WINDOWS；没有它 getWindows() 只返回当前活动窗口。" +
                        "\n④ type 取值：application / input_method / system / accessibility_overlay / split_screen_divider。" +
                        "\n⑤ 耗时 1~5ms（无障碍内存态），可以放心高频调用。",
                ),
                e(
                    "node", "POST", "/dev/node", "节点语义动作：长按 / 展开折叠 / 关闭 / 反向读文本 / 方向滚动",
                    cap = "control",
                    params = "op=click|long_click|expand|collapse|dismiss|read|scroll|html_next|html_prev|select|clear_selection|input|back；" +
                        "除 scroll/back/clear_selection 外都要 text=<节点文字>，可选 by_desc=true 改按 contentDescription 找；" +
                        "scroll 用 direction=up|down|left|right 与 times（默认 1，上限 50）；" +
                        "**expect_pkg=<包名>** 传了就硬校验当前前台包，不符直接 409 不派发",
                    body = "{\"op\":\"click\",\"text\":\"蓝牙\",\"expect_pkg\":\"com.android.settings\"}",
                    examples = listOf(
                        "dev api POST /dev/node '{\"op\":\"long_click\",\"text\":\"聊天记录\"}'",
                        "dev api POST /dev/node '{\"op\":\"scroll\",\"direction\":\"down\",\"times\":3}'",
                        "dev api POST /dev/node '{\"op\":\"click\",\"text\":\"蓝牙\",\"expect_pkg\":\"com.android.settings\"}'",
                    ),
                    limits = "① 动作由**节点自己执行**，不算坐标 —— 不受悬浮层遮挡、触摸抖动、命中偏移影响。" +
                        "\n② read 是「选中 → ACTION_COPY → 读剪贴板」，专门解决 WebView / 自绘输入框 " +
                        "getText() 返回空串的问题。**密码框会被系统拦住拿不到明文**，这是预期行为，返回 ok=false。" +
                        "\n③ read 会临时改动剪贴板，成功读到后会自动还原原内容。" +
                        "\n④ performAction 返回 true 只代表系统接受了请求，不代表界面真变了 —— 需要确定性时用 /dev/verify 复核。" +
                        "\n⑤ scroll 用 API 23 的方向 action，比 SCROLL_FORWARD 精确；但节点不支持该方向时返回 scrolled=0。" +
                        "\n⑥ html_next / html_prev 按 HTML 元素粒度跳（element=LINK|CONTROL|BUTTON|LIST|TABLE|SECTION），" +
                        "是 WebView 里唯一能区分「这是链接、那是按钮」的通道 —— 扁平文本树里没有这个结构信息。" +
                        "\n⑦ select / clear_selection 改的是无障碍选中态，不是视觉高亮；某些列表的批量操作按钮" +
                        "要「有选中项」才生效，只能靠它建立。clear_selection 不需要 text。" +
                        "\n⑧ ★ 想操作**虚拟屏**上的控件必须传 display_id（值取 /dev/vscreen 的 display_id 或 /dev/windows 每项的 display_id）：虚拟屏的窗口不是 rootInActiveWindow（焦点在物理屏），不传这个参数时节点动作只在物理屏上找，会一律 not found。" +
                        "节点动作只看得到窗口树；虚拟屏若没有活动的无障碍窗口（getRoot() 返回 null），只能用 vscreen 的 tap 坐标操作。" +
                        "\n⑨ ★ **点击是动作的起点，屏幕状态却是上一轮留下的** —— 在旧快照上照着坐标/文字继续点，会点到上一个动作把屏幕切走之后的界面（实测：点「轨迹」切到 QQ，下一次仍按旧快照找「时长」，结果点开了 QQ 聊天）。" +
                        "要防这个，把快照里记下的 pkg 作为 expect_pkg 传进来：不符时**直接 409 不派发**（reason:\"foreground-changed\"），而不是等你 verify 超时。" +
                        "\n⑩ 不给 expect_pkg 时，动作会与「上次动作时的前台包」比对；不一致就在响应里带 foregroundChanged:true + reason:\"foreground-changed\"（**不拒绝**，跨 App 连续操作是正常需求）。" +
                        "这个信号只说明「前台换了」，不说明是谁换的 —— 你上一步自己的操作、用户、第三方都可能。" +
                        "\n⑪ click 的响应带 hit:{pkg,text,role,bounds}，是**动作前**命中的节点快照。动作成功但结果不对时先看它：" +
                        "点到了别的包/别的控件，问题在定位而不是在动作。密码节点的 text 一律是 [PASSWORD]。",
                ),
                e(
                    "dialog", "POST", "/dev/dialog", "弹窗检测：几何判据找出系统弹窗与安全按钮",
                    cap = "control",
                    params = "auto=true|false（是否自动点安全按钮，默认 false）\n" +
                        "includeDanger=true|false（是否把危险按钮也算进来，默认 true）\n" +
                        "注意：没有 op 字段。",
                    body = "{\"auto\":false}",
                    examples = listOf("dev dialog", "dev dialog auto=true"),
                    limits = "判据是几何的：系统弹窗按钮在底部同一水平线成对出现；页面卡片按钮是孤立单点。" +
                        "实测设置页 max_buttons_in_row=1（不误判）、录屏授权弹窗=2（正确命中）。",
                ),
                e(
                    "verify", "POST", "/dev/verify", "校验某个动作是否真的生效（前后屏幕对比）",
                    cap = "control",
                    params = "expect=<必填，要查找的文字>  gone=true|false（true=断言消失，false=断言出现）\n" +
                        "timeout_ms=<默认 4000，范围 200..30000>\n" +
                        "expect_pkg=<可选，你认为现在应该在前台的包名>",
                    body = "{\"expect\":\"确定\",\"gone\":true}",
                    examples = listOf(
                        "dev api POST /dev/verify '{\"expect\":\"保存成功\",\"gone\":false}'",
                        "dev api POST /dev/verify '{\"expect\":\"已开启\",\"expect_pkg\":\"com.android.settings\"}'",
                    ),
                    limits = "expect 必填（空则 400 expect required）。没有 text 字段。" +
                        "\n★ 失败时必看 reason，它区分两种完全不同的下一步：" +
                        "\n  · reason=\"text-not-found\" —— 全程停在同一个前台应用，expect 就是没出现。" +
                        "这一步没生效，换定位方式重试是对的。" +
                        "\n  · reason=\"foreground-changed\" —— 等待期前台应用换了（foreground_history 给出变化序列）。" +
                        "此时「没找到 expect」是当然的，它不在这一页上；**别再顺着旧快照点**，先 dump 找当前位置。" +
                        "\n  · reason=\"wrong-screen\" —— 你传的 expect_pkg 一开始就不符，立刻返回不浪费 timeout。" +
                        "\n背景：实测过一次「点轨迹切到 QQ，下一次仍按旧快照找时长，结果点开 QQ 聊天」——" +
                        "没等到和交流对象换了是两件事，混成一个 timeout 就只能瞎猜。" +
                        "\n反过来说：`reason:\"foreground-changed\"` 只说明前台变了，不说明是谁改的（你上一步、用户、第三方都可能）。",
                ),
                e(
                    "record-status", "GET", "/dev/record", "录屏状态：授权拿到没 / 是否正在录 / 已录多久",
                    examples = listOf("dev record-status", "dev api GET /dev/record"),
                    limits = "只读。要开始录必须走 dev record op=request，且用户在系统弹窗点「整个屏幕」。",
                ),
                e(
                    "record", "POST", "/dev/record", "屏幕录制",
                    perm = "每次开始必须用户在系统弹窗点「整个屏幕」，无法静默",
                    params = "op=request|start|stop|status（默认 status）",
                    body = "{\"op\":\"status\"}",
                    examples = listOf("dev record op=status"),
                    limits = "选「单个应用」会拿到 data=false（等于取消），必须选「整个屏幕」",
                ),
                e(
                    "hid-status", "GET", "/dev/hid", "虚拟 HID 设备状态：创建了没 / 什么类型",
                    cap = "hid", perm = "root（/dev/uhid 权限位 crw-rw---- uhid uhid）",
                    examples = listOf("dev hid-status", "dev api GET /dev/hid"),
                    limits = "只读。不创建任何设备。",
                ),
                e(
                    "hid", "POST", "/dev/hid", "虚拟 HID 设备：注册真实外设键盘/鼠标/媒体键并注入按键",
                    cap = "hid", perm = "root",
                    params = "op=status|create|key|tap|text|mouse|destroy（默认 status）\n" +
                        "  create → kind=keyboard|consumer|mouse（默认 keyboard）、name=<可选设备名>\n" +
                        "  tap    → code=<HID usage 十进制>，按下后自动抬起\n" +
                        "  key    → code=<usage> 或 keys=[..]；**只按下不抬起**，须再发 code=0\n" +
                        "  text   → text=<仅 US 布局可打印 ASCII>\n" +
                        "  mouse  → dx= dy= wheel= button=0|1|2（需先 create kind=mouse）",
                    body = "{\"op\":\"create\",\"kind\":\"keyboard\"}",
                    examples = listOf(
                        "dev hid op=create kind=consumer",
                        "dev hid op=tap code=233   （Consumer 页 0xE9 = 音量+，实测 60 → 70）",
                        "dev hid op=tap code=128 kind=keyboard  （Keyboard 页 0x80 = KEY_VOLUMEUP）",
                        "dev hid op=destroy",
                    ),
                    limits = "① 必须 root：shell（即使组里有 3011(uhid)）也被 SELinux 拒。\n" +
                        "② 与「模拟点击」的本质区别：系统当它是外接硬件（Classes: KEYBOARD | EXTERNAL），没有注入标记，部分风控 App 无法区分。\n" +
                        "③ ★ 两个页的 usage 号不通用（真机实测 2026-11-02）：Consumer 页音量+ = 233(0xE9)、音量- = 234(0xEA)、静音 = 226(0xE2)；Keyboard 页 128(0x80) = KEY_VOLUMEUP、129 = KEY_VOLUMEDOWN、127(0x7F) = KEY_MUTE（不是音量小）。在 Consumer 页发 0x80 无任何反应。\n" +
                        "④ ★ 屏幕必须 Awake：Dozing 下事件能到内核（getevent 抓得到）但 InputDispatcher 不派发给窗口，表现为「全部成功但没反应」。先 input keyevent KEYCODE_WAKEUP。\n" +
                        "⑤ text 只支持 US 布局 ASCII，中文必须走无障碍 ACTION_SET_TEXT。\n" +
                        "⑥ 创建返回成功 ≠ 设备已注册：必须回读 dumpsys input 确认设备名出现。\n" +
                        "⑦ 建议优先用门脚本 `hid`（root 直连 /dev/uhid）：本端点要经 su 在 App 进程里等授权，无 UI 时会挂住（实测 curl 60s 超时）。",
                ),
                e(
                    "vscreen-status", "GET", "/dev/vscreen", "虚拟屏状态：建没建 / 多大 / 已取多少帧",
                    cap = "vscreen", perm = "root",
                    examples = listOf("dev vscreen-status", "dev api GET /dev/vscreen"),
                    limits = "只读，不建屏。active=false 表示当前没有虚拟屏在跑。\n" +
                        "frame_seq 是累计帧计数 —— 它一直不涨说明那块屏上没有任何东西在重绘。",
                ),
                e(
                    "report", "GET", "/dev/report", "问题反馈通道状态：能不能发 / 服务端通不通 / 无障碍就绪没",
                    examples = listOf("report status", "dev api GET /dev/report"),
                    limits = "disabled=true 表示用户在「关于」页永久关闭了问题反馈，此时任何上报都会被拒。\n" +
                        "server_reachable=false 不代表永远发不了，可能只是此刻没网。\n" +
                        "accessibility_ready=false 时无法弹同意窗口 —— 按失败关闭处理，不许降级成「不弹窗直接发」。",
                ),
                e(
                    "report/send", "POST", "/dev/report",
                    "AI 主动上报问题（会弹 30 秒同意窗口，用户点了同意才真的发出去）",
                    params = "action=preview|send, title=标题, body=正文, files=[路径]",
                    body = "{\"action\":\"send\",\"title\":\"修了 X\",\"files\":[\"/data/.../fix.patch\"]}",
                    examples = listOf("report preview -t 标题 -a a.patch", "report fixed -a fix.patch -t 修了 X"),
                    limits = "① action=preview 只算不发，先看再决定。\n" +
                        "② 顺序固定：体积检查 → 无障碍 → 用户同意 → 换一次性 token → 上传；任何一步拿不到就失败关闭。\n" +
                        "③ 附件仅 txt/log/md/json/jsonl/patch/diff/zip，单次 ≤2 MiB；服务端二次审查，命中密钥/身份证/银行卡会 422 并给行号。\n" +
                        "④ 用户拒绝或 30 秒超时 → 403 CONSENT_DENIED，什么都没发出去，也不占配额。",
                ),
                e(
                    "vscreen", "POST", "/dev/vscreen",
                    "虚拟屏：给 AI 开一块**不显示在物理屏上**的第二块屏，把 App 启过去操作",
                    cap = "vscreen", perm = "root（createVirtualDisplay 的 TRUSTED flag 要签名级 ADD_TRUSTED_DISPLAY）",
                    params = "op=start|status|stop|shot|launch|tap|swipe|key|type|journal\n" +
                        "  start  → 建屏（默认 720x1280，随物理屏方向）\n" +
                        "  launch → pkg=<包名 或 包名/类名>，把 App 启到虚拟屏\n" +
                        "  shot   → 截当前帧，返回 path 与 frame_seq\n" +
                        "  tap    → x= y= [frame_seq=]（虚拟屏坐标，不是物理屏）\n" +
                        "  swipe  → x1= y1= x2= y2= [ms=] [frame_seq=]\n" +
                        "  key    → code=<Android KeyEvent keycode，如 3=HOME、4=BACK>\n" +
                        "  type   → text=<ASCII>（中文要用 key/无障碍）\n" +
                        "  stop   → 销毁屏（不调用的话核心进程会一直留着）",
                    body = "{\"op\":\"launch\",\"pkg\":\"com.android.settings/.Settings\"}",
                    examples = listOf(
                        "dev vscreen op=start",
                        "dev vscreen op=launch pkg=com.android.settings/.Settings",
                        "dev vscreen op=shot            （拿 frame_seq）",
                        "dev vscreen op=tap x=360 y=640 frame_seq=<shot 返回的那个>",
                        "dev vscreen op=stop",
                    ),
                    limits = "★ 这是本项目最强的能力之一，请按它的实际后果来用：\n" +
                        "① 只有 ROOT 权限模式可用；Shizuku 能建屏但拿不到 TRUSTED flag，且 am start --display 起不了非导出组件。\n" +
                        "② 虚拟屏上的操作**用户完全看不见**，物理屏照常可用 —— 别用它做用户不知情的事。\n" +
                        "③ 坐标是虚拟屏的（默认 720x1280），不是物理屏的 1216x2640，别混用。\n" +
                        "④ 刚 launch 完要等首帧（内部最多等 3 秒），否则会报 FRAME_NOT_READY。\n" +
                        "④b **tap/swipe 必须带 frame_seq**（取自 op=shot）：核心会校验你看到的就是当前帧，" +
                        "不对就返回 STALE_FRAME。不带则不校验 —— 那是留给 input -d 手工调试的，AI 不要省这一步。\n" +
                        "⑤ uiautomator dump 不支持 --display，只看得到物理屏的树；要看虚拟屏的树用 /dev/windows 或让核心返回截图自己看图。\n" +
                        "⑥ 用完后请 stop。核心是 app_process 起的独立进程，ppid 会被 init 收养，App 被杀带不走它。",
                ),
            )
        ),
        Triple(
            "任务记忆", "录制过的任务步骤 —— 查、改、纠错、删", listOf(
                e(
                    "memory_lookup", "POST", "/memory/v2/lookup",
                    "按意图检索历史任务记忆（向量 + 屏幕指纹），命中可直接重放",
                    params = "intent=<要做什么>  fp=<当前屏幕指纹，逗号分隔，可选>  limit=<条数，默认 3>",
                    examples = listOf("dev memory_lookup intent=打开显示设置"),
                    limits = "① 返回字段是 ranked（不是 items/results），每项带 cos/fp/anchor/score/tier；\n" +
                        "② tier=high 才适合直接重放，mid/low 只作参考；\n" +
                        "③ engine=bge 才是真语义；engine=hash 表示模型没起、只是字符哈希兜底，" +
                        "同义改写（「打开侧栏」vs「展开右边」）几乎命中不了。看 " +
                        "/memory/v2/stats 的 semantic.ready 确认，没就绪先 POST /local/ensure；" +
                        "\n④ fp 是「记忆侧覆盖率」，不是对称 Jaccard：当前屏多出内容不扣分，" +
                        "只有记忆里的要素消失才掉分。fp=1 只说明「记的那些都还在」；" +
                        "\n⑤ 这是 **POST**。用 GET 会 404（路由按方法精确匹配）。v1 的 " +
                        "/memory/lookup 已停用，别混用。",
                ),
                e(
                    "memory_list", "GET", "/memory/v2/list",
                    "列出已存的记忆（可按包名/状态过滤）",
                    params = "pkg=<包名，可选>  state=<active|disabled|pending，可选>",
                    examples = listOf("dev memory_list", "dev memory_list pkg=com.android.settings"),
                    limits = "只读。要看单条完整步骤用 memory_get。",
                ),
                e(
                    "memory_get", "GET", "/memory/v2/get",
                    "取一条记忆的完整内容（步骤、校验条件、修订历史）",
                    params = "id=<记忆 id>",
                    examples = listOf("dev memory_get id=m_1234"),
                    limits = "id 不存在返回 no such memory（不是空对象）。",
                ),
                e(
                    "memory_shot", "GET", "/memory/v2/shot",
                    "取一条记忆的界面截图（默认返回拼好的总览图）",
                    params = "id=<记忆 id>  step=<步号，可选；给 -1 取任务起手那一屏>",
                    examples = listOf(
                        "dev memory_shot id=m_1234",
                        "dev memory_shot id=m_1234 step=2",
                    ),
                    limits = "① 只返回**绝对路径**，用 read_image 打开，不要 base64；\n" +
                        "② 省略 step 得到总览拼图：一格一步，角标 S 是任务起手屏，数字是步号；\n" +
                        "③ 这条记忆没图时返回 no images for this memory（可能是禁止截图的 App，也正常）。",
                ),
                e(
                    "memory_save", "POST", "/memory/v2/upsert",
                    "新建或整体覆盖一条任务记忆（AI 干完一件事后自己存）",
                    params = "pkg=<包名>  intent=<一句话目标>  title=<短标题，可选>  steps=<步骤数组，用 dev api 发 JSON>",
                    examples = listOf("dev api POST /memory/v2/upsert '{\"pkg\":\"com.android.settings\",\"intent\":\"打开显示设置\"}'"),
                    limits = "① pkg 与 intent 必填；\n" +
                        "② 带 id 是覆盖同一条（rev++，旧版进 history）；\n" +
                        "③ 步骤里 input 的文本不会被存（只记长度），存了也重放不出来。",
                ),
                e(
                    "memory_patch", "POST", "/memory/v2/patch",
                    "修某一步的目标文本 / 动作 / 校验条件（改错就是改这里）",
                    params = "id=<记忆 id>  step=<从 0 开始的步号>  targetText=<新目标文本，可选>  action=<新动作，可选>",
                    examples = listOf("dev api POST /memory/v2/patch '{\"id\":\"m_1234\",\"step\":0,\"targetText\":\"显示\"}'"),
                    limits = "每次成功 rev++ 并把旧版写进 history，可用 memory_rollback 回退。",
                ),
                e(
                    "memory_label", "POST", "/memory/v2/label",
                    "纠正一条记忆的意图/标题（人话说法不对时用它）",
                    params = "id=<记忆 id>  intent=<新的目标描述>  title=<新标题，可选>",
                    examples = listOf("dev api POST /memory/v2/label '{\"id\":\"m_1234\",\"intent\":\"把亮度调低\"}'"),
                    limits = "只改意图与标题，不动步骤。检索靠 intent，改完立即影响召回。",
                ),
                e(
                    "memory_state", "POST", "/memory/v2/state",
                    "启用 / 停用 / 标记可疑（不想删但要它别被自动用）",
                    params = "id=<记忆 id>  state=<active|disabled|pending|suspect>",
                    examples = listOf("dev api POST /memory/v2/state '{\"id\":\"m_1234\",\"state\":\"disabled\"}'"),
                    limits = "disabled 的记忆不会进检索结果，随时可以再置回 active。",
                ),
                e(
                    "memory_delete", "POST", "/memory/v2/delete",
                    "删除一条记忆（真删，不进回收站）",
                    params = "id=<记忆 id>（query 或 JSON body 都认）",
                    examples = listOf("dev memory_delete id=m_1234"),
                    limits = "删除不可撤销；只想停用请用 memory_state 置 disabled。",
                ),
            ),
        ),
        Triple(
            "权限自助", "查 / 授 / 撤", listOf(
                e(
                    "perms", "GET", "/dev/perms", "权限总览：声明数 / 已拿到 / 还差多少",
                    limits = "① **异步**：立刻返回 started，后台慢慢跑（上千条 pm grant 要一两分钟）。\n② 要等结果用 dev perms wait，或轮询 perms_status 直到 running=false。\n③ pm grant 会因 gid 变更**杀掉本 App 进程**，引擎会重启 —— 这是系统行为，不是崩溃。",
                ),
                e(
                    "perms/status", "GET", "/dev/perms/status", "权限详情（含后台授权进度）",
                    limits = "① 只反映本应用自己已声明的权限，不是系统全局权限表。\n② 大批量授权期间 running=true，此时读到的计数是**中间态**。",
                ),
                e(
                    "perms/grant", "POST", "/dev/perms", "无差别尝试授予全部已声明权限（需 root 或 Shizuku）",
                    cap = "control",
                    params = "{\"force\":true}",
                    body = "{\"force\":true}",
                    limits = "跑在脱离 App 的后台进程里（pm grant 会因 gid 变更杀 App 进程）。" +
                        "立刻返回 started，要回读 granted 数确认，别只看 started。",
                ),
                e(
                    "perms/revoke", "POST", "/dev/perms/revoke", "撤销指定权限",
                    cap = "control",
                    params = "{\"perms\":[\"android.permission.CAMERA\"]}",
                    body = "{\"perms\":[\"android.permission.CAMERA\"]}",
                    limits = "pm revoke 会杀本 App 进程重载权限组表 —— 系统行为，不是崩溃。等 2-3 秒再继续。",
                ),
            )
        ),
)
