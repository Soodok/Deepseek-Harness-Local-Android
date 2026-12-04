package app.dsh.mobile

import android.app.Activity
import android.content.DialogInterface
import android.graphics.Typeface
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import app.dsh.mobile.engine.InstallErrorSummary
import app.dsh.mobile.engine.PluginCenter
import app.dsh.mobile.engine.PluginKillSwitch
import app.dsh.mobile.engine.PluginMarket
import app.dsh.mobile.engine.PluginMarket.Compat
import app.dsh.mobile.engine.PluginMarket.Entry
import com.google.android.material.button.MaterialButton
import com.google.android.material.textfield.TextInputEditText

/**
 * 插件中心（v1.4.21 重写）。
 *
 * ## 为什么要重写
 *
 * 旧版（v1.2.117–v1.4.20）只有一个 npm 搜索列表：没有「已安装」视图，看不到
 * 版本/体积/作者，不能排序、不能检查更新、点进去也没有详情——社区反馈「太简单」。
 * 参考开源项目 DSHA（DSH-APP/DSHA）的插件中心形态后重做：
 *
 *  · **双标签**：市场（浏览/搜索/安装）· 已安装（管理/更新/卸载）；
 *  · **富卡片**：「推荐」角标、名称、版本（可升级时显示 `v1 → v2`）、体积、
 *    作者、兼容性分级徽标（纯 JS / 需原生 / 引擎 fork / 未验证）、描述、
 *    以及升级时的高亮操作按钮；
 *  · **排序**：名称 / 最近更新 / 下载量 / 体积；
 *  · **检查更新**：一次性查全部已装插件的最新版本，汇总提示；
 *  · **详情弹窗**：完整描述、仓库、体积、兼容性判断依据（为什么装不了）；
 *  · 输入即搜（300ms 防抖）、下拉刷新按钮、空态与错误态提示。
 *
 * ## 保留的已验证行为（不要回退）
 *  - 装/卸串行化（[PluginCenter] 单线程执行器）；
 *  - **精确版本**安装与升级（pnpm 12 下 `add pkg`/`@latest`/`update` 全部无效，
 *    只有 `add pkg@<精确版本>` 会真正换版本——v1.4.18 实测）；
 *  - 装前原生模块预检 + 风险确认（[NativePluginCheck]）；
 *  - 按钮状态防抖与视图存活检查（预检期间可能已离开页面）。
 */
class PluginStoreActivity : ThemedActivity() {
    /** 属于设置体系：启用「设置页背景图」（见 ThemedActivity.usesSettingsBackground）。 */
    override val usesSettingsBackground: Boolean get() = true


    /** 与其余页面一致，按应用内语言偏好包装 Context */
    override fun attachBaseContext(newBase: android.content.Context) {
        super.attachBaseContext(LocaleHelper.wrap(newBase))
    }

    private lateinit var container: LinearLayout
    private lateinit var listScroll: android.widget.ScrollView
    private lateinit var tvSubtitle: TextView
    private lateinit var etSearch: TextInputEditText
    private lateinit var btnClear: MaterialButton
    private lateinit var btnTabMarket: TextView
    private lateinit var btnTabInstalled: TextView
    private lateinit var btnSort: TextView
    private lateinit var btnCheckUpdates: TextView
    private val dp by lazy { resources.displayMetrics.density }

    /** 当前标签：true = 市场，false = 已安装 */
    private var onMarket = true

    /** 市场结果 / 已安装清单（两份数据分开缓存，切标签不重拉） */
    private var marketEntries: List<Entry> = emptyList()
    private var installedEntries: List<Entry> = emptyList()

    /** 已安装实际版本（升级判断的唯一事实来源） */
    private var installedVer: Map<String, String> = emptyMap()

    private var sortMode = PluginMarket.Sort.NAME_ASC

    /** 当前分类筛选（空 = 全部）；目录来自 dsh-market 的 23 个分类 */
    private var selectedCategory: String = ""

    private lateinit var categoryChips: LinearLayout
    private var loading = false
    private var lastError: String? = null

    /** 增量渲染状态（v1.4.30，issue #62）：已渲染行数 / 待追加的剩余结果 / 滚动监听是否已挂 */
    private var shownRows = 0
    private var pendingRows: List<Entry> = emptyList()
    private var loadMoreHooked = false

