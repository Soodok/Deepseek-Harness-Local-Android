package app.dsh.mobile.engine.catalog

import app.dsh.mobile.engine.EndpointCatalog

/**
 * 端点声明工厂：把 [EndpointCatalog.Entry] 的构造收成一个短名，
 * 让目录数据文件能一行一条地写（178 条共用这一处默认值）。
 *
 * 只在 `catalog/` 包内使用；EndpointCatalog 本身不再持有它。
 */
internal fun e(
    id: String,
    method: String,
    path: String,
    summary: String,
    cap: String? = null,
    perm: String? = null,
    params: String? = null,
    body: String? = null,
    examples: List<String> = emptyList(),
    limits: String? = null,
) = EndpointCatalog.Entry(id, method, path, cap, perm, summary, params, body, examples, limits)
