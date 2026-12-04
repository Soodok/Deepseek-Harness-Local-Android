package app.dsh.mobile.engine.catalog

import app.dsh.mobile.engine.EndpointCatalog

/**
 * 桥端点目录的数据段：端点自省与排障。
 *
 * 纯数据，无逻辑。新增端点只在对应分组里登记一次；
 * 一致性由 EndpointCatalog.verifyAgainst() 在启动时兜底，
 * 等价性由 EndpointCatalogGoldenTest 逐字段锁住。
 */
internal val selfInspectionGroups: List<Triple<String, String, List<EndpointCatalog.Entry>>> = listOf(
        Triple(
            "端点自省与排障", "目录对账、围栏只读、空闲等待、滚动查找、日志尾部", listOf(
                e(
                    "dev/help", "GET", "/dev/help",
                    "能力目录本身：不带 q 回全部分组，带 q 按名字/人话检索",
                    params = "q=<名字或人话，如「剪贴板」>；detail=1 带上参数/示例/限制",
                    examples = listOf(
                        "dev api GET '/dev/help?detail=1'",
                        "dev api GET '/dev/help?q=剪贴板'",
                    ),
                    limits = "① 不带 q 时返回分组列表（groups → items），不是扁平数组。\n② q 精确没命中时退化成人话检索，返回 ambiguous=true 与候选，要挑一个再查。\n③ 目录与真实路由的一致性看 /dev/routes 的 catalog_problems。",
                ),
                e(
                    "dev/routes", "GET", "/dev/routes",
                    "真实路由表拍平清单 + 目录一致性核对（catalog_problems）",
                    examples = listOf(
                        "dev api GET /dev/routes",
                    ),
                    limits = "① catalog_problems 两个方向都会报：目录写了但路由不存在，路由存在但目录没登记。\n② 它只做对账，不改任何东西。",
                ),
                e(
                    "geofence-list", "GET", "/dev/geofence",
                    "地理围栏列表（只读，不触发任何注册动作）",
                    cap = "rf",
                    perm = "NFC 已开启 或 ACCESS_FINE_LOCATION",
                    examples = listOf(
                        "dev api GET /dev/geofence",
                    ),
                    limits = "① 只读：新增/删除围栏要用 POST /dev/geofence。\n② 空列表不代表围栏失效，可能只是没建过。",
                ),
                e(
                    "idle", "POST", "/idle",
                    "等界面空闲（连续多次读屏结果一致才放行）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "timeoutMs=<默认 3000，范围 200~20000>；quietMs=<默认 120>；stableReads=<默认 3>",
                    body = "{\"timeoutMs\":3000}",
                    examples = listOf(
                        "dev api POST /idle '{\"timeoutMs\":3000}'",
                    ),
                    limits = "① 超时返回 504（节点树卡住），不是 ok。\n② 动画/视频类界面永远不会稳定，会一直超时。\n③ stableReads 越大越稳但越慢。",
                ),
                e(
                    "scroll-find", "POST", "/scroll-find",
                    "滚动查找文本（滚到屏幕上出现目标为止）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "text=<必填>；maxSwipes=<默认 8>；back=true 反向滚；tap=true 找到就点",
                    body = "{\"text\":\"设置\",\"maxSwipes\":5}",
                    examples = listOf(
                        "dev api POST /scroll-find '{\"text\":\"设置\"}'",
                    ),
                    limits = "① 找不到返回 ok=false（滚到边界也没出现），不报错。\n② 每次滑动后要等稳定，maxSwipes 大时整请求会久，注意桥超时。\n③ 只认文本，纯图标按钮找不到。",
                ),
                e(
                    "scroll-center", "POST", "/scroll-center",
                    "滚动把目标滚到屏幕中间（避免边缘误点）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "text=<必填> 或 query=；maxSwipes=<默认 8>；back=true 反向；tap=true 居中后点",
                    body = "{\"text\":\"确定\",\"tap\":true}",
                    examples = listOf(
                        "dev api POST /scroll-center '{\"text\":\"确定\",\"tap\":true}'",
                    ),
                    limits = "① 与 /scroll-find 的区别是它会补一次小幅调整把目标居中，滚动类误点显著更少。\n② 目标本来就在中间时不滚动，直接返回坐标。\n③ 找不到返回 ok=false。",
                ),
                e(
                    "scroll-edge", "POST", "/scroll-edge",
                    "滚到列表顶/底（一次到底，不查找）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "direction=top|bottom（默认 bottom）",
                    body = "{\"direction\":\"bottom\"}",
                    examples = listOf(
                        "dev api POST /scroll-edge '{\"direction\":\"top\"}'",
                    ),
                    limits = "① 一直滑到「再滑也没变化」为止，返回 swipes 次数。\n② 长列表可能滑很多次，整请求耗时长。\n③ 不保证停在精确位置，只为「到头了」。",
                ),
                e(
                    "dev/logs", "GET", "/dev/logs",
                    "读引擎日志尾部（engine.log / boot.log），排障第一步",
                    params = "file=engine|boot（默认 engine）；tail=<字节数，默认 2500，上限 64KB>",
                    examples = listOf(
                        "dev api GET '/dev/logs?tail=4000'",
                        "dev api GET '/dev/logs?file=boot'",
                    ),
                    limits = "① 只回尾部，不回全文（日志可能有几百 KB，全量会把上下文撑爆）。\n② 与 /diag 不同：这个回纯文本，/diag 回拼好 HTML 的自诊页。\n③ 日志里可能含用户路径与会话 id，外发前先想清楚。",
                ),
            )
        ),
        // ── 用户数据（v1.7.10）──
        //
        // 这一组不是「设备能力」，而是**用户自己的数据**：会话、分享进来的文件、
        // 用户写的长期指令、备份产物。此前只有界面能看，AI 一条路由都没有。
        // 与设备能力的纪律不同：只读优先，写操作必须显式确认（见各条 limits）。
)
