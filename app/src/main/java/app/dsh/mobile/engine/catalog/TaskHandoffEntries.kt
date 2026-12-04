package app.dsh.mobile.engine.catalog

import app.dsh.mobile.engine.EndpointCatalog

/**
 * 桥端点目录的数据段：任务与交接 / 视觉模板 / 轨迹录制。
 *
 * 纯数据，无逻辑。新增端点只在对应分组里登记一次；
 * 一致性由 EndpointCatalog.verifyAgainst() 在启动时兜底，
 * 等价性由 EndpointCatalogGoldenTest 逐字段锁住。
 */
internal val taskHandoffGroups: List<Triple<String, String, List<EndpointCatalog.Entry>>> = listOf(
        Triple(
            "任务与交接", "任务状态 / 用户叫停 / 提问 / 交给人", listOf(
                e(
                    "task", "GET", "/task",
                    "当前任务状态：运行中 / 步数 / 最近动作轨迹 / 是否被叫停",
                    examples = listOf(
                        "dev api GET /task",
                    ),
                    limits = "① trail 只保留最近 20 条，细节要看 /trace/list。\n② active=false 但 state=RUNNING 的组合不会出现，state 以 active 为准。\n③ 被叫停时 allowed=false，所有动作端点会回 409，解除用 POST /task/allow。",
                ),
                e(
                    "task/stop", "POST", "/task/stop",
                    "用户叫停：立刻把动作闸门置为 STOPPED，后续动作端点返回 409",
                    params = "reason=<可选，记录叫停原因>",
                    body = "{\"reason\":\"用户手动停止\"}",
                    examples = listOf(
                        "dev api POST /task/stop '{\"reason\":\"stop\"}'",
                    ),
                    limits = "① 全局副作用：置位后所有动作端点（/tap、/vision/tap…）都回 409 stopped by user，直到 POST /task/allow {\"allowed\":true}。\n② 闸门挂在路由入口，已派发出去的手势不会被撤回。\n③ 停止同时会结束行动边界（关掉本次为行动打开的无障碍与 fast_mode）。",
                ),
                e(
                    "task/allow", "GET|POST", "/task/allow",
                    "恢复/查询动作闸门（叫停之后必须显式恢复）",
                    params = "POST 必填 allowed=true|false",
                    body = "{\"allowed\":true}",
                    examples = listOf(
                        "dev api POST /task/allow '{\"allowed\":true}'",
                        "dev api GET /task/allow",
                    ),
                    limits = "① POST 必须带 allowed 字段，缺了 400（不会默认放行）。\n② 这是解除叫停，不代表用户同意新的危险动作。\n③ GET 只回当前 allowed 值。",
                ),
                e(
                    "task/pause", "POST", "/task/pause",
                    "暂停任务计时（读屏等长动作前用，避免被判定超时）",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /task/pause",
                    ),
                    limits = "① 暂停期间不会再累计 doze/超时判定，但不阻止动作执行。\n② 记得 /task/resume；被用户叫停时 pause 不能绕过刹车。",
                ),
                e(
                    "task/resume", "POST", "/task/resume",
                    "恢复任务计时",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /task/resume",
                    ),
                    limits = "① 只对 PAUSED 有效；若用户已叫停，返回 409 stopped=true 并说明刹车只能由用户解除。\n② 未暂停时调用是 no-op。",
                ),
                e(
                    "task/say", "POST", "/task/say",
                    "用户在任务进行中插话（最多留 5 条），AI 下一步能读到",
                    params = "text=<必填>",
                    body = "{\"text\":\"第 3 步慢一点\"}",
                    examples = listOf(
                        "dev api POST /task/say '{\"text\":\"先别点\"}'",
                    ),
                    limits = "① 这是「用户对任务说的话」，不是 TTS 播报 —— 要出声用 /say 或 /task/say 由 UI 决定。\n② 只保留最近 5 条，多了覆盖最旧。",
                ),
                e(
                    "task/report", "POST", "/task/report",
                    "汇报任务进展（步数 / 是否卡住 / 摘要），会更新悬浮窗与通知",
                    params = "summary=<必填>；steps=<已完成步数>；stopped=<是否已停止>",
                    body = "{\"summary\":\"已发送 3 条\",\"steps\":3,\"stopped\":false}",
                    examples = listOf(
                        "dev api POST /task/report '{\"summary\":\"已完成\",\"steps\":5,\"stopped\":true}'",
                    ),
                    limits = "① 只是汇报，不改变任务真实状态 —— 状态仍由动作端点驱动。\n② 长任务建议每 3~5 步报一次，太频繁会刷屏。",
                ),
                e(
                    "task/finish", "POST", "/task/finish",
                    "结束当前任务（成功收尾，状态点转绿）",
                    params = "summary=<必填>；steps=<总步数>；stopped=<是否被中断>",
                    body = "{\"summary\":\"已完成\",\"steps\":8,\"stopped\":false}",
                    examples = listOf(
                        "dev api POST /task/finish '{\"summary\":\"完成\",\"steps\":8}'",
                    ),
                    limits = "① 与 /task/stop 语义不同：finish 是「做完了」，stop 是「用户不让做了」。\n② 会收尾行动边界（把本次为行动打开的无障碍/fast_mode 关回去）。\n③ 调用后 active=false，下一次动作会重新开一个任务。",
                ),
                e(
                    "task/point", "POST", "/task/point",
                    "在屏幕上标一个点（可视化「AI 正在看这里」）",
                    params = "x=<必填>；y=<必填>；label=<可选文案>",
                    body = "{\"x\":540,\"y\":1200,\"label\":\"目标\"}",
                    examples = listOf(
                        "dev api POST /task/point '{\"x\":540,\"y\":1200}'",
                    ),
                    limits = "① 纯视觉，不影响点击，也不拦截触摸。\n② 标点不跟随节点，界面滚动后会错位。",
                ),
                e(
                    "ask", "GET|POST", "/ask",
                    "向用户提问并等待回答：POST 发起，GET 查当前待答",
                    params = "POST：text=<必填>；options=[...]；freeText=<默认 true>；timeoutMs=<默认由 PhoneAsk 定>",
                    body = "{\"text\":\"要用哪个账号登录？\",\"options\":[\"工作号\",\"私人号\"]}",
                    examples = listOf(
                        "dev api POST /ask '{\"text\":\"继续吗？\",\"options\":[\"继续\",\"取消\"]}'",
                        "dev api GET /ask",
                    ),
                    limits = "① 提问会弹悬浮层，用户不答就一直等（到 timeoutMs 为止）。\n② 一次只能有一个待答问题，重复 POST 返回 409 并带上待答文本。\n③ 答案要用 /ask/result 取（读取即消费）。",
                ),
                e(
                    "ask/answer", "POST", "/ask/answer",
                    "提交答案（悬浮窗按钮或程序调用）",
                    params = "text=<必填>；fromOption=<bool，是否来自选项按钮>",
                    body = "{\"text\":\"工作号\",\"fromOption\":true}",
                    examples = listOf(
                        "dev api POST /ask/answer '{\"text\":\"继续\"}'",
                    ),
                    limits = "① 没有待答问题或已超时返回 409。\n② 答案一旦提交会唤醒等待方。\n③ 参数名是 fromOption（bool），不是选项序号。",
                ),
                e(
                    "ask/cancel", "POST", "/ask/cancel",
                    "取消当前待答问题（用户不答又不想继续等时）",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /ask/cancel",
                    ),
                    limits = "① 取消后等待方拿到的是 cancel 而不是超时，两者处置不同。\n② 没有待答问题时是 no-op。",
                ),
                e(
                    "ask/result", "POST", "/ask/result",
                    "取走答案结果（取走后清空）",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /ask/result",
                    ),
                    limits = "① 读取即消费：第二次调用拿不到同一次答案。\n② 还没答完时返回 pending=true 与 state=ASKING。",
                ),
                e(
                    "handoff", "GET|POST", "/handoff",
                    "把设备交给人：登录/验证码/支付这类页面不该由 AI 点",
                    params = "POST：reason=<交办理由>；wait=<是否就地等，最长 30s>；timeoutMs=<会话超时>；GET：waitMs=<最多等多久，上限 30000>",
                    body = "{\"reason\":\"需要输入验证码\",\"wait\":false}",
                    examples = listOf(
                        "dev api POST /handoff '{\"reason\":\"需要人工验证\"}'",
                        "dev api GET /handoff",
                    ),
                    limits = "① wait=true 会阻塞当前请求（最长 30 秒），桥每连接一线程，不会拖住其它调用。\n② 用户完成后必须调 /handoff/done，否则状态一直是 waiting。\n③ 这是安全边界：交出去之后不要再偷偷做动作。",
                ),
                e(
                    "handoff/done", "POST", "/handoff/done",
                    "标记人工环节已完成（AI 可以继续）",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /handoff/done",
                    ),
                    limits = "① 只是状态切换，不校验用户是否真的操作过。\n② 与 /handoff 成对使用。",
                ),
            )
        ),
        Triple(
            "视觉模板", "截图存模板 → 定位 → 点击/拖拽", listOf(
                e(
                    "vision/list", "GET", "/vision/list",
                    "已保存的视觉模板列表（模板匹配用的图）",
                    examples = listOf(
                        "dev api GET /vision/list",
                    ),
                    limits = "① 只列模板文件，不含截图；模板用 /vision/crop 从当前屏幕截取。\n② 空列表表示还没截过模板。",
                ),
                e(
                    "vision/crop", "POST", "/vision/crop",
                    "从当前屏幕截一块存成模板（给 /vision/track|tap|drag 用）",
                    perm = "无障碍服务（DSH Screen Control）已启用，需要截图能力",
                    params = "id=<模板 id，[A-Za-z0-9_-]{1,64}>；x,y,w,h=<像素区域>；或 region={nx,ny,nw,nh} 归一化",
                    body = "{\"id\":\"btn_send\",\"x\":900,\"y\":2100,\"w\":160,\"h\":80}",
                    examples = listOf(
                        "dev api POST /vision/crop '{\"id\":\"btn\",\"x\":900,\"y\":2100,\"w\":160,\"h\":80}'",
                    ),
                    limits = "① id 会拼进文件名，非法字符直接 400（防路径穿越）。\n② 截太小（<24px）匹配不稳定，建议至少 48px 见方。\n③ 模板与分辨率绑定：换分辨率/缩放后旧模板会失配。",
                ),
                e(
                    "vision/track", "POST", "/vision/track",
                    "在当前屏幕上定位模板，返回坐标与置信度",
                    perm = "无障碍服务（DSH Screen Control）已启用，需要截图能力",
                    params = "id=<必填模板 id>；region={nx,ny,nw,nh} 限定搜索区域（更快更准）",
                    body = "{\"id\":\"btn_send\"}",
                    examples = listOf(
                        "dev api POST /vision/track '{\"id\":\"btn_send\"}'",
                    ),
                    limits = "① 是匹配不是识别：界面改版、换主题色都会失配。\n② 需要先 /vision/crop 建模板，否则 404。\n③ 动态内容（验证码、时钟）不要做模板。",
                ),
                e(
                    "vision/tap", "POST", "/vision/tap",
                    "定位模板并点击（带最低分数保护）",
                    perm = "无障碍服务（DSH Screen Control）已启用，需要截图能力",
                    params = "id=<必填>；minScore=<默认 0.5，低于此分不点>；region={...}",
                    body = "{\"id\":\"btn_send\",\"minScore\":0.6}",
                    examples = listOf(
                        "dev api POST /vision/tap '{\"id\":\"btn_send\"}'",
                    ),
                    limits = "① 分数不够时返回 ok=false 并附分数，不会点偏 —— 别把 ok=false 当网络错误。\n② 受 /task/stop 闸门约束（叫停后 409）。\n③ 点的是匹配中心点，元素被遮挡时会点到遮挡物。",
                ),
                e(
                    "vision/drag", "POST", "/vision/drag",
                    "定位模板并拖动（可给归一化目标或像素偏移）",
                    perm = "无障碍服务（DSH Screen Control）已启用，需要截图能力",
                    params = "id=<必填>；toNx,toNy=<归一化目标 0~1>；或 dx,dy=<像素偏移>；ms=<时长>；region={...}",
                    body = "{\"id\":\"thumb\",\"toNx\":0.8,\"toNy\":0.5}",
                    examples = listOf(
                        "dev api POST /vision/drag '{\"id\":\"thumb\",\"toNx\":0.8,\"toNy\":0.5}'",
                    ),
                    limits = "① 起始点来自模板匹配中心，滑块类建议模板取滑块本体而不是轨道。\n② 目标用归一化坐标可跨分辨率复用。\n③ 受叫停闸门约束。",
                ),
            )
        ),
        Triple(
            "轨迹录制", "自动录下的动作序列，可回放", listOf(
                e(
                    "trace/list", "GET", "/trace/list",
                    "任务轨迹列表（自动录制的动作序列，可回放）",
                    params = "limit=<默认 50>",
                    examples = listOf(
                        "dev api GET /trace/list",
                        "dev api GET '/trace/list?limit=10'",
                    ),
                    limits = "① 只回摘要（步数/目标/结束原因），完整步骤用 /trace/get。\n② recordEnabled=false 时新轨迹不会产生，列表里的是历史。\n③ 同时回 recording 与 current，可判断现在是否正在录。",
                ),
                e(
                    "trace/get", "GET", "/trace/get",
                    "取一条轨迹的完整步骤（含锚点、前后指纹）",
                    params = "id=<必填，trace id>",
                    examples = listOf(
                        "dev api GET '/trace/get?id=tr_123'",
                    ),
                    limits = "① 步骤里带 beforeFp/afterFp 指纹，是回放时校验「界面还对得上」的依据。\n② 输入类动作不记文本（隐私），回放时要重新提供。",
                ),
                e(
                    "trace/record", "POST", "/trace/record",
                    "开关轨迹自动录制",
                    params = "enabled=<true|false>；不给则翻转当前值",
                    body = "{\"enabled\":true}",
                    examples = listOf(
                        "dev api POST /trace/record '{\"enabled\":true}'",
                    ),
                    limits = "① 只是开关，不启动任务；录制跟着真实动作走。\n② 关掉不会删除已有轨迹。",
                ),
                e(
                    "trace/clear", "POST", "/trace/clear",
                    "清空全部轨迹（不可恢复）",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /trace/clear",
                    ),
                    limits = "① 不可恢复，且会一起清掉从轨迹学来的记忆来源。\n② 清空后 /trace/list 返回空。",
                ),
            )
        ),
)
