package app.dsh.mobile.engine.catalog

import app.dsh.mobile.engine.EndpointCatalog

/**
 * 桥端点目录的数据段：感知 / 个人数据 / 控制 / 应用管理 / 调度。
 *
 * 纯数据，无逻辑。新增端点只在对应分组里登记一次；
 * 一致性由 EndpointCatalog.verifyAgainst() 在启动时兜底，
 * 等价性由 EndpointCatalogGoldenTest 逐字段锁住。
 */
internal val perceptionGroups: List<Triple<String, String, List<EndpointCatalog.Entry>>> = listOf(
        Triple(
            "感知", "看设备现在是什么状态", listOf(
                e(
                    "watch", "GET|POST", "/dev/watch", "事件流：输入内容 / 物理按键 / 窗口切换（支持 since 增量拉取）",
                    cap = "inputwatch | keywatch | status",
                    params = "op=list|clear；kind=input|key|window|all（默认 all）；" +
                        "since=<epoch ms，只返回 at 大于它的条目>；clear=1（清空后再列，用于「从现在开始记」）",
                    body = "{\"kind\":\"window\",\"since\":0}",
                    examples = listOf(
                        "dev watch kind=window",
                        "dev watch kind=input since=1730000000000",
                        "dev watch op=clear",
                    ),
                    limits = "① 三个缓冲都**只在内存**：进程一死就没。这是有意的 —— 落盘会把「能读当前输入」变成「能翻历史输入」。" +
                        "\n② 容量 input 200 / key 200 / window 120，超出淘汰最旧。" +
                        "\n③ 分档授权：input 要 cap.inputwatch，key 要 cap.keywatch，window 归 cap.status；" +
                        "kind=all 时缺哪项就只挡哪项，不会因为没开输入开关就连窗口也看不了。" +
                        "\n④ 密码框（event.isPassword）整条丢弃，**连长度都不记** —— 否则能从长度反推。" +
                        "\n⑤ 每次读到 input 都会发一条系统通知告警，只报条数不报内容（锁屏可见）。" +
                        "\n⑥ 同一窗口连续变化只更新一条并累加 repeat，避免一个界面瞬间灌满缓冲。" +
                        "\n⑦ 增量用法：把上次结果里最大的 at 当 since 传回来。" +
                        "\n⑧ 按键流只观察不拦截（onKeyEvent 恒 false），开了也不影响音量键等正常行为。",
                ),
                e(
                    "status", "GET", "/dev/status", "设备总览：电量/温度/音量/屏幕/内存/网络/前台应用",
                    limits = "① 只反映**这一瞬间**，且 foreground 需要 Usage Access —— 没授权时该字段为空，这**不是**桥坏了。\n② temperature 在部分机型恒为 0（OEM 不暴露热区），不要据此判断设备凉热。\n③ 要连续变化请轮询 dev watch，不要靠反复调这个端点。",
                ),
                e(
                    "ping", "GET", "/dev/ping", "桥与无障碍是否在线（最快的一次健康检查）",
                    limits = "① 只证明桥在监听（App 进程活着）。它**不**证明引擎活着，也不证明无障碍服务可用 —— " +"那两项看 dev diag 与 dev status 的 accessibility 字段。\n② 返回值快（毫秒级），适合做重试前的探活，不适合当健康度总览。",
                ),
                e(
                    
                    "sensors", "GET", "/dev/sensors", "传感器读数",
                    cap = "sensor",
                    params = "type=accel|gyro|light|proximity|step|magnet|pressure（不给则读全部）",
                    examples = listOf("dev sensors", "dev sensors type=accel"),
                    limits = "① 一次性采样，不是流；要连续变化请自己轮询或改用 dev scene 做场景推断。\n② 机型缺的传感器返回 null 而**不是**报错 —— null 表示这台机器没有该硬件。\n③ step 依赖硬件计步模块，不少中端机没有。",
                ),
                e(
                    
                    "notifications", "GET", "/dev/notifications", "读当前通知列表（需通知使用权）",
                    cap = "notify_read", perm = "通知使用权（在权限中心开）",
                    params = "limit=20",
                    limits = "① 只返回**当前挂在通知栏**的；被用户划掉的读不到，系统不保留历史。\n② 正文可能被 App 隐藏（部分 IM 只放「有新消息」），此时 text 为空不是 bug。\n③ 只想判断「有没有必要读」时先用 dev notify-digest（只给计数不带正文）。",
                ),
                e(
                    
                    "media", "GET", "/dev/media", "当前媒体会话：标题/艺术家/进度/播放状态",
                    cap = "media", perm = "通知使用权（MediaSession 走通知访问）",
                    limits = "① 只能拿到正在投放通知栏的会话；后台无通知的播放器读不到。\n② position 是查询瞬间的快照，不是实时进度。\n③ 控制播放用 POST /dev/media，不是这个端点。",
                ),
                // 位置与拍照：2026-11-09 补登记。两者的能力代码与 CapabilityGate 常量
                // 早在 3080c31e 就写好了，但目录里一直没登记 —— 后果是 /dev/routes 报
                // 3 条漂移、dev 里查不到、MCP 工具清单里也没有，AI 根本不知道它们存在。
                e(
                    "location", "GET", "/dev/location",
                    "当前地理位置（一次快照，带 age_ms 与 stale 标记）",
                    cap = "location", perm = "ACCESS_FINE_LOCATION 或 ACCESS_COARSE_LOCATION",
                    params = "coarse=true（只要约 100 米精度时给，默认 5 位小数约 1 米）",
                    examples = listOf(
                        "dev location",
                        "dev location --coarse",
                        "dev api GET '/dev/location?coarse=true'",
                    ),
                    limits = "① 是 getLastKnownLocation 的**缓存**，不是实时定位：fix=false 表示还没有" +
                        "任何缓存（GPS 需要户外几秒），stale=true 表示缓存超过 5 分钟 —— " +
                        "两者都不能当成「用户现在就在这里」，调用方必须读 age_ms 自判。\n" +
                        "② 系统定位总开关关着时 location_enabled=false，但仍可能返回旧缓存；" +
                        "这是「设备能算但用户关了」，与权限缺失（403）不是一回事。\n" +
                        "③ providers 如实列出 gps/network/passive，缺哪个说明这台设备定不了哪种精度；" +
                        "模拟器通常只有 passive。\n" +
                        "④ 与 dev geofence 分开：围栏是**被动触发**（进/出某个圈才报），" +
                        "本端点才回答「我现在在哪」，两者受不同开关（location vs rf）。",
                ),
                e(
                    "camera", "POST", "/dev/camera",
                    "拍一张照片，返回 JPEG 的 base64、尺寸与镜头朝向",
                    cap = "camera", perm = "CAMERA（运行时权限，需用户授予）",
                    params = "facing=back|front（默认 back）；id=<相机 id>（多摄设备指定具体那颗）；" +
                        "quality=40~95（默认 85，太高会让 base64 体积与传输时间翻倍）；" +
                        "save=<路径>（给了就把 JPEG 也写到该路径，省一次 base64 解码）",
                    body = "{\"facing\":\"back\",\"quality\":85}",
                    examples = listOf(
                        "dev camera",
                        "dev api POST /dev/camera '{\"facing\":\"front\",\"quality\":70}'",
                        "dev api POST /dev/camera '{\"facing\":\"back\",\"save\":\"/sdcard/dsh/shot.jpg\"}'",
                    ),
                    limits = "① 走 camera2 直接出图，**不弹**系统相机界面，也不需要用户按快门 —— " +
                        "这是它与 am start 唤起相机 App 的本质区别（后者 AI 拿不到画面）。\n" +
                        "② 指定 facing/id 不存在时返回 404 并附 cameras 列表，**不会**静默退回后置：" +
                        "否则 AI 以为拍的是前置，实际拿到后置画面。\n" +
                        "③ 模拟器通常只有一个虚拟摄像头（后置返回一张测试图案），返回值里的 " +
                        "lens/facing 如实反映，别据此判断真实场景。\n" +
                        "④ 一次调用最多几秒（打开超时 5s / 拍摄超时 8s）；失败时相机也已被关闭。" +
                        "若进程被强杀导致相机没释放，用户手动开相机会黑屏，重启 App 即恢复。\n" +
                        "⑤ 与 dev record（录音）分开授权：愿意让 AI 听和愿意让 AI 看是两件事。",
                ),
            )
        ),
        Triple(
            "个人数据", "日历 / 联系人 / 短信 / 通话记录", listOf(
                e(
                    
                    "calendar", "GET", "/dev/calendar", "查日程",
                    cap = "personal_calendar", perm = "READ_CALENDAR",
                    params = "from=<毫秒> to=<毫秒>（默认今天起 7 天）",
                    examples = listOf("dev calendar"),
                    limits = "① 同时存在 GET（读）与 POST（写）两条同 id 端点，method 决定行为 —— 别看错。\n② 时间参数是**毫秒时间戳**（begin_ms/end_ms），不是 ISO 字符串。\n③ 写入需要 WRITE_CALENDAR，未授权时 POST 会 403 而不是静默失败。",
                ),
                e(
                    
                    "contacts", "GET", "/dev/contacts", "搜通讯录",
                    cap = "personal_contacts", perm = "READ_CONTACTS",
                    params = "q=<关键词> limit=20",
                    examples = listOf("dev contacts", "dev contacts q=张三"),
                    limits = "① q 是**包含匹配**（不是前缀），结果按系统默认排序；limit 上限由系统 provider 决定。\n② 返回的是通讯录条目，不是通话记录 —— 后者用 dev phone。\n③ 同名联系人会重复出现（不同账号来源），去重请自己按号码做。",
                ),
                e(
                    
                    "sms", "GET", "/dev/sms", "读短信",
                    cap = "personal_sms", perm = "READ_SMS",
                    params = "q=<关键词> limit=20",
                    examples = listOf("dev sms", "dev sms q=验证码"),
                    limits = "① 同时存在 GET（读）与 POST（发）两条同 id 端点。\n② 只读**本机默认 SIM 收件箱**，不含其他 SIM / 加密短信。\n③ 发送走 POST /dev/sms，字段名是 to 不是 number（目录里只登记 to 那一条）。",
                ),
                e(
                    
                    "calls", "GET", "/dev/calls", "通话记录（v1.5.0-beta.10 新增：READ_CALL_LOG 早就授到却没端点用它）",
                    cap = "personal_calls", perm = "READ_CALL_LOG",
                    params = "limit=20",
                    limits = "① 需要 READ_CALL_LOG —— 不给权限时**整个端点不可用**，不是返回空列表。\n② 只含运营商通话记录，不含 VoIP（微信/QQ 语音）通话。\n③ limit 默认 20，取更多会被系统 provider 截断。",
                ),
            )
        ),
        Triple(
            "控制", "让设备做动作", listOf(
                e(
                    "control", "POST", "/dev/control", "开关：WiFi/蓝牙/音量/亮度/手电/震动/飞行/省电/勿扰/旋转/护眼/热点",
                    cap = "control",
                    params = "op=wifi|bt|volume|brightness|torch|vibrate（App 自身能做的）\n" +
                        "  op=wifi/bt   → enabled=true|false（Android 10+ 改不动，返回 user_confirmation_required）\n" +
                        "  op=volume    → value=0..max, stream=music|ring|alarm|notification|voice\n" +
                        "  op=brightness→ value=1..255\n" +
                        "  op=torch     → enabled=true|false\n" +
                        "  op=vibrate   → ms=1..10000\n" +
                        "op=system（系统级开关，需提权：Root 或 Shizuku）\n" +
                        "  target=airplane       → 飞行模式\n" +
                        "  target=battery_saver  → 省电模式\n" +
                        "  target=dnd            → 勿扰（真 zen_mode，不是靠铃音猜）\n" +
                        "  target=rotation       → 自动旋转\n" +
                        "  target=eye_comfort    → 护眼（ColorOS 私有键 / AOSP 夜灯双后端）\n" +
                        "  target=hotspot        → 热点（ssid / password / security=open|wpa2，**必须 root**）\n" +
                        "  action=status|on|off|toggle 缺省 status",
                    body = "{\"op\":\"system\",\"target\":\"airplane\",\"action\":\"on\"}",
                    examples = listOf(
                        "dev control op=torch enabled=true",
                        "dev control op=brightness value=128",
                        "dev control op=volume value=8 stream=music",
                        "dev control op=system target=airplane action=on",
                        "dev control op=system target=dnd action=toggle",
                        "dev control op=system target=hotspot action=on ssid=DSH password=12345678",
                    ),
                    limits = "① 没有 ringer / settings_action 这些 op（实测报 op must be wifi|bt|volume|brightness|torch|vibrate|system）。" +
                        "② torch 要字段名 enabled 不是 on。③ wifi/bt 的开关在 Android 13+ 被系统拦，返回 user_confirmation_required。" +
                        "④ brightness 需要 WRITE_SETTINGS（可 grant），否则 409 write_settings_required。" +
                        "⑤ op=system 六项都**没有公开 API**，一律走 settings/cmd 命令 + Privilege.runPrivileged；" +
                        "没 Root 也没 Shizuku 时返回 403 privileged_required。" +
                        "⑥ 每一项写完都会回读核对：requested 与 enabled 不一致时回 409 + mismatch=true，不要当成功。" +
                        "⑦ 热点在 Shizuku（shell uid 2000）下会被 SecurityException 拒绝，实际只有 root 能开。" +
                        "⑧ 护眼后端厂商相关：ColorOS 用 system.oplus_customize_custom_eye_protect_enable，" +
                        "AOSP 用 secure.night_display_activated；两族都没有时回 501 unsupported。" +
                        "⑨ 飞行模式会同时断 WiFi 与热点，这是系统行为不是 bug。",
                ),
                e(
                    "clipboard", "POST", "/dev/clipboard", "剪贴板读写",
                    cap = "clipboard",
                    params = "{\"op\":\"read\"} 或 {\"op\":\"write\",\"text\":\"...\"}",
                    body = "{\"op\":\"read\"}",
                    examples = listOf("dev clipboard op=read"),
                    limits = "后台读写受系统前台限制；Android 10+ 只有前台/输入法能读",
                ),
                e(
                    "media", "POST", "/dev/media", "媒体控制：播放/暂停/切歌/进度/音量",
                    cap = "media", perm = "通知使用权",
                    params = "op=play|pause|toggle|next|previous|stop|seek|volume|stream-volume\n" +
                        "  op=seek         → position_ms=<毫秒>\n" +
                        "  op=volume       → volume=0..1（比例）或 0..max（绝对值，按会话 max 换算）\n" +
                        "  op=stream-volume→ stream=music|ring|alarm|notification|voice, value=<档位>",
                    body = "{\"op\":\"toggle\"}",
                    examples = listOf("dev media op=toggle", "dev media op=seek position_ms=30000"),
                    limits = "① 与 GET /dev/media 同 id、靠 method 区分：这个负责**控制**，读状态看 GET。" +
                        "\n② volume 的两种单位容易混：0..1 是比例，0..max 是绝对值（按会话 max 换算）—— 传 1 想调" +
                        "「一格」会变成拉到满。" +
                        "\n③ stream-volume 改的是**系统音量档位**（music/ring/alarm/notification/voice），" +
                        "不是某个播放器的音量；两者独立。" +
                        "\n④ 只能控制正在投放通知栏的会话，后台无通知的播放器动不了。" +
                        "\n⑤ 每个 op 返回的是「请求已发出」，不保证播放器真的响应 —— 要确认结果再 GET 一次对比。",
                ),
                // ⚠️ 没有 POST /dev/notify 这个端点！发通知只走 App 内部 NotifyCap.send()。
                // 曾经在这里登记过一条不存在的 /dev/notify，实测 404。删掉以免误导。
                e(
                    "sms", "POST", "/dev/sms", "打开发短信界面（不直接发，由用户确认）",
                    cap = "personal_sms", perm = "无（拉起系统短信 App，由用户点发送）",
                    params = "to=<号码> text=<内容>",
                    body = "{\"to\":\"10086\",\"text\":\"你好\"}",
                    examples = listOf("dev sms to=10086 text=你好"),
                    limits = "字段名是 to 不是 number。只打开界面不代发，要真发需 SEND_SMS（未实现）。",
                ),
                e(
                    "notify-reply", "POST", "/dev/notify-reply", "代用户回复可回复的通知（微信/QQ 等 RemoteInput）",
                    cap = "notify_action", perm = "通知使用权",
                    params = "{\"key\":\"<通知 key>\",\"text\":\"<回复内容>\",\"action_index\":0}\n" +
                        "  key 从 GET /dev/notifications 的 items[].key 拿，且必须**刚查过**（通知可能已被滑掉）。\n" +
                        "  action_index 可选，多按钮通知里选第几个（默认 -1 = 自动找 RemoteInput 那个）。\n" +
                        "  注意：没有 op=list —— 列通知是 GET /dev/notifications。",
                    body = "{\"key\":\"0|com.tencent.mm|...\",\"text\":\"收到\"}",
                    examples = listOf("dev notifications", "dev api POST /dev/notify-reply '{\"key\":\"...\",\"text\":\"收到\"}'"),
                    limits = "必须先 GET /dev/notifications 拿 key；通知被划掉后 key 失效返回 notification_not_found。",
                ),
                e(
                    "calendar", "POST", "/dev/calendar", "加日程",
                    cap = "personal_calendar", perm = "WRITE_CALENDAR",
                    params = "title=<必填> begin_ms=<毫秒> end_ms=<毫秒> all_day=false location=... notes=... calendar_id=<可选>",
                    body = "{\"title\":\"交作业\",\"begin_ms\":1793500000000,\"end_ms\":1793503600000}",
                    examples = listOf("dev api POST /dev/calendar '{\"title\":\"开会\",\"begin_ms\":1793500000000}'"),
                    limits = "① 与 GET /dev/calendar 同 id、靠 method 区分：这个负责**写**，读用 GET。" +
                        "\n② 时间参数是**毫秒时间戳**（begin_ms/end_ms），不是 ISO 字符串 —— 传字符串会被当成 0。" +
                        "\n③ 需要 WRITE_CALENDAR；只有 READ_CALENDAR 时这里会 403，而 GET 仍然可用。" +
                        "\n④ 不传 calendar_id 时写入系统默认日历；有多个日历时想写特定那个必须显式指定。" +
                        "\n⑤ 这是**真实写入用户日历**，会在对方的日历 App 里可见，没有撤销接口 —— 写错了只能让用户自己删。",
                ),
            )
        ),
        /*
         * ★应用管理（v1.6.x，2026-11-09 补登记）。
         *
         * 这一组只有 /dev/packages 一个端点，但它同时承担「看」与「改」，所以
         * 与「系统级（root）」分开：list/info 只要开了 cap.packages 就能用，
         * install/uninstall 额外走系统确认页 —— 不需要 root，但需要用户点头。
         */
        Triple(
            "应用管理", "装了什么 / 装 / 卸", listOf(
                e(
                    "packages", "GET", "/dev/packages",
                    "列出已安装应用（含包名/版本/label/是否系统应用），或查单个包的详情",
                    cap = "packages",
                    params = "op=list（默认）；limit=100；include_system=false；sort=name|size；" +
                        "op=info 时 pkg=<包名>（必填）",
                    examples = listOf(
                        "dev packages",
                        "dev packages limit=20 include_system=true",
                        "dev packages op=info pkg=com.tencent.mm",
                    ),
                    limits = "① total 是**可见**的包数，不是设备上的全部包 —— Android 11+ 默认只让" +
                        "第三方应用看到一部分包，visible_total 与 total 的差就是「被系统藏起来的」。\n" +
                        "② 没有 QUERY_ALL_PACKAGES 时，某些系统/别的用户下的包永远列不出来，" +
                        "这不是 bug，是包可见性限制。\n" +
                        "③ label 来自 PackageManager，可能是本地化名，不要用它做逻辑判断（用 pkg）。\n" +
                        "④ 只读：装/卸走 POST /dev/packages，且都要用户在系统页点头。",
                ),
                e(
                    "packages", "POST", "/dev/packages",
                    "安装 / 卸载应用（走系统确认页，返回 202 pending 而不是假成功）",
                    cap = "packages", perm = "安装还需「安装未知应用」授权（REQUEST_INSTALL_PACKAGES）",
                    params = "op=install 时 path=<APK 路径> 或 url=<下载地址>；op=uninstall 时 pkg=<包名>；" +
                        "dry_run=true 只验通路不弹窗；force=true 才允许卸系统应用",
                    body = "{\"op\":\"install\",\"path\":\"/sdcard/Download/app.apk\"}",
                    examples = listOf(
                        "dev packages op=install path=/sdcard/Download/app.apk",
                        "dev packages op=uninstall pkg=com.example.demo",
                        "dev api POST /dev/packages '{\"op\":\"install\",\"path\":\"/sdcard/a.apk\",\"dry_run\":true}'",
                    ),
                    limits = "① 返回 **202 + pending=true**，不是 200：系统确认页弹出后用户可能点取消，" +
                        "此时若回 200 就是谎报成功。装完必须用 op=info 复核是否真的在。\n" +
                        "② 不提供静默安装：install 一定弹系统确认页，这是 Android 的硬限制，不是没实现。\n" +
                        "③ APK 会先 stage 到 cacheDir/apk 再交给 FileProvider —— 直接给 FileProvider" +
                        "看不见的路径会失败。\n" +
                        "④ 默认拒绝卸载系统应用；force=true 是逃生阀，卸载系统应用可能让设备无法开机。\n" +
                        "⑤ 非 .apk 文件在进入系统流程前就被挡掉，不会白白弹一次确认页。",
                ),
            )
        ),
        Triple(
            "调度", "定时与提醒", listOf(
                e(
                    "remind", "POST", "/dev/remind", "建定时提醒（不依赖网络，重启后仍在）",
                    cap = "sched", perm = "SCHEDULE_EXACT_ALARM（可选，缺则降级为非精确）",
                    params = "title=<必填> body=<必填> 时间二选一：\n" +
                        "  in_seconds=<秒>                     从现在起 N 秒\n" +
                        "  at=<ISO8601>                       如 2026-11-03T08:00:00+08:00\n" +
                        "  repeat={\"kind\":\"once|daily|weekday\"}  默认 once\n" +
                        "  priority=default|high  sound=true|false  vibrate=true|false",
                    body = "{\"title\":\"喝水\",\"body\":\"该喝水了\",\"in_seconds\":600}",
                    examples = listOf(
                        "dev remind title=喝水 body=该喝水了 in_seconds=600",
                        "dev api POST /dev/remind '{\"title\":\"早\",\"body\":\"起床\",\"in_seconds\":60,\"repeat\":{\"kind\":\"daily\"}}'",
                    ),
                    limits = "title 与 body 都必填（空则 400 title and body are required）。" +
                        "没有 at_ms 这个字段，绝对时间是 at=<ISO8601 字符串>。时间必须晚于现在，否则 400。",
                ),
                e(
                    "remind-list", "GET", "/dev/remind-list", "列出全部提醒", cap = "sched",
                    limits = "① 只列**本应用登记**的提醒，不是系统闹钟，也不是日历事件。\n② 已触发过的条目仍会列出（带 fired 标记），需要清理请用 remind-cancel。",
                ),
                e(
                    
                    "remind-cancel", "POST", "/dev/remind-cancel", "取消提醒",
                    cap = "sched", params = "{\"id\":\"...\"}", body = "{\"id\":\"1\"}",
                    limits = "① 必须传 id；不知道 id 就先 dev remind-list 查。\n② 取消不存在的 id 返回 ok=false 而不是报错，属于正常情况。",
                ),
            )
        ),
)
