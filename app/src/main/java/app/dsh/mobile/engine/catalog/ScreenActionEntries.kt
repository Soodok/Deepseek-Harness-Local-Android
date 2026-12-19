package app.dsh.mobile.engine.catalog

import app.dsh.mobile.engine.EndpointCatalog

/**
 * 桥端点目录的数据段：屏幕动作。
 *
 * 纯数据，无逻辑。新增端点只在对应分组里登记一次；
 * 一致性由 EndpointCatalog.verifyAgainst() 在启动时兜底，
 * 等价性由 EndpointCatalogGoldenTest 逐字段锁住。
 */
internal val screenActionGroups: List<Triple<String, String, List<EndpointCatalog.Entry>>> = listOf(
        Triple(
            "屏幕动作", "点按划转读屏：AI 的第二只手", listOf(
                e(
                    "tap", "POST", "/tap",
                    "点击：按坐标 / 按文本 / 按 desc 点击，文本打分匹配（trim + 忽略大小写）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "x=<坐标> y=<坐标>；或 text=<可见文本>；或 desc=<contentDescription>；index=<多个候选时取第几个，默认 0>；allowAmbiguous=true 时同分候选也点（默认拒绝）",
                    body = "{\"text\":\"发送\"}",
                    examples = listOf(
                        "dev api POST /tap '{\"text\":\"发送\"}'",
                        "dev api POST /tap '{\"x\":540,\"y\":2100}'",
                    ),
                    limits = "① 文本匹配按包含关系打分，同分不会瞎猜：返回 409 ambiguous 并列出候选，需自己指定 index 或坐标。\n② 无障碍点击是异步派发，返回 ok 只代表动作已投递，界面反应要再读一次 /screen 确认。\n③ 保护页（权限/安装/支付弹窗）会被 403 拦下，用 /handoff 交给人。",
                ),
                e(
                    "tap-id", "POST", "/tap-id",
                    "按 viewId（resource-id）点击，最稳定的定位方式",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "id=<必填，viewId 全名或尾段>",
                    body = "{\"id\":\"com.tencent.mm:id/send_btn\"}",
                    examples = listOf(
                        "dev api POST /tap-id '{\"id\":\"send_btn\"}'",
                    ),
                    limits = "① 纯 Compose / Flutter 界面没有 viewId，会 404；改用 /tap text 或 /tap-ref。\n② 同名 id 在列表里出现多次时点第一个，需要精确控制就先 /screen 拿坐标再 /tap。",
                ),
                e(
                    "tap-ref", "POST", "/tap-ref",
                    "按读屏文档里的序号点击（先 /screen?format=doc 拿 screenId，再引用序号）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "screen=<必填，读屏返回的 screenId，如 s7>；id=<必填，文档里的节点序号>",
                    body = "{\"screen\":\"s7\",\"id\":12}",
                    examples = listOf(
                        "dev api POST /tap-ref '{\"screen\":\"s7\",\"id\":12}'",
                    ),
                    limits = "① 这是最严格的点击方式：文档过期、节点消失、界面已换屏都会拒绝而不是点到别处 —— 宁可失败也不误点。\n② screenId 与序号都来自上一次读屏，隔太久必然对不上。\n③ 它自己做过期校验，不靠保护页的宽松判据，所以别的端点被 403 时它也可能直接拒绝。",
                ),
                e(
                    "gesture", "POST", "/gesture",
                    "手势：滑动 / 长按 / 拖拽（支持人味轨迹与过冲回弹）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "type=swipe|long_press|drag（默认 swipe）；x1,y1,x2,y2 起止坐标；durationMs=<默认 300>；human=true 走拟人轨迹；overshoot=<0~1 过冲比例>；长按用 x,y",
                    body = "{\"type\":\"swipe\",\"x1\":540,\"y1\":1800,\"x2\":540,\"y2\":600,\"durationMs\":400}",
                    examples = listOf(
                        "dev api POST /gesture '{\"x1\":540,\"y1\":1800,\"x2\":540,\"y2\":600}'",
                    ),
                    limits = "① 距离过短的滑动会被系统判成点击，下拉刷新这类动作请给足 300px 以上。\n② 长按与拖拽的时长下限受系统 LONG_PRESS_TIMEOUT 影响，低于 500ms 基本无效。\n③ human=true 会加 15~30% 时长，更慢但更不容易被风控识别，批量动作别默认开。",
                ),
                e(
                    "input", "POST", "/input",
                    "向当前焦点输入框写入文本（可追加）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "text=<必填>；target=<可选，先点这个文本再输入>；append=true 时追加而非替换",
                    body = "{\"text\":\"你好\",\"append\":false}",
                    examples = listOf(
                        "dev api POST /input '{\"text\":\"你好\"}'",
                    ),
                    limits = "① 依赖当前有焦点输入框；没有焦点时返回 409 并提示先 /tap 输入区。\n② 输入内容不会进入自动录制的轨迹（隐私，明确排除）。\n③ 部分金融类 App 的自绘键盘接受不了无障碍粘贴，只能逐字模拟。",
                ),
                e(
                    "key", "POST", "/key",
                    "按物理/系统按键：back / home / recents / enter / delete 等",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "action=<必填，back|home|recents|enter|delete|tab|escape|up|down|left|right>",
                    body = "{\"action\":\"back\"}",
                    examples = listOf(
                        "dev api POST /key '{\"action\":\"home\"}'",
                    ),
                    limits = "① back/home/recents 是导航键，在保护页上也放行（否则 AI 会被困在设置页里）。\n② 其余按键仍受保护页闸门约束。\n③ 音量/电源这类系统键不在这里，用 /dev/control 或 /dev/hid。",
                ),
                e(
                    "wait", "POST", "/wait",
                    "等待无障碍节点的文本或描述出现或消失",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "text=<必填>；gone=true 等待消失；timeoutMs=100~15000，默认 5000",
                    body = "{\"text\":\"加载完成\",\"timeoutMs\":8000}",
                    examples = listOf(
                        "dev api POST /wait '{\"text\":\"首页\"}'",
                    ),
                    limits = "条件超时返回 HTTP 200、ok=false，scr wait 退出 1。读不到窗口不能证明文本已消失。",
                ),
                e(
                    "wait-text", "POST", "/wait-text",
                    "等待文本出现或消失，限制并发读取",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "text=<必填>；gone=true 等待消失；timeoutMs=200~60000，默认 8000",
                    body = "{\"text\":\"支付成功\"}",
                    examples = listOf(
                        "dev api POST /wait-text '{\"text\":\"支付成功\"}'",
                    ),
                    limits = "超时返回 HTTP 200、ok=false。并发等待过多时返回 429。",
                ),
                e(
                    "batch", "POST", "/batch",
                    "在一个请求里连续执行多步动作（省往返、省超时）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "steps=<1~50 个含 type 的对象>；stopOnError 默认 true，settleMs 默认 2000。abortOnInterference=true 时接管即停。步骤可指定 expectPkg、assert={text,gone,timeoutMs}、retry={times,backoffMs}。",
                    body = "{\"steps\":[{\"type\":\"tap\",\"text\":\"搜索\",\"assert\":{\"text\":\"取消\",\"timeoutMs\":3000}}],\"abortOnInterference\":true}",
                    examples = listOf(
                        "dev api POST /batch '{\"steps\":[{\"type\":\"key\",\"action\":\"back\"}]}'",
                    ),
                    limits = "仅 idempotent=true 允许重试。检查 steps[].attempted、verified、terminationReason 和 firstFailedStep（从 0 起）。超时或接管后先核对屏幕，不自动重放提交。",
                ),
                e(
                    "screen", "GET", "/screen",
                    "读屏：紧凑文本 / JSON / 可点击过滤，是动作前的定位依据",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "filter=all|clickable|editable（默认 all）；format=json（结构化）|doc（带 screenId 供 /tap-ref 用）；text=<只保留含该文本的节点>；x,y=<只看该点附近>",
                    examples = listOf(
                        "dev api GET /screen",
                        "dev api GET '/screen?filter=clickable'",
                        "dev api GET '/screen?format=doc'",
                    ),
                    limits = "① 默认输出是给人看的紧凑文本：序号 [o?] 文本 @x,y 起点/终点 [role] ~desc。\n② 同一屏反复读会有重复节点（父子同文本），已去重但仍可能出现同名不同序号的元素。\n③ 读屏不触发渲染，冻结的界面（视频/游戏）读不到内容，用 /screenshot 或 /ocr。",
                ),
                e(
                    "screen-changed", "GET", "/screen-changed",
                    "事件驱动的变化摘要（毫秒级，不 dump 整树）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    examples = listOf(
                        "dev api GET /screen-changed",
                    ),
                    limits = "① 只回上次读取以来的窗口/内容变化，连续调用第二次通常是空的 —— 空不等于没变，是已经消费掉了。\n② 用于廉价轮询；要完整现状还是得 /screen。",
                ),
                e(
                    "diff", "GET", "/diff",
                    "与上次 /diff 快照比较节点文本和位置",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "reset=1 重新建立基线（scr diff --reset）",
                    examples = listOf(
                        "dev api GET /diff",
                    ),
                    limits = "首次或重置返回空差异。标签相同但中心位置改变也算变化。",
                ),
                e(
                    "frame-diff", "GET", "/frame-diff",
                    "像素级帧差：变没变、变了多少比例、热点区块（不存视频）",
                    perm = "无障碍服务（DSH Screen Control）已启用，API 30+ 需截图能力",
                    examples = listOf(
                        "dev api GET /frame-diff",
                    ),
                    limits = "① 视频播放/动画会一直判「在变」，此时它没有信息量。\n② 需要系统截图能力，首次可能要重启无障碍服务才授予（返回里会说明）。\n③ 不能替代 /screenshot：它只回差异统计，不回图。",
                ),
                e(
                    "frame-wait", "POST", "/frame-wait",
                    "等画面真正变化（像素级），用于等动画/加载结束",
                    perm = "无障碍服务（DSH Screen Control）已启用，API 30+ 需截图能力",
                    params = "timeoutMs=<默认 5000，上限 30000>；intervalMs=<采样间隔，默认 250，下限 100>",
                    body = "{\"timeoutMs\":8000,\"intervalMs\":200}",
                    examples = listOf(
                        "dev api POST /frame-wait '{\"timeoutMs\":8000}'",
                    ),
                    limits = "① 超时返回 changed=false，不报错 —— 判断逻辑要自己看 changed。\n② 它等的是「发生变化」不是「变化结束」，出发时画面已在变就立刻返回。\n③ 采样间隔太小会拖慢整机（每帧都要截屏），不要低于 100ms。",
                ),
                e(
                    "ocr", "GET", "/ocr",
                    "对当前屏幕做文字识别（本地 OCR，返回每个文本块的坐标）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "force=1 跳过缓存重新识别；scale=<缩放，默认 0.5，越大越准也越慢>",
                    examples = listOf(
                        "dev api GET /ocr",
                        "dev api GET '/ocr?force=1&scale=0.7'",
                    ),
                    limits = "① 识别结果不带角色信息，只回文本与矩形 —— 判断「能不能点」还得靠 /screen。\n② 结果有缓存，同一屏第二次是毫秒级；界面动了要传 force=1。\n③ 手写体/艺术字识别率低，不要把低置信结果当事实。",
                ),
                e(
                    "pick", "POST", "/pick",
                    "按目标描述挑选最可能的可点元素（打分 + 候选列表）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "target=<必填，要点的东西>；tap=true 直接点中选中的；clickableOnly=<默认 true>",
                    body = "{\"target\":\"登录\",\"tap\":false}",
                    examples = listOf(
                        "dev api POST /pick '{\"target\":\"登录\"}'",
                    ),
                    limits = "① 只回候选与分数，默认不点；确认候选对再传 tap=true（或改用 /tap-ref 走严格路径）。\n② 目标描述越接近界面原文越准；同义改写会拉低分数。\n③ clickableOnly=false 会把纯文本节点也纳入（用于判断「这里有没有这个词」）。",
                ),
                e(
                    "overlay", "POST", "/overlay",
                    "控制悬浮状态窗：改文案 / 当前动作 / 完成闪烁 / 隐藏 / 显式展开收起",
                    perm = "悬浮窗权限（SYSTEM_ALERT_WINDOW）",
                    params = "op=expand|show|collapse；status=<状态文案>；action=<当前动作>；complete=true 闪一下完成；hide=true 隐藏",
                    body = "{\"status\":\"正在读消息\",\"action\":\"scroll\"}",
                    examples = listOf(
                        "dev api POST /overlay '{\"status\":\"正在执行\"}'",
                    ),
                    limits = "① 纯展示层，FLAG_NOT_TOUCHABLE，永不吃触摸事件。\n② 用户可能在设置里关掉悬浮窗，此时 available=false。\n③ op=expand 展开到看得见提问的档位（AI 要等人回答时用）；op=show 只把窗口叫回来不改档位；响应里的 state 带真实档位与可见性，用它判断是否生效。",
                ),
                e(
                    "overlay-available", "GET", "/overlay/available",
                    "查询状态悬浮窗 / 提问抽屉此刻能否被看到（只读，不改状态）",
                    perm = "无障碍服务（DSH Screen Control）已启用；悬浮窗权限（SYSTEM_ALERT_WINDOW）",
                    examples = listOf(
                        "dev api GET /overlay/available",
                    ),
                    limits = "① available=无障碍服务在跑且窗口权限可用；mounted=窗口已挂载；shown=当前可见；panel=提问抽屉处于挂载态。\n② 只读：不展开、不隐藏、不改文案，给 ask-bridge 接管提问前判断。\n③ 用户收起球或关掉悬浮窗时 available/mounted 可能为 false，先 /ask 或 /overlay op=show 再确认。",
                ),
                e(
                    "notify", "POST", "/notify",
                    "发一条系统通知（AI 主动汇报进度的主要方式）",
                    params = "title=<必填>；body=<必填>；channel=<可选渠道 id>；id=<可选，同 id 覆盖否则新建>",
                    body = "{\"title\":\"任务完成\",\"body\":\"已发送 3 条消息\"}",
                    examples = listOf(
                        "dev api POST /notify '{\"title\":\"完成\",\"body\":\"已处理\"}'",
                    ),
                    limits = "① 中文必须用 UTF-8 JSON body —— shell 直接 -d 传中文会因本地编码变乱码（真机踩过）。\n② Android 13+ 需要 POST_NOTIFICATIONS 运行时权限，没给时静默丢弃（返回值仍是 ok）。\n③ 频繁发送会被系统折叠，长任务请更新同一个 id 而不是每次新建。",
                ),
                e(
                    "notif", "GET", "/notif",
                    "当前缓存的最近通知（来自无障碍事件流，不需要通知使用权）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    examples = listOf(
                        "dev api GET /notif",
                    ),
                    limits = "① 只有无障碍服务活着期间收到的通知，进程重启后为空。\n② 要完整历史/摘要用 /dev/notifications 与 /dev/notify-digest（需通知使用权）。\n③ 不含通知里的 RemoteInput 内容（回复框文本）。",
                ),
                e(
                    "say", "POST", "/say",
                    "本地 TTS 朗读（AI 出声说话）",
                    params = "text=<必填>；flush=true 打断当前朗读",
                    body = "{\"text\":\"已完成\",\"flush\":true}",
                    examples = listOf(
                        "dev api POST /say '{\"text\":\"已完成\"}'",
                    ),
                    limits = "① GET 版本也支持（/say?text=…&flush=1），但中文务必用 POST + UTF-8 body。\n② 只支持文本转语音；语音识别（ASR）没有对外端点，属于 App 内 UI 能力。\n③ 静音/勿扰模式下照样调 TTS，是否出声由系统决定。",
                ),
                e(
                    "launch", "POST", "/launch",
                    "按包名或应用名启动 App",
                    params = "package=<必填包名>；或 label=<桌面显示名，模糊匹配>",
                    body = "{\"package\":\"com.tencent.mm\"}",
                    examples = listOf(
                        "dev api POST /launch '{\"label\":\"微信\"}'",
                    ),
                    limits = "① label 是模糊匹配，重名时会挑第一个 —— 生产脚本请用包名。\n② 启动成功只代表 Intent 已投递，界面出来还要 /wait。\n③ 被系统冻结/停用的包会失败，返回里带包名便于核对。",
                ),
                e(
                    "launch-intent", "POST", "/launch-intent",
                    "用任意 Intent 启动：action / data / extras / categories / flags",
                    params = "action=<action> 或 pkg+cls；data=<Uri>；type=<MIME>；extras={...}；categories=[...]；flags=<int>；dry_run=true 只回将要发的 Intent 不真发",
                    body = "{\"action\":\"android.intent.action.VIEW\",\"data\":\"https://example.com\"}",
                    examples = listOf(
                        "dev api POST /launch-intent '{\"action\":\"android.intent.action.VIEW\",\"data\":\"tel:10086\"}'",
                    ),
                    limits = "① 这是通用出口：能干的事远超「打开 App」，用它之前想清楚目标 App 会怎么处理。\n② dry_run=true 只做解析与校验，用来确认参数拼对了没有。\n③ 部分 action 需要权限或签名，系统会直接拒绝（返回带异常信息）。",
                ),
                e(
                    "open-file", "POST", "/open-file",
                    "用系统默认应用打开一个文件（可指定 MIME）",
                    params = "path=<必填，绝对路径>；mime=<可选>",
                    body = "{\"path\":\"/sdcard/Download/a.pdf\"}",
                    examples = listOf(
                        "dev api POST /open-file '{\"path\":\"/sdcard/a.png\"}'",
                    ),
                    limits = "① Linux 模式下会先把容器内路径翻译成宿主路径（/dsh/… → 真实目录）。\n② 只负责「打开」，不提供读写/编辑 —— 编辑是 App 内 FileEditorActivity 的事。",
                ),
                e(
                    "ext/install", "POST", "/ext/install",
                    "安装/重装一个环境扩展（python / openjdk / rust / vim 等）",
                    params = "id=<必填扩展 id>；force=true 覆盖重装",
                    body = "{\"id\":\"python\",\"force\":false}",
                    examples = listOf(
                        "dev api POST /ext/install '{\"id\":\"python\"}'",
                    ),
                    limits = "① Linux 模式走容器包管理器，原生模式装到 App 私有目录；两种路径状态来源不同。\n② 安装是长动作，同步等待可能超过桥的 10 秒超时，失败时先看 /ext/check 的真实状态。\n③ 卸载另见 /ext/uninstall。",
                ),
                e(
                    "ext/uninstall", "POST", "/ext/uninstall",
                    "卸载环境扩展（删除文件与激活标记）",
                    params = "id=<必填扩展 id>",
                    body = "{\"id\":\"rust\"}",
                    examples = listOf(
                        "dev api POST /ext/uninstall '{\"id\":\"rust\"}'",
                    ),
                    limits = "① 引擎内的 bin/lib 软链要重启引擎才彻底消失，返回值带 needs_restart。\n② 已装扩展目录被删后，正在跑的进程仍持有文件句柄，属正常。",
                ),
                e(
                    "ext/check", "GET", "/ext/check",
                    "扩展健康检查：缺哪些可执行文件、哪些软链悬空、哪些目录不可读",
                    examples = listOf(
                        "dev api GET /ext/check",
                    ),
                    limits = "① 只检查已安装的扩展，未装的不在列表里。\n② broken 非空说明环境已坏（常见于用户手动删过目录），按返回的 binsMissing 重装对应扩展。",
                ),
                e(
                    "plugin/install", "POST", "/plugin/install",
                    "安装一个社区插件（pnpm 装到 profile）",
                    params = "package=<必填，npm 包名>",
                    body = "{\"package\":\"@zzerx/dsh-plugin-memory\"}",
                    examples = listOf(
                        "dev api POST /plugin/install '{\"package\":\"@zzerx/dsh-plugin-memory\"}'",
                    ),
                    limits = "① 异步执行，202 不代表装好；用 /plugin/killswitch 的状态确认。\n② 插件恢复/暂停期间会 409。\n③ 需要引擎可用；引擎没起来时返回 503。",
                ),
                e(
                    "plugin/uninstall", "POST", "/plugin/uninstall",
                    "卸载一个已装插件",
                    params = "package=<必填，npm 包名>",
                    body = "{\"package\":\"@zzerx/dsh-plugin-memory\"}",
                    examples = listOf(
                        "dev api POST /plugin/uninstall '{\"package\":\"@zzerx/dsh-plugin-memory\"}'",
                    ),
                    limits = "① pnpm store 锁坏掉时会自动 heal 并重试一次，仍失败会在返回里带原始输出。\n② 卸载后 profile 里的配置项不会自动清理。",
                ),
                e(
                    "plugin/killswitch", "GET|POST", "/plugin/killswitch",
                    "插件熔断开关：出问题时可一键停用全部第三方插件",
                    params = "GET 时 action=status；POST 时 action=status|enable|disable|enable-one|disable-one，enable-one/disable-one 需 package=<包名>",
                    body = "{\"action\":\"disable\"}",
                    examples = listOf(
                        "dev api GET '/plugin/killswitch?action=status'",
                    ),
                    limits = "① 停用期间插件安装会被拒绝（409），恢复中同样拒绝。\n② allow 列表用于豁免特定插件，不随 disable 清空。",
                ),
                e(
                    "repair/diagnose", "GET", "/repair/diagnose",
                    "引擎起不来时的结构化诊断（给 AI 读的 JSON，不是给用户看的页面）",
                    examples = listOf(
                        "dev api GET /repair/diagnose",
                    ),
                    limits = "① 与 /diag 分工：/diag 是给人看的自诊页，这个给机器读。\n② 它自己不修东西，修复动作在 /repair/apply。",
                ),
                e(
                    "repair/apply", "POST", "/repair/apply",
                    "按诊断结论执行修复（会改动 dsh-home / 引擎目录，需要 confirm）",
                    params = "kind=<必填修复项>；confirm=true（缺了会拒绝）",
                    body = "{\"kind\":\"reset-engine\",\"confirm\":true}",
                    examples = listOf(
                        "dev api POST /repair/apply '{\"kind\":\"…\",\"confirm\":true}'",
                    ),
                    limits = "① 破坏性：部分 kind 会重置引擎依赖或 profile，先跑 diagnose 看清原因。\n② 没有 confirm 一律 400，这是刻意的二次确认。",
                ),
                e(
                    "repair/full", "GET", "/repair/full",
                    "一键全面修复的**预览**：返回会执行哪些步骤、哪些需要先停引擎",
                    examples = listOf(
                        "dev api GET /repair/full",
                    ),
                    limits = "① 只读，不写盘也不动引擎；要不要真跑由调用方决定。\n② 与 /repair/apply 的分工：那条只做归因器列出的 9 种 kind，这条不看 cause，按固定顺序跑全部步骤。",
                ),
                e(
                    "repair/full", "POST", "/repair/full",
                    "一键全面修复：按固定顺序跑完全部步骤（属主/锁/日志/注册表/插件/扩展/孤儿/覆盖层），返回逐步结果",
                    body = "{\"confirm\":true}",
                    params = "confirm=true（必填）；skipSelfCheck=true 可省掉前后两次体检；includeReset=true 追加深度清理",
                    examples = listOf(
                        "dev api POST /repair/full '{\"confirm\":true}'",
                        "dev api POST /repair/full '{\"confirm\":true,\"skipSelfCheck\":true}'",
                    ),
                    limits = "① 派生性动作：会改磁盘、可能重启引擎，必须带 confirm。\n② workspace-registry / staged-tgz / pnpm / kill-switch 改的是引擎独占文件，引擎在跑时可能被它退出时覆盖。\n③ 每步自身幂等，重复跑不会越修越坏；失败返回 207 并逐条给原因。",
                ),
                e(
                    "local/status", "GET", "/local/status",
                    "本地小模型（嵌入/快速选择器）的就绪状态与统计",
                    examples = listOf(
                        "dev api GET /local/status",
                    ),
                    limits = "① modelReady=false 时语义检索会退到字符哈希，结果质量下降但不会报错。\n② stats 里的 exact/semantic/none 是命中来源计数，用来判断模型到底有没有被用上。",
                ),
                e(
                    "local/ensure", "POST", "/local/ensure",
                    "异步下载并启动本地模型（202 立即返回）",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /local/ensure",
                        "轮询 dev api GET /local/status",
                    ),
                    limits = "① 立即返回 202，不代表下载完；必须轮询 /local/status 的 modelReady。\n② 首次下载几十 MB，移动网络下要用户同意。",
                ),
                e(
                    "daemon/status", "GET", "/daemon/status",
                    "后台常驻任务（daemon）的当前状态：运行中 / 排队 / 需要人工介入",
                    examples = listOf(
                        "dev api GET /daemon/status",
                    ),
                    limits = "① 数据源是 \$DSH_HOME/tasks/*.json，文件被外部改动时会不一致。\n② needsHelp=true 表示任务卡住等人，此时不会自己继续。",
                ),
                e(
                    "daemon/stop", "POST", "/daemon/stop",
                    "请求停止所有运行中的后台任务（写 stop 标记，不是强杀）",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /daemon/stop",
                    ),
                    limits = "① 只是写停止标记，任务自己检查后才退出 —— 卡死的任务不会因此结束。\n② 与 /task/stop 不同：那个是叫停当前这次 AI 操作，这个是停后台任务队列。",
                ),
                e(
                    "loop/run", "POST", "/loop/run",
                    "本地循环执行器：按预算跑一轮「读屏→决策→动作」（不经过模型）",
                    params = "budgetMs=<总预算，默认 300000，范围 10000~600000>",
                    body = "{\"budgetMs\":60000}",
                    examples = listOf(
                        "dev api POST /loop/run '{\"budgetMs\":60000}'",
                    ),
                    limits = "① 引擎侧还有更短的 HTTP 超时，budgetMs 别超过它。\n② 这是给离线复刻/压测用的，正常任务请走 AI 决策。",
                ),
                e(
                    "interference", "GET", "/interference",
                    "用户干扰检测：AI 动作期间用户有没有动过屏幕",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "since=<epoch ms，只报这之后是否被干扰>",
                    examples = listOf(
                        "dev api GET '/interference?since=1700000000000'",
                    ),
                    limits = "① 判据是「用户触摸 / 窗口变化 与 AI 自身上报的动作时间差」，边界情况可能误判。\n② 不带 since 只回快照，不回「是否被干扰」。",
                ),
            )
        ),
)