    /** 当前显示的排序/筛选状态是否已应用到列表（避免每次重渲染都重排） */
    private val searchHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val searchRun = Runnable { reload(verbose = false) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        OrientationPrefs.applyToSettingsPage(this)
        setContentView(R.layout.activity_plugin_store)
        findViewById<MaxWidthLinearLayout>(R.id.pluginStoreBody).maxWidthDp =
            STORE_CONTENT_MAX_WIDTH_DP

        container = findViewById(R.id.listContainer)
        listScroll = findViewById(R.id.listScroll)
        tvSubtitle = findViewById(R.id.tvSubtitle)
        etSearch = findViewById(R.id.etSearch)
        btnTabMarket = findViewById(R.id.btnTabMarket)
        btnTabInstalled = findViewById(R.id.btnTabInstalled)
        btnSort = findViewById(R.id.btnSort)
        btnCheckUpdates = findViewById(R.id.btnCheckUpdates)
        findViewById<com.google.android.material.appbar.MaterialToolbar>(R.id.toolbar).setNavigationOnClickListener { finish() }

        btnSort.text = getString(sortMode.labelRes)
        categoryChips = findViewById(R.id.categoryChips)
        btnTabMarket.setOnClickListener { switchTab(true) }
        btnTabInstalled.setOnClickListener { switchTab(false) }
        btnSort.setOnClickListener { showSortDialog() }
        btnCheckUpdates.setOnClickListener { checkUpdates() }

        // v1.4.27：应急总开关生效时的常驻提示（点一下直接恢复）
        val killBanner = findViewById<TextView>(R.id.tvKillBanner)
        killBanner.setOnClickListener {
            val outcome = PluginKillSwitch.requestEnable(this)
            if (!outcome.ok) {
                android.widget.Toast.makeText(
                    this,
                    getString(R.string.plugin_kill_failed, outcome.message),
                    android.widget.Toast.LENGTH_LONG,
                ).show()
                return@setOnClickListener
            }
            android.widget.Toast.makeText(
                this, getString(R.string.plugin_kill_restarting), android.widget.Toast.LENGTH_SHORT,
            ).show()
            (application as DshApp).supervisor.restart()
            refreshKillBanner()
        }
        refreshKillBanner()

        btnClear = findViewById(R.id.btnClear)
        btnClear.setOnClickListener {
            etSearch.setText("")
            btnClear.visibility = View.GONE
            hideKeyboard()
            reload(verbose = false)
        }
        etSearch.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_SEARCH) {
                hideKeyboard()
                reload(verbose = false)
            }
            true
        }
        etSearch.addTextChangedListener(object : android.text.TextWatcher {
            override fun afterTextChanged(s: android.text.Editable?) {
                btnClear.visibility = if (s.isNullOrBlank()) View.GONE else View.VISIBLE
                searchHandler.removeCallbacks(searchRun)
                searchHandler.postDelayed(searchRun, 300)
            }
            override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
        })

        // 从桌宠设置页跳过来时预填搜索词（v1.4.19，如 dsh-pet-bridge）
        val initialQuery = intent.getStringExtra(EXTRA_QUERY).orEmpty().trim()
        if (initialQuery.isNotBlank()) {
            etSearch.setText(initialQuery)
            etSearch.setSelection(initialQuery.length)
        }
        buildCategoryChips()
        reload(verbose = true)
    }

    /** 构建分类筛选条：「全部」+ 目录里的 23 个分类 */
    private fun buildCategoryChips() {
        categoryChips.removeAllViews()
        val cats = PluginMarket.categories(this)
        val items = listOf("" to getString(R.string.plugin_category_all)) +
            cats.map { it.first to it.second }
        chipIds = items.map { it.first }
        val d: (Int) -> Int = { dp(it) }
        items.forEach { (id, label) ->
            val tv = TextView(this).apply {
                text = label
                textSize = 14f
                // v1.5.0：修「筛选选项大小不对」。两个根因叠在一起：
                //  ① minHeight=48dp、水平 padding 只有 12dp，两字标签（「全部」）宽度
                //     恰好也≈48dp；而 Accent.filledDrawable() 传的 cornerRadius 是 999f
                //     且单位是 **px** 不是 dp，被 GradientDrawable clamp 到 min(w,h)/2
                //     后，宽高相等的「全部」就成了**正圆**，长标签却被压成长椭圆。
                //  ② 字号 12sp 偏小、最小宽度没兜底，短标签比长标签"胖"一圈。
                // 现在：高度固定 48dp（保住点击区下限）、最小宽度 88dp、水平 padding
                // 16dp、字号 14sp —— 任何标签宽高比都 ≥1.8，统一成同一种胶囊。
                minHeight = d(48)
                minWidth = d(88)
                gravity = Gravity.CENTER
                setPadding(d(16), 0, d(16), 0)
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    d(48),
                ).apply { marginEnd = d(8) }
                isClickable = true
                isFocusable = true
                setOnClickListener {
                    if (selectedCategory == id) return@setOnClickListener
                    selectedCategory = id
                    refreshChipStyles()
                    // v1.4.28（issue #58）：分类切换只在**本地**重过滤，不再走
                    // reload(verbose=true) 重新读目录——连点会堆积后台线程 + 反复
                    // 解析 1.7MB 目录，主线程被拖住后健康看门狗误判引擎失联并重启。
                    rebuildChipsForCategory()
                }
            }
            categoryChips.addView(tv)
        }
        refreshChipStyles()
    }

    /** 分类 id 列表（与 chip 顺序一致：第 0 个是「全部」= 空串） */
    private var chipIds: List<String> = emptyList()

    /**
     * 分类切换后的本地重过滤（v1.4.28，issue #58）。
     *
     * 目录与分类都已缓存，这里全部在内存里完成：过滤 → 排序 → 渲染。
     * 不碰网络、不读 assets，连点也不会堆积。
     */
    private fun rebuildChipsForCategory() {
        if (marketEntries.isEmpty()) { reload(verbose = true); return }
        render()
    }

    /** 选中的分类用实心强调色，其余描边 */
    private fun refreshChipStyles() {
        val accent = dshColor(R.attr.dshAccent, R.color.accent)
        val onAccent = dshColor(R.attr.dshOnAccent, R.color.on_accent)
        for (i in 0 until categoryChips.childCount) {
            val tv = categoryChips.getChildAt(i) as? TextView ?: continue
            val id = chipIds.getOrElse(i) { "" }
            // 显式给 24dp 圆角（= 48dp 高的一半，必然是胶囊）。
            // 不能靠默认值 999f：那是 **px**，会被 clamp，且不同绘制路径下
            // 曾实测出现"选中是胶囊、未选中是方角"的不一致。
            // 直接构造 GradientDrawable：Accent 的工厂传的是「像素圆角」，
            // 在部分密度下被 clamp 后会退化成方角（实测未选中胶囊是直角矩形）。
            // 这里显式给 24dp＝48dp 高的一半，必然是胶囊。
            val r = dp(24).toFloat()
            val bg = android.graphics.drawable.GradientDrawable().apply {
                shape = android.graphics.drawable.GradientDrawable.RECTANGLE
                cornerRadius = r
                if (id == selectedCategory) {
                    setColor(accent)
                } else {
                    setColor(0x00000000)
                    setStroke(dp(1).coerceAtLeast(1), accent)
                }
            }
            tv.background = bg
            tv.setTextColor(if (id == selectedCategory) onAccent else accent)
        }
    }

    private fun dp(v: Int): Int = (v * dp).toInt()

    private fun hideKeyboard() {
        (getSystemService(INPUT_METHOD_SERVICE) as? InputMethodManager)
            ?.hideSoftInputFromWindow(etSearch.windowToken, 0)
    }

    // ───────────────────────────────────────────────────────────────────
    // 数据加载
    // ───────────────────────────────────────────────────────────────────

    /**
     * 重载当前标签。
     * @param verbose true 时总是重新拉网络（下拉/切标签/首次进入）；
     *                false 时若结果已在内存则只重渲染（输入防抖不能每次都发请求）
     */
    private fun reload(verbose: Boolean) {
        installedVer = runCatching { PluginCenter.installedVersions(this) }.getOrDefault(emptyMap())
        if (onMarket) loadMarket(verbose) else loadInstalled(verbose)
    }

    /**
     * 记住「刚装好一个包」，**不动布局**（v1.4.69）。
     *
     * 成功回调原先调 `reload(verbose = true)` 整页重灌，副作用是
     * `container.removeAllViews()` 把 ScrollView 的滚动位置也归零 ——
     * 用户在列表中段装完的包被顶出视野，眼前全是未装的条目，看起来像
     * 「装完又提示可以安装」，于是重复点击。这里只更新内存里的两张表，
     * 让后续任何一次重渲染（下拉/切标签/搜索）都带上最新状态，
     * 当前这一屏保持原位。
     *
     * @param pkg 刚装好的包名
     */
    private fun rememberInstalled(pkg: String) {
        val realVer = runCatching {
            java.io.File(
                app.dsh.mobile.engine.EngineConfig.dshHome(this),
                "profiles/web/node_modules/$pkg/package.json",
            ).takeIf { it.isFile }?.let {
                org.json.JSONObject(it.readText()).optString("version", "")
            }
        }.getOrNull().orEmpty()
        if (realVer.isNotBlank()) {
            installedVer = installedVer + (pkg to realVer)
        }
        val ver = installedVer[pkg].orEmpty()
        // 市场列表：把已装标记与版本写进去（isInstalled 由 installedVer 决定）
        if (marketEntries.isNotEmpty()) {
            marketEntries = marketEntries.map { e ->
                if (e.pkg == pkg) e.copy(installedVer = ver.ifBlank { "0" }) else e
            }
        }
        // 已安装列表：装上后要能看到它，重新拉本地清单（纯本地 IO，不联网、不重排当前屏）
        if (!onMarket) installedEntries = emptyList()
    }

    private fun loadMarket(force: Boolean) {
        val query = etSearch.text?.toString().orEmpty().trim()
        if (!force && query.isBlank() && marketEntries.isNotEmpty()) {
            render()
            return
        }
        loading = true
        lastError = null
        showLoadingState()
        PluginMarket.browse(this, query, "", installedVer, checkCompat = false) { entries, err ->
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                loading = false
                lastError = err
                marketEntries = entries
                render()
            }
        }
    }

    private fun loadInstalled(force: Boolean) {
        if (!force && installedEntries.isNotEmpty()) {
            render()
            return
        }
        loading = true
        lastError = null
        showLoadingState()
        PluginMarket.installed(this, checkUpdates = true) { entries, err ->
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                loading = false
                lastError = err
                installedEntries = entries
                render()
                reportUpdates(entries)
            }
        }
    }

    private fun showLoadingState() {
        container.removeAllViews()
        tvSubtitle.text = getString(R.string.plugin_searching)
        container.addView(hint(getString(R.string.plugin_searching)))
    }

    private fun switchTab(market: Boolean) {
        if (onMarket == market) return
        onMarket = market
        hideKeyboard()
        etSearch.clearFocus()
        // 标签样式：选中蓝色加粗，未选中灰色
        btnTabMarket.setTextColor(if (market) Accent.current(this@PluginStoreActivity).argb else dshColor(R.attr.dshTextMuted, R.color.text_muted))
        btnTabMarket.setTypeface(null, if (market) Typeface.BOLD else Typeface.NORMAL)
        btnTabInstalled.setTextColor(if (!market) Accent.current(this@PluginStoreActivity).argb else dshColor(R.attr.dshTextMuted, R.color.text_muted))
        btnTabInstalled.setTypeface(null, if (!market) Typeface.BOLD else Typeface.NORMAL)
        findViewById<View>(R.id.searchRow).visibility = if (market) View.VISIBLE else View.GONE
        btnCheckUpdates.visibility = if (market) View.GONE else View.VISIBLE
        reload(verbose = true)
        findViewById<View>(R.id.listContainer).post { /* 列表从顶部开始 */ }
    }

    // ───────────────────────────────────────────────────────────────────
    // 渲染
    // ───────────────────────────────────────────────────────────────────

    private fun render() {
        container.removeAllViews()
        shownRows = 0
        pendingRows = emptyList()
        val source = if (onMarket) marketEntries else installedEntries
        // v1.4.28：分类筛选在本地做（目录已缓存），避免每次切分类都重新拉目录
        val byCategory = if (onMarket && selectedCategory.isNotBlank()) {
            source.filter { it.category == selectedCategory }
        } else source
        val filtered = PluginMarket.filter(byCategory, etSearch.text?.toString().orEmpty(), onlyInstalled = !onMarket)
        val sorted = PluginMarket.sort(filtered, sortMode)

        tvSubtitle.text = when {
            loading -> getString(R.string.plugin_searching)
            lastError != null && source.isEmpty() -> getString(R.string.plugin_search_fail)
            else -> buildString {
                append(getString(if (onMarket) R.string.plugin_center_sub else R.string.plugin_tab_installed))
                append(" · ")
                append(sorted.size)
            }
        }
        // 失败提示只保留一条：subtitle 已说明搜索失败，列表内不再重复插 hint（实测两条重叠）
        val failed = lastError != null && source.isEmpty()
        if (sorted.isEmpty() && !loading) {
            container.addView(
                hint(
                    when {
                        failed -> getString(R.string.plugin_search_fail)
                        !onMarket -> getString(R.string.plugin_none_installed)
                        !etSearch.text.isNullOrBlank() -> getString(R.string.plugin_search_none)
                        else -> getString(R.string.plugin_empty)
                    }
                )
            )
            return
        }
        // 市场里已安装的排后面（用户更关心可装的），已安装标签按名称排
        val ordered = if (onMarket) sorted.sortedBy { it.isInstalled } else sorted
        // v1.4.30（issue #62）：**绝不能一次性渲染完**。
        // 目录有 3540 个插件，每行约 6 个嵌套 View → 两万多个 View 塞进一个
        // ScrollView（没有视图回收）→ 主线程 OOM/ANR → 进程被杀 → 引擎看门狗
        // 误判「引擎异常退出」并重启。用户感知就是「一搜索就卡崩重启」。
        // 改为首屏渲染 RENDER_PAGE 条，滚到底再追加下一批。
        pendingRows = ordered
        appendNextPage()
        setupLoadMore()
    }

    /**
     * 追加下一批结果。
     *
     * 每批只建 [RENDER_PAGE] 个行视图，把单次主线程工作量压到毫秒级；
     * 剩余条目留在 [pendingRows] 里等滚动触发。
     */
    private fun appendNextPage() {
        if (pendingRows.isEmpty()) return
        val end = minOf(shownRows + RENDER_PAGE, pendingRows.size)
        for (i in shownRows until end) {
            container.addView(pluginRow(pendingRows[i]))
        }
        shownRows = end
        if (shownRows >= pendingRows.size) pendingRows = emptyList()
    }

    /** 滚到接近底部时补充下一批（幂等；重复安装监听器由标志位挡住） */
    private fun setupLoadMore() {
        if (loadMoreHooked) return
        loadMoreHooked = true
        listScroll.setOnScrollChangeListener { _, _, scrollY, _, _ ->
            if (pendingRows.isEmpty()) return@setOnScrollChangeListener
            val child = listScroll.getChildAt(0) ?: return@setOnScrollChangeListener
            // 距底部不足一屏时追加，避免用户看到明显停顿
            if (child.height - (scrollY + listScroll.height) < listScroll.height) {
                appendNextPage()
            }
        }
    }

    private fun hint(text: String): TextView = TextView(this).apply {
        this.text = text
        setTextColor(dshColor(R.attr.dshTextSecondary, R.color.text_secondary))
        textSize = 14f
        gravity = Gravity.CENTER
        setPadding(0, dp(30), 0, dp(10))
    }

    /** 插件卡片：名称 + 角标 / 元信息行 / 描述 / 兼容性徽标 / 操作按钮 */
    private fun pluginRow(e: Entry): LinearLayout {
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundResource(R.drawable.bg_card)
            setPadding(dp(16), dp(14), dp(16), dp(14))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(10) }
            isClickable = true
        }

        // ── 第一行：名称 + 「推荐」角标 + 右侧操作按钮 ──
        val headRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val nameCol = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        nameCol.addView(TextView(this).apply {
            text = e.name
            setTextColor(dshColor(R.attr.dshTextPrimary, R.color.text_primary))
            textSize = 15f
            setTypeface(null, Typeface.BOLD)
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
        })
        if (e.official) {
            nameCol.addView(TextView(this).apply {
                text = getString(R.string.plugin_official)
                setTextColor(Accent.current(this@PluginStoreActivity).argb)
                textSize = 10f
                setPadding(dp(6), dp(1), dp(6), dp(1))
                setBackgroundResource(R.drawable.bg_icon_chip_soft)
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { marginStart = dp(8) }
            })
        }
        headRow.addView(nameCol)

        val btn = actionButton(e)
        headRow.addView(btn)
        // v1.4.28：停用期间给第三方插件一个「单独启用/再停用」白名单入口
        killSwitchChip(e)?.let { headRow.addView(it) }
        card.addView(headRow)

        // ── 第二行：版本 / 体积 / 作者 ──
        e.metaLine().takeIf { it.isNotBlank() }?.let { meta ->
            card.addView(TextView(this).apply {
                text = meta
                setTextColor(if (e.hasUpdate) dshColor(R.attr.dshWarning, R.color.warning) else dshColor(R.attr.dshTextSecondary, R.color.text_secondary))
                textSize = 11f
                setPadding(0, dp(4), 0, 0)
            })
        }

        // ── 第三行：描述 ──
        if (e.desc.isNotBlank()) {
            card.addView(TextView(this).apply {
                text = e.desc
                setTextColor(dshColor(R.attr.dshTextSecondary, R.color.text_secondary))
                textSize = 12f
                maxLines = 2
                ellipsize = android.text.TextUtils.TruncateAt.END
                setPadding(0, dp(6), 0, 0)
            })
        }

        // ── 第四行：兼容性徽标（只在非纯 JS 时显示，避免每行都加噪音）──
        compatBadge(e)?.let { card.addView(it) }

        // 点卡片 = 详情
        card.setOnClickListener { showDetail(e) }
        return card
    }

    private fun compatBadge(e: Entry): TextView? {
        val (label, color) = when (e.compat) {
            Compat.PURE_JS -> return null   // 纯 JS 是常态，不加徽标
            Compat.NEEDS_NATIVE -> getString(R.string.plugin_compat_native) to dshColor(R.attr.dshDanger, R.color.danger)
            Compat.ENGINE_FORK -> getString(R.string.plugin_compat_fork) to dshColor(R.attr.dshDanger, R.color.danger)
            Compat.UNKNOWN -> getString(R.string.plugin_compat_unknown) to dshColor(R.attr.dshTextSecondary, R.color.text_secondary)
            // issue #66：不是插件坏，是我们内置引擎落后于 npm next 线
            Compat.ENGINE_TOO_OLD -> getString(R.string.plugin_compat_engine_old) to dshColor(R.attr.dshWarning, R.color.warning)
        }
        return TextView(this).apply {
            text = "⚠ $label"
            setTextColor(color)
            textSize = 11f
            setPadding(0, dp(6), 0, 0)
        }
    }

    /**
     * 停用期间的「单独启用/再停用」白名单徽标（v1.4.28）。
     * 只在「已安装」页、总开关生效、且该插件确实被停用时显示：
     * 未启用的第三方包显示「启用」，已在白名单的显示「再停用」。
     */
    private fun killSwitchChip(e: Entry): TextView? {
        val st = runCatching { PluginKillSwitch.status(this) }.getOrNull() ?: return null
        if (!st.active || !st.disabled.contains(e.pkg)) return null
        if (!app.dsh.mobile.engine.PluginRecovery.isUserBundle(e.pkg)) return null
        val enabled = st.allow.contains(e.pkg)
        return TextView(this).apply {
            text = getString(
                if (enabled) R.string.plugin_kill_disable_one else R.string.plugin_kill_enable_one,
            )
            textSize = 13f
            gravity = Gravity.CENTER
            minWidth = dp(52)
             minHeight = dp(48)
            setPadding(dp(12), dp(6), dp(12), dp(6))
            setBackgroundResource(R.drawable.bg_btn_outline)
            setTextColor(if (enabled) dshColor(R.attr.dshSuccess, R.color.success) else Accent.current(this@PluginStoreActivity).argb)
            isClickable = true
            isFocusable = true
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { marginStart = dp(8) }
            setOnClickListener {
                val outcome =
                    if (enabled) PluginKillSwitch.requestDisableOne(this@PluginStoreActivity, e.pkg)
                    else PluginKillSwitch.requestEnableOne(this@PluginStoreActivity, e.pkg)
                if (!outcome.ok) {
                    android.widget.Toast.makeText(
                        this@PluginStoreActivity,
                        getString(R.string.plugin_kill_failed, outcome.message),
                        android.widget.Toast.LENGTH_LONG,
                    ).show()
                    return@setOnClickListener
                }
                android.widget.Toast.makeText(
                    this@PluginStoreActivity,
                    getString(
                        if (enabled) R.string.plugin_kill_disable_one_toast
                        else R.string.plugin_kill_enable_one_toast,
                        e.name,
                    ),
                    android.widget.Toast.LENGTH_SHORT,
                ).show()
                (application as DshApp).supervisor.restart()
                render()
            }
        }
    }

    /** 右侧按钮：安装 / 升级 / 已安装（可点卸载） */
    private fun actionButton(e: Entry): TextView {
        val btn = TextView(this).apply {
            textSize = 13f
            gravity = Gravity.CENTER
            minWidth = dp(64)
             minHeight = dp(48)
            setPadding(dp(14), dp(6), dp(14), dp(6))
            setBackgroundResource(R.drawable.bg_btn_outline)
            isClickable = true
            isFocusable = true
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { marginStart = dp(12) }
        }
        when {
            !e.isInstalled -> {
                btn.text = getString(R.string.plugin_install)
                btn.setTextColor(Accent.current(this@PluginStoreActivity).argb)
                btn.setOnClickListener {
                    // v1.4.52: 裸包名安装。市场条目的 version 是构建期内置目录
                    // 快照，装 `pkg@快照` 会把新用户钉死在旧版（pet-bridge 快照
                    // 0.3.1 / registry 0.3.3 实测）。未安装时 `add <pkg>` 由
                    // registry 解析 latest（lockfile skip 只发生在包已装时）；
                    // 精确版本语义只保留给升级按钮（e.version 已改为镜像 latest）。
                    runInstall(e.pkg, btn, e.pkg)
                }
            }
            e.hasUpdate -> {
                // 精确版本升级：pnpm 12 下 add pkg / @latest / update 全部无效（v1.4.18 实测）
                btn.text = getString(R.string.plugin_upgrade)
                btn.setTextColor(dshColor(R.attr.dshWarning, R.color.warning))
                btn.setText(getString(R.string.plugin_upgrade) + " → ${e.version}")
                btn.setOnClickListener {
                    runInstall("${e.pkg}@${e.version}", btn, e.pkg)
                }
            }
            else -> {
                btn.text = getString(R.string.plugin_installed)
                btn.setTextColor(dshColor(R.attr.dshSuccess, R.color.success))
                btn.setOnClickListener { confirmUninstall(e.pkg, btn) }
            }
        }
        return btn
    }

    // ───────────────────────────────────────────────────────────────────
    // 详情
    // ───────────────────────────────────────────────────────────────────

    private fun showDetail(e: Entry) {
        hideKeyboard()
        val body = StringBuilder()
        if (e.desc.isNotBlank()) body.append(e.desc).append("\n\n")
        body.append(getString(R.string.plugin_detail_title)).append(": ").append(e.pkg).append('\n')
        if (e.installedVer != null) {
            body.append("v").append(e.installedVer)
            if (e.hasUpdate) body.append(" → v").append(e.version)
            body.append('\n')
        } else if (e.version.isNotBlank()) {
            body.append("v").append(e.version).append('\n')
        }
        if (e.author.isNotBlank()) body.append(e.author).append('\n')
        if (e.repo.isNotBlank()) body.append(getString(R.string.plugin_detail_repo))
            .append(": ").append(e.repo).append('\n')

        val dialog = com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(e.name)
            .setMessage(body.toString().trim())
            .setPositiveButton(android.R.string.ok, null)
            .setNeutralButton(R.string.plugin_detail_compat, null)
            .create()

        dialog.setOnShowListener {
            // 中性按钮：拉完整 manifest（体积/仓库/全部版本）+ 兼容性判断依据
            dialog.getButton(DialogInterface.BUTTON_NEUTRAL).setOnClickListener {
                dialog.setMessage(getString(R.string.plugin_loading_detail))
                PluginMarket.detail(e.pkg) { full, err ->
                    runOnUiThread {
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        val merged = full ?: e
                        val sb = StringBuilder()
                        sb.append(merged.desc.ifBlank { e.desc }).append("\n\n")
                        sb.append(getString(R.string.plugin_detail_size)).append(": ")
                        sb.append(PluginMarket.humanSize(merged.unpackedSize).ifBlank { "?" }).append('\n')
                        if (merged.repo.isNotBlank()) {
                            sb.append(getString(R.string.plugin_detail_repo)).append(": ")
                                .append(merged.repo).append('\n')
                        }
                        sb.append(getString(R.string.plugin_detail_compat)).append(": ")
                        sb.append(
                            when (merged.compat) {
                                Compat.PURE_JS -> getString(R.string.plugin_compat_pure)
                                Compat.NEEDS_NATIVE -> getString(R.string.plugin_compat_native)
                                Compat.ENGINE_FORK -> getString(R.string.plugin_compat_fork)
                                Compat.UNKNOWN -> getString(R.string.plugin_compat_unknown)
                                Compat.ENGINE_TOO_OLD -> getString(R.string.plugin_compat_engine_old)
                            }
                        )
                        if (merged.compatReasons.isNotEmpty()) {
                            sb.append('\n').append(getString(R.string.plugin_detail_reasons)).append(":\n")
                            merged.compatReasons.forEach { sb.append("• ").append(it).append('\n') }
                        }
                        if (err != null) sb.append("\n(").append(err).append(')')
                        dialog.setMessage(sb.toString().trim())
                        dialog.getButton(DialogInterface.BUTTON_NEUTRAL).isEnabled = false
                    }
                }
            }
        }
        dialog.show()
    }

    // ───────────────────────────────────────────────────────────────────
    // 排序 / 检查更新
    // ───────────────────────────────────────────────────────────────────

    private fun showSortDialog() {
        val modes = PluginMarket.Sort.entries
        val labels = modes.map { getString(it.labelRes) }.toTypedArray()
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(R.string.plugin_sort_title)
            .setSingleChoiceItems(labels, modes.indexOf(sortMode)) { d, which ->
                sortMode = modes[which]
                btnSort.text = getString(sortMode.labelRes)
                d.dismiss()
                render()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun checkUpdates() {
        if (loading) return
        loading = true
        loadInstalled(force = true)
        // loadInstalled 里已带 checkUpdates=true，完成后按结果汇总
        tvSubtitle.text = getString(R.string.plugin_searching)
    }

    /** 已安装标签渲染完后调用：汇总可更新数量 */
    private fun reportUpdates(entries: List<Entry>) {
        val n = entries.count { it.hasUpdate }
        android.widget.Toast.makeText(
            this,
            if (n > 0) getString(R.string.plugin_updates_found, n)
            else getString(R.string.plugin_updates_none),
            android.widget.Toast.LENGTH_SHORT,
        ).show()
    }

    // ───────────────────────────────────────────────────────────────────
    // 安装 / 卸载（保留 v1.4.15–v1.4.18 已验证的全部行为）
    // ───────────────────────────────────────────────────────────────────

    override fun onResume() {
        super.onResume()
        // 从外观页返回时偏好可能已变（开关/朝向），重新对齐一次；值未变时是空操作
        OrientationPrefs.applyToSettingsPage(this)
        refreshKillBanner()
    }

    /** 应急总开关生效时把提示条露出来；恢复后立即收起（v1.4.27） */
    private fun refreshKillBanner() {
        val banner = findViewById<TextView>(R.id.tvKillBanner) ?: return
        val active = runCatching { PluginKillSwitch.isActive(this) }.getOrDefault(false)
        banner.visibility = if (active) View.VISIBLE else View.GONE
    }

    /** 安装看门狗 token：回调正常到达就置 null，超时兜底会检查它。 */
    private var installWatchdog: Any? = null

    private fun runInstall(pkg: String, btn: TextView, basePkg: String) {
        btn.text = getString(R.string.plugin_checking)
        btn.isEnabled = false
        Thread({
            val r = runCatching { app.dsh.mobile.engine.NativePluginCheck.check(pkg) }
                .getOrElse { app.dsh.mobile.engine.NativePluginCheck.Result.Unknown(it.message ?: "check failed") }
            runOnUiThread {
                btn.isEnabled = true
                when (r) {
                    is app.dsh.mobile.engine.NativePluginCheck.Result.PureJs -> doInstall(pkg, btn, basePkg)
                    // issue #66：引擎版本不够，装上也跑不起来。这里直接说清楚
                    // 「不是插件坏了，是内置引擎旧了」，而不是让用户去猜。
                    is app.dsh.mobile.engine.NativePluginCheck.Result.EngineTooOld -> {
                        btn.text = getString(R.string.plugin_install)
                        confirmInstall(
                            pkg, btn, basePkg,
                            title = getString(R.string.plugin_compat_engine_old),
                            message = getString(
                                R.string.plugin_engine_too_old_body, r.required, r.bundled,
                            ),
                        )
                    }
                    is app.dsh.mobile.engine.NativePluginCheck.Result.Unknown -> {
                        btn.text = getString(R.string.plugin_install)
                        confirmInstall(
                            pkg, btn, basePkg,
                            title = getString(R.string.plugin_check_unknown_title),
                            message = getString(R.string.plugin_check_unknown_body, r.reason),
                        )
                    }
                    is app.dsh.mobile.engine.NativePluginCheck.Result.Risk -> {
                        btn.text = getString(R.string.plugin_install)
                        confirmInstall(
                            pkg, btn, basePkg,
                            title = getString(R.string.plugin_native_title),
                            message = getString(
                                R.string.plugin_native_body,
                                r.reasons.joinToString("\n• ", prefix = "• "),
                            ),
                        )
                    }
                }
            }
        }, "plugin-precheck").apply { isDaemon = true; start() }
    }

    private fun confirmInstall(
        pkg: String, btn: TextView, basePkg: String, title: String, message: String,
    ) {
        if (isFinishing || isDestroyed) return
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(title)
            .setMessage(message)
            .setPositiveButton(R.string.plugin_install_anyway) { _, _ -> doInstall(pkg, btn, basePkg) }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun doInstall(pkg: String, btn: TextView, basePkg: String) {
        if (isFinishing || isDestroyed) return
        // v1.4.28：停用期间允许安装/更新（PluginCenter 只拦「正在恢复」窗口）——
        // 排查工作流需要先更新嫌疑插件。装完不自动加载（不在白名单），下面提示。
        if (!btn.isAttachedToWindow) {
            android.util.Log.w("PluginStore", "install of $pkg dropped: row re-rendered")
            return
        }
        btn.text = getString(R.string.plugin_installing)
        btn.isEnabled = false
        btn.setTextColor(dshColor(R.attr.dshTextSecondary, R.color.text_secondary))
        // v1.4.66（宝宝反馈「下载完没有回调，一直显示安装中」）：
        // UI 层看门狗。底层已经修了阻塞读的死锁（见 runDshPluginCli），但
        // installExecutor 是**单线程**池 —— 万一某个任务仍卡住，后续所有安装
        // 会排队，用户永远看到「安装中」。
        //
        // 这里挂一个兜底：超时后提示「仍在安装」，并**保持按钮禁用**、再挂下一轮。
        //
        // v1.7.32：旧实现是一次性 150 秒到点就把按钮恢复成「安装」并弹
        // 「安装耗时超出预期」—— 但底层现在的判据是「无输出 60 秒」才算卡死、
        // 绝对上限 30 分钟（见 PluginCenter.CLI_HARD_TIMEOUT_MS）。真机装一个带
        // 原生依赖的大插件（如 dsh-project-memory：leanvec 83MB + pdfjs-dist）
        // 在模拟器上就要 133 秒，弱网更久。旧看门狗会在 **pnpm 还在正常下载**时
        // 把按钮放开，用户点了第二次 → 第二次安装排在单线程池后面，还得再下
        // 一遍，看起来就像「怎么装都装不上」。
        //
        // 现在：到点只提示进度、报道一次真实状态，按钮维持「安装中」禁用；
        // 一直续挂到 30 分钟（与底层硬上限对齐）才真正放手。
        // 用 token 防串：回调正常到达就作废整个看门狗。
        val watchdogToken = Any()
        installWatchdog = watchdogToken
        // round 从 1 数到 WATCHDOG_MAX_ROUNDS：第 N 轮 = 已经等了 N×150s。
        // 最后一轮必须同时「提示 + 放开按钮」，否则按钮会永久停在禁用态。
        fun armWatchdog(round: Int) {
            btn.postDelayed({
                if (installWatchdog !== watchdogToken) return@postDelayed
                if (isFinishing || isDestroyed) return@postDelayed
                val last = round >= WATCHDOG_MAX_ROUNDS
                if (last) {
                    // 到达底层硬上限：这一次确实该放手了，交给用户重试。
                    btn.text = getString(R.string.plugin_install)
                    btn.isEnabled = true
                    btn.isClickable = true
                    btn.setTextColor(dshColor(R.attr.dshTextSecondary, R.color.text_secondary))
                }
                Toast.makeText(
                    this@PluginStoreActivity,
                    getString(R.string.plugin_install_timeout),
                    Toast.LENGTH_LONG,
                ).show()
                reload(verbose = true)
                if (!last) armWatchdog(round + 1)
            }, WATCHDOG_INTERVAL_MS)
        }
        armWatchdog(1)
        PluginCenter.install(this, pkg) { ok, msg ->
            runOnUiThread {
                // 回调到了 → 作废看门狗
                installWatchdog = null
                if (ok) {
                    btn.text = getString(R.string.plugin_installed)
                    btn.setTextColor(dshColor(R.attr.dshSuccess, R.color.success))
                    btn.isClickable = true
                    btn.isEnabled = true
                    btn.setOnClickListener { confirmUninstall(basePkg, btn) }
                    // v1.4.28：停用期间装上的插件不会被加载，提示去「已安装」单独启用
                    if (runCatching { PluginKillSwitch.isActive(this@PluginStoreActivity) }.getOrDefault(false)) {
                        android.widget.Toast.makeText(
                            this@PluginStoreActivity,
                            getString(R.string.plugin_kill_installed_hint),
                            android.widget.Toast.LENGTH_LONG,
                        ).show()
                    }
                    // v1.4.69（宝宝反馈「装完之后插件市场又刷新了一遍，然后又提示
                    // 可以安装，跟刚才的症状完全一样，没有报错」）：
                    //
                    // 旧实现无条件 reload(verbose = true) —— 它走 showLoadingState()
                    // → container.removeAllViews() 整页清空重灌，ScrollView 的滚动
                    // 位置一并归零（render() 末尾就是从顶部重新 appendNextPage）。
                    // 用户在列表中部装完那个包，重建后被顶到看不见的位置，眼前
                    // 全是从没装过的包 → 看起来「装了个寂寞，又跳出安装按钮」，
                    // 于是再点一次，反复几次叠加下载把 pnpm 拖到报错。
                    //
                    // 现在只就地改这一行 + 同步内存表，不动布局、不动滚动位置；
                    // 其它行（版本号、升级提示）等用户主动下拉/切标签时再刷新。
                    rememberInstalled(pkg)
                } else {
                    // v1.4.68（宝宝第 8 次反馈「点击安装就失败」）：
                    // 截 28 字符会把 `Error: ERR_PNPM_PACKAGE_MANA...` 这类真实原因
                    // 砍成看不懂的碎片；网络类错误优先换成能行动的提示。
                    //
                    // v1.5.0-beta.6（宝宝第 9 次反馈「还是同样的报错」，截图只显示
                    // `失败：Error: × adding a new packa`）：
                    // `take(28)` 从 `Error: ` 起裁，**恰好把紧跟其后的错误码整行切掉** ——
                    // pnpm 的输出形如
                    //     Error: ERR_PNPM_XXX（空行）  × adding a new package
                    // 前 28 字符正好停在 `Error: ` 与空行之间，于是按钮上永远只剩一段
                    // 全世界都一样的 `× adding a new package`，真因彻底不可见。
                    // 现在按钮只放**判别性最强的一小段**（错误码优先），完整原文走
                    // 长按弹窗 + 一键复制，用户随时能把原样错误发给我们。
                    val shown = if (isNetworkError(msg)) getString(R.string.plugin_net_error)
                    else summarizeInstallError(msg)
                    btn.text = getString(R.string.plugin_failed, shown)
                    btn.setTextColor(dshColor(R.attr.dshDanger, R.color.danger))
                    btn.isEnabled = true
                    btn.isClickable = true
                    btn.setOnLongClickListener {
                        showInstallErrorDialog(pkg, msg)
                        true
                    }
                    // 网络问题不弹任何窗——用户能做的只有检查网络后重点一次
                    if (isNetworkError(msg)) return@runOnUiThread
                    // v1.4.63（照抄上游 build-approval.js 的「先批准再重跑」）：
                    // pnpm 因未批准的构建脚本拒绝安装时，把包名换成一次确认弹窗。
                    // 只有确实解析出包名才弹，其它错误不打扰用户。
                    if (!offerBuildApproval(pkg, btn, basePkg, msg)) {
                        // v1.4.37（用户反馈「插件下不了」）：引擎因版本不兼容拒绝安装时，
                        // 把真正原因完整弹出来，并提供「强制安装此版本」入口。
                        // 旧实现只把错误截成 28 字符塞进按钮，用户根本看不到原因。
                        offerEngineExemptionIfNeeded(pkg, btn, basePkg, msg)
                    }
                }
            }
        }
    }

    /**
     * pnpm 因「未批准的构建脚本」拒绝安装 → 问用户是否批准，批准后原样重装。
     *
     * 与上游 `approveBuildsAndRetry` 同一语义：**只有失败页提出了待批准的包名
     * 才提供这个入口**，批准范围严格限定在 pnpm 报告的那几个包（不含通配），
     * 用户明确点确认才把策略文件里的占位值改成 `true`。
     *
     * 为什么不自动批准：允许依赖执行 install/postinstall 等于允许它跑任意代码，
     * 是供应链攻击的经典入口。引擎自己的 UI 也必须用户点一下，我们照做。
     *
     * @return true = 已弹出批准入口（调用方不要再弹别的窗）
     */
    private fun offerBuildApproval(
        pkg: String,
        btn: TextView,
        basePkg: String,
        msg: String,
    ): Boolean {
        if (isFinishing || isDestroyed) return false
        // install() 用 "ignored-builds:" 前缀标记这条失败的种类，并带上键清单；
        // 键之后可能跟一个 [PluginCenter.IGNORED_BUILDS_RAW] 段（pnpm 原文），
        // 那段不能拿去切键 —— git 源的键里本身就有逗号之外的 `:` 和 `/`，
        // 而原文里的 "For example:" 之类文字若混进来会被当成键（v1.7.40）。
        val listed = msg.removePrefix("ignored-builds:").takeIf { it != msg } ?: return false
        val names = listed
            .substringBefore(PluginCenter.IGNORED_BUILDS_RAW)
            .split(',')
            .map { it.trim() }
            .filter { it.isNotEmpty() && PluginCenter.isSafeAllowBuildsKey(it) }
        if (names.isEmpty()) return false
        btn.text = getString(R.string.plugin_build_approve_btn)
        // 长按仍可看完整原文：前缀段指到键清单，原文段在后面。
        btn.setOnLongClickListener {
            showInstallErrorDialog(pkg, msg)
            true
        }
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.plugin_build_pending_title))
            .setMessage(
                getString(
                    R.string.plugin_build_pending_body,
                    names.joinToString("\n• ", prefix = "• "),
                ),
            )
            .setPositiveButton(R.string.plugin_build_approve) { _, _ ->
                approveAndRetry(pkg, btn, basePkg, names)
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
        return true
    }

    /**
     * 写入批准并重装。批准失败（文件不存在或形状认不出）就明确告知，
     * 不静默重试 —— 静默重试正是旧实现一直修不好的原因。
     */
    private fun approveAndRetry(
        pkg: String,
        btn: TextView,
        basePkg: String,
        names: List<String>,
    ) {
        if (isFinishing || isDestroyed || !btn.isAttachedToWindow) return
        btn.text = getString(R.string.plugin_installing)
        btn.isEnabled = false
        Thread({
            val approved = PluginCenter.approveBuilds(applicationContext, names)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                if (approved) {
                    doInstall(pkg, btn, basePkg)
                } else {
                    btn.text = getString(R.string.plugin_failed, getString(R.string.plugin_build_approve_failed).take(28))
                    btn.setTextColor(dshColor(R.attr.dshDanger, R.color.danger))
                    btn.isEnabled = true
                    btn.isClickable = true
                }
            }
        }, "plugin-build-approve").apply { isDaemon = true; start() }
    }

    /**
     * 引擎兼容性拒绝 → 弹窗说明原因，并给「强制安装此版本」（写入 exact-version 豁免）。
     *
     * 只在 [PluginCenter.parseEngineRejection] 认出这是引擎拒绝时触发；
     * 其它错误（网络、store 锁、原生模块编译失败）不弹这个窗，避免误导。
     *
     * **必须用户点确认**才执行 —— 引擎原文警告「may cause crashes or data loss」，
     * App 不能替用户静默承担这个风险。
     */
    /**
     * 失败是不是「网络层面拿不到资源」（v1.4.68）。
     *
     * 真机实测的几种形态（都是 pnpm 自己抛的字面量，不是推测）：
     *   - `ERR_PNPM_TARBALL_FETCH_TARBALL` + `error sending request`
     *   - `dns error` / `failed to lookup address information`
     *   - `ERR_PNPM_FETCH_404` / `ECONNREFUSED` / `ETIMEDOUT` / `ENOTFOUND`
     *
     * 这类失败跟插件本身无关，弹「批准构建脚本」「强制安装」都毫无意义，
     * 只会让用户以为插件坏了 —— 所以单独识别，给一句能行动的提示。
     */
    private fun isNetworkError(msg: String): Boolean {
        val m = msg.lowercase()
        return m.contains("err_pnpm_tarball_fetch_tarball") ||
            m.contains("err_pnpm_fetch_404") ||
            m.contains("dns error") ||
            m.contains("failed to lookup address") ||
            m.contains("enotfound") ||
            m.contains("econnrefused") ||
            m.contains("etimedout") ||
            m.contains("econnreset") ||
            m.contains("getaddrinfo") ||
            m.contains("fetch failed")
    }

    /**
     * 按钮上那一小段摘要 —— 实现见 [InstallErrorSummary]（v1.7.31）。
     *
     * 为什么搬走：这段逻辑决定「用户截图能不能提供线索」，必须能被 JVM 单测
     * 直接喂真实 pnpm 原文验证。留在 Activity 私有方法里只能靠 py 探针看源码
     * 字符串，证明不了「同一段原文进来，出来的是错误码还是那串 file:// 路径」。
     */
    private fun summarizeInstallError(msg: String): String = InstallErrorSummary.summarize(msg)

    /**
     * 长按失败按钮 → 完整错误原文 + 一键复制（v1.5.0-beta.6）。
     *
     * 为什么要这个：错误原文动辄上千字符，塞不进按钮；而截断后的碎片连错误码
     * 都没有，用户报障时（issue / 群里截图）我们拿不到任何可查线索。弹窗展示
     * 原文 + 复制按钮，用户一次点击就能把完整信息交给我们。
     */
    private fun showInstallErrorDialog(pkg: String, msg: String) {
        val body = msg.trim().ifEmpty { "exit=unknown (pnpm printed nothing)" }
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.plugin_error_title))
            .setMessage("$pkg\n\n$body\n\n" + getString(R.string.plugin_error_hint))
            .setPositiveButton(getString(R.string.report_copy)) { _, _ ->
                runCatching {
                    val cm = getSystemService(android.content.Context.CLIPBOARD_SERVICE)
                        as android.content.ClipboardManager
                    cm.setPrimaryClip(
                        android.content.ClipData.newPlainText("plugin-error", "$pkg\n\n$body"),
                    )
                }
                Toast.makeText(
                    this@PluginStoreActivity,
                    getString(R.string.report_copy),
                    Toast.LENGTH_SHORT,
                ).show()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun offerEngineExemptionIfNeeded(
        pkg: String,
        btn: TextView,
        basePkg: String,
        msg: String,
    ) {
        val rejection = runCatching {
            PluginCenter.parseEngineRejection(this, pkg, msg)
        }.getOrNull() ?: return
        val version = rejection.version ?: return
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.plugin_engine_old_title))
            .setMessage(rejection.userMessage(this))
            .setPositiveButton(getString(R.string.plugin_engine_old_force)) { _, _ ->
                forceInstall(pkg, btn, basePkg, version)
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    /** 用户已确认风险 → 写 exact-version 豁免并重试安装。 */
    private fun forceInstall(pkg: String, btn: TextView, basePkg: String, version: String) {
        if (isFinishing || isDestroyed || !btn.isAttachedToWindow) return
        btn.text = getString(R.string.plugin_installing)
        btn.isEnabled = false
        PluginCenter.forceInstallWithExemption(this, pkg, version) { ok, msg ->
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                if (ok) {
                    btn.text = getString(R.string.plugin_installed)
                    btn.setTextColor(dshColor(R.attr.dshSuccess, R.color.success))
                    btn.isEnabled = true
                    btn.isClickable = true
                    btn.setOnClickListener { confirmUninstall(basePkg, btn) }
                    reload(verbose = true)
                } else {
                    // v1.7.31：与首装失败用同一套摘要 —— 旧实现在这里还是裸
                    // take(28)，会把错误码整行切掉，用户只看到半句英文。
                    btn.text = getString(R.string.plugin_failed, summarizeInstallError(msg))
                    btn.setTextColor(dshColor(R.attr.dshDanger, R.color.danger))
                    btn.isEnabled = true
                    btn.isClickable = true
                    btn.setOnLongClickListener {
                        showInstallErrorDialog(pkg, msg)
                        true
                    }
                }
            }
        }
    }

    private fun confirmUninstall(pkg: String, btn: TextView) {
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.plugin_uninstall))
            .setMessage(pkg)
            .setPositiveButton(R.string.plugin_uninstall) { _, _ -> runUninstall(pkg, btn) }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun runUninstall(pkg: String, btn: TextView) {
        btn.text = getString(R.string.plugin_uninstalling)
        btn.isEnabled = false
        btn.setTextColor(dshColor(R.attr.dshTextSecondary, R.color.text_secondary))
        PluginCenter.uninstall(this, pkg) { ok, msg ->
            runOnUiThread {
                if (ok) {
                    btn.text = getString(R.string.plugin_install)
                    btn.setTextColor(Accent.current(this@PluginStoreActivity).argb)
                    btn.isEnabled = true
                    btn.isClickable = true
                    btn.setOnClickListener {
                        runInstall(pkg, btn, pkg)
                    }
                    reload(verbose = true)
                } else {
                    // v1.7.31：同上，卸载失败也要给出可分辨的原因 + 完整原文入口
                    btn.text = getString(R.string.plugin_failed, summarizeInstallError(msg))
                    btn.setTextColor(dshColor(R.attr.dshDanger, R.color.danger))
                    btn.isEnabled = true
                    btn.isClickable = true
                    btn.setOnLongClickListener {
                        showInstallErrorDialog(pkg, msg)
                        true
                    }
                }
            }
        }
    }

    companion object {
        private const val STORE_CONTENT_MAX_WIDTH_DP = 720

        /**
         * 安装看门狗的提示间隔（v1.7.32）。
         *
         * 150 秒 = 旧实现唯一的「超时」点。现在它不再代表超时，只是「这么久没
         * 消息了，提一句还在装」；每次到点都会报道一次真实状态并续挂下一轮。
         */
        private const val WATCHDOG_INTERVAL_MS = 150_000L

        /**
         * 看门狗最多续挂几轮，与 [app.dsh.mobile.engine.PluginCenter] 的 30 分钟
         * 硬上限对齐：12 × 150s = 30min。
         *
         * 超过它才真正把按钮放开 —— 那时底层也已经杀了进程，两者不会互相打脸。
         */
        private const val WATCHDOG_MAX_ROUNDS = 12

        /**
         * 每批渲染的插件卡片数（v1.4.30，issue #62）。
         *
         * 目录有 3540 条，每行约 6 个嵌套 View。全量渲染会把两万多个 View 塞进
         * 没有视图回收的 ScrollView，主线程直接 OOM/ANR → 进程被杀 → 引擎看门狗
         * 误判重启（用户看到「一搜索就卡崩重启」）。30 条约几百个 View，
         * 单批主线程耗时在毫秒级，滚动追加时也察觉不到。
         */
        private const val RENDER_PAGE = 30

        /** 从桌宠设置页跳过来时预填搜索词，例如 dsh-pet-bridge。 */
        const val EXTRA_QUERY = "app.dsh.mobile.extra.PLUGIN_QUERY"
    }
}
