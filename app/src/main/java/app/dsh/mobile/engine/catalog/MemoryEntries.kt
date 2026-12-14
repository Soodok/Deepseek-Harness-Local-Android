package app.dsh.mobile.engine.catalog

import app.dsh.mobile.engine.EndpointCatalog

/**
 * 桥端点目录的数据段：场景记忆 v1 / 记忆 v2 补充。
 *
 * 纯数据，无逻辑。新增端点只在对应分组里登记一次；
 * 一致性由 EndpointCatalog.verifyAgainst() 在启动时兜底，
 * 等价性由 EndpointCatalogGoldenTest 逐字段锁住。
 */
internal val memoryGroups: List<Triple<String, String, List<EndpointCatalog.Entry>>> = listOf(
        Triple(
            "场景记忆（v1）", "旧版记忆接口：存/查/转正/清空", listOf(
                e(
                    "memory/store", "POST", "/memory/store",
                    "存一条场景记忆（目标 + 计划 + 指纹，旧版 v1 接口）",
                    perm = "无障碍服务（DSH Screen Control）已启用（不给 dump 时需要读屏）",
                    params = "goal=<必填>；plan=<必填对象>；dump=<可选，不给则自动读屏>",
                    body = "{\"goal\":\"发消息\",\"plan\":{\"steps\":[]}}",
                    examples = listOf(
                        "dev api POST /memory/store '{\"goal\":\"发消息\",\"plan\":{}}'",
                    ),
                    limits = "① 这是 v1 接口，新代码请用 /memory/v2/upsert。\n② 存进去默认 pending，要 /memory/confirm 才转正。",
                ),
                e(
                    "memory/lookup", "POST", "/memory/lookup",
                    "按目标查场景记忆（旧版 v1）",
                    perm = "无障碍服务（DSH Screen Control）已启用（不给 dump 时需要读屏）",
                    params = "goal=<必填>；dump=<可选>",
                    body = "{\"goal\":\"发消息\"}",
                    examples = listOf(
                        "dev api POST /memory/lookup '{\"goal\":\"发消息\"}'",
                    ),
                    limits = "① 只返回相似度最高的一条，不返回候选列表（v2 的 /memory/v2/lookup 才有 limit）。\n② 相似度低时 hit=false，别把空当「没有记忆」—— 可能是阈值问题。",
                ),
                e(
                    "memory/confirm", "POST", "/memory/confirm",
                    "把 pending 的场景记忆转正（旧版 v1）",
                    params = "goal=<必填>",
                    body = "{\"goal\":\"发消息\"}",
                    examples = listOf(
                        "dev api POST /memory/confirm '{\"goal\":\"发消息\"}'",
                    ),
                    limits = "① 只按 goal 匹配，同名多个会一起转正。\n② 返回 promoted 数量与剩余 pending。",
                ),
                e(
                    "memory/list", "GET", "/memory/list",
                    "列出场景记忆（旧版 v1，含 pending 标记）",
                    examples = listOf(
                        "dev api GET /memory/list",
                    ),
                    limits = "① v1 与 v2 是两套存储，互不可见 —— 查不到时先确认用哪一套。\n② 新代码请用 /memory/v2/list。",
                ),
                e(
                    "memory/stats", "GET", "/memory/stats",
                    "场景记忆统计（旧版 v1）",
                    examples = listOf(
                        "dev api GET /memory/stats",
                    ),
                    limits = "① 只统计 v1 库；v2 的统计在 /memory/v2/stats。\n② 数字为 0 不代表坏，可能只是没学过。",
                ),
                e(
                    "memory/clear", "POST", "/memory/clear",
                    "清空场景记忆（旧版 v1，不可恢复）",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /memory/clear",
                    ),
                    limits = "① 不可恢复。\n② 只清 v1，不影响 v2 与轨迹。",
                ),
                e(
                    "memory/run", "POST", "/memory/run",
                    "按记忆执行一次回放（v1 入口，按 id 或按意图排序取第一条）",
                    perm = "无障碍服务（DSH Screen Control）已启用",
                    params = "id=<记忆 id> 或 intent=<目标>；fp=[...]；auto=<默认 true>",
                    body = "{\"intent\":\"发消息\",\"auto\":true}",
                    examples = listOf(
                        "dev api POST /memory/run '{\"intent\":\"发消息\"}'",
                    ),
                    limits = "① 回放有安全规则：锚点对不上就拒绝，不会盲点坐标。\n② 不带 id 时按意图排序取第一条，可能不是你想要的，务必先 /memory/v2/list 确认。\n③ 新代码请走 /memory/v2/learn + /memory/v2/upsert 那条链。",
                ),
            )
        ),
        Triple(
            "记忆 v2 补充", "统计 / 开关 / 编辑 / 学习 / 迁移", listOf(
                e(
                    "memory/v2/stats", "GET", "/memory/v2/stats",
                    "记忆 v2 统计：条数 / 命中情况 / 录制与自动学习开关",
                    examples = listOf(
                        "dev api GET /memory/v2/stats",
                    ),
                    limits = "① memories=0 是正常初始状态（还没学过任何操作）。\n② recordEnabled / autoLearn 两个开关可用 /memory/v2/config 改。",
                ),
                e(
                    "memory/v2/config", "POST", "/memory/v2/config",
                    "写记忆 v2 的两个开关（自动学习 / 轨迹录制）",
                    params = "autoLearn=true|false；recordEnabled=true|false",
                    body = "{\"autoLearn\":false}",
                    examples = listOf(
                        "dev api POST /memory/v2/config '{\"recordEnabled\":false}'",
                    ),
                    limits = "① 两个开关都能写也能回读 —— 只读会让设置页 Switch 弹回去。\n② 关掉 autoLearn 后已学到的条目不删除。",
                ),
                e(
                    "memory/v2/extend", "POST", "/memory/v2/extend",
                    "给已有记忆追加步骤（不新建条目）",
                    params = "id=<必填>；steps=[{action,targetText,expectAfter,bounds}]；note=<可选说明>",
                    body = "{\"id\":\"m_1\",\"steps\":[{\"action\":\"tap\",\"targetText\":\"发送\"}],\"note\":\"补一步\"}",
                    examples = listOf(
                        "dev api POST /memory/v2/extend '{\"id\":\"m_1\",\"steps\":[]}'",
                    ),
                    limits = "① steps 为空会 400（no steps to extend）。\n② 追加的步骤插在末尾，顺序错了要用 /memory/v2/patch 修单步。\n③ 会展版本号（rev），回滚用 /memory/v2/rollback。",
                ),
                e(
                    "memory/v2/fork", "POST", "/memory/v2/fork",
                    "从某条记忆分叉出新条目（改目标但复用前面步骤）",
                    params = "id=<必填>；intent=<必填，新目标>；fromStep=<分叉点，默认 -1 全部>；title=<新标题>",
                    body = "{\"id\":\"m_1\",\"fromStep\":3,\"intent\":\"发图片\"}",
                    examples = listOf(
                        "dev api POST /memory/v2/fork '{\"id\":\"m_1\",\"intent\":\"发图片\"}'",
                    ),
                    limits = "① id 与 intent 都必填，缺一即 400。\n② 分叉后两条记忆互不影响。\n③ 指纹不继承，分叉项第一次用必然要重新校核。",
                ),
                e(
                    "memory/v2/rollback", "POST", "/memory/v2/rollback",
                    "回滚到某个历史版本",
                    params = "id=<必填>；rev=<目标版本，默认 -1 即上一版>",
                    body = "{\"id\":\"m_1\",\"rev\":2}",
                    examples = listOf(
                        "dev api POST /memory/v2/rollback '{\"id\":\"m_1\"}'",
                    ),
                    limits = "① 回滚是新建一个版本而不是删除历史，rev 会继续增长。\n② id 或 rev 不存在时 404。",
                ),
                e(
                    "memory/v2/learn", "POST", "/memory/v2/learn",
                    "从一条轨迹学成一条记忆（轨迹 → 可复用步骤）",
                    params = "traceId=<必填>；intent=<可选，默认用轨迹 goal>；title=<可选>",
                    body = "{\"traceId\":\"tr_123\"}",
                    examples = listOf(
                        "dev api POST /memory/v2/learn '{\"traceId\":\"tr_123\"}'",
                    ),
                    limits = "① 剪枝后无步骤或含不可回放步骤时返回 409 rejected 并带原因 —— 这是质量门，不是网络错误。\n② 输入类步骤不会带文本。\n③ 学到的是 pending 条目，转正看 /memory/v2/state。",
                ),
                e(
                    "memory/v2/migrate", "POST", "/memory/v2/migrate",
                    "把 v1 场景记忆迁移成 v2 条目",
                    body = "{}",
                    examples = listOf(
                        "dev api POST /memory/v2/migrate",
                    ),
                    limits = "① 幂等：已迁过的不会重复，返回 migrated 条数。\n② v1 原库不删除，迁移后可继续读。",
                ),
            )
        ),
)
