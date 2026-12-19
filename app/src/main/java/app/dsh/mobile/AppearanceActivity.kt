package app.dsh.mobile

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.widget.ImageView
import android.widget.LinearLayout
import com.google.android.material.slider.Slider
import com.google.android.material.color.MaterialColors
import com.google.android.material.materialswitch.MaterialSwitch
import android.widget.TextView
import android.widget.Toast
import app.dsh.mobile.MainActivity.Companion.ImmersiveMode

/**
 * 外观与显示（v1.4.56）：从设置主页收拢的个性化子页。
 *
 * 七项：主题、屏幕朝向、页面缩放、沉浸式、文件目录、强调色、设置页布局。
 * 改动后本页 recreate 立即生效；设置主页在 onResume 用 applied* 快照比对，
 * 检测到主题/强调色/布局变化会自行重建。
 */
class AppearanceActivity : ThemedActivity() {
    /** 属于设置体系：启用「设置页背景图」（见 ThemedActivity.usesSettingsBackground）。 */
    override val usesSettingsBackground: Boolean get() = true


    private var orientMode: OrientationMode = OrientationMode.PORTRAIT
    private var pageScale = DEFAULT_PAGE_SCALE

    /** 本页已应用的外观主题与布局快照；颜色只使用系统动态取色，不显示预设色名。 */
    private var appliedTheme: ThemeMode = ThemeMode.DARK
    private var appliedPalette: String = ThemeAccent.BLUE
    private var appliedLayout: SettingsLayoutMode = SettingsLayoutMode.LIST

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        OrientationPrefs.applyToSettingsPage(this)
        setContentView(R.layout.activity_appearance)

        orientMode = OrientationPrefs.get(this)
        pageScale = getSharedPreferences(PREFS_UI, MODE_PRIVATE)
            .getInt(KEY_PAGE_SCALE, DEFAULT_PAGE_SCALE)
        appliedTheme = ThemePref.get(this)
        appliedPalette = ThemeAccent.selected(this)
        appliedLayout = SettingsLayoutMode.current(this)

        findViewById<com.google.android.material.appbar.MaterialToolbar>(R.id.toolbar).setNavigationOnClickListener { finish() }
        // 桌面宠物（v1.5.8 从「语音与插件」挪到外观与显示）：独立设置页管权限/包/开关。
        runCatching {
            findViewById<android.view.View>(R.id.rowPet).setOnClickListener {
                startActivity(
                    app.dsh.mobile.NativeChatActivity.settingsIntent(this, "pet"),
                )
            }
        }


        // —— 屏幕朝向（v1.2.120：竖屏/横屏/自动 三选一）——
        findViewById<LinearLayout>(R.id.rowLandscape).setOnClickListener {
            showOrientDialog()
        }
        findViewById<TextView>(R.id.valLandscape).text = getString(orientLabel(orientMode))

        findViewById<LinearLayout>(R.id.rowIslandDock).setOnClickListener {
            startActivity(Intent(this, IslandDockActivity::class.java))
        }

        // —— 设置页跟随屏幕方向（v1.5.x）——
        // 默认关：手机上的设置页固定竖屏（v1.4.64 的诉求），平板跟随上面的朝向选择。
        // 打开后：任何尺寸的设置页都跟随朝向偏好（等同主界面）。
        val swSettingsFollow = findViewById<MaterialSwitch>(R.id.swSettingsFollow)
        swSettingsFollow.isChecked = OrientationPrefs.followInSettings(this)
        swSettingsFollow.setOnCheckedChangeListener { _, checked ->
            OrientationPrefs.setFollowInSettings(this, checked)
            // 立即生效：本页当场跟着转（关掉时手机立刻转回竖屏），
            // 其余设置页在各自 onCreate / onResume 读同一份偏好。
            OrientationPrefs.applyToSettingsPage(this)
        }

        // —— 页面缩放 ——
        findViewById<LinearLayout>(R.id.rowScale).setOnClickListener {
            showScaleDialog()
        }
        findViewById<TextView>(R.id.valScale).text = "$pageScale%"

        // —— 显示大小：设置页、对话界面与引导页的文字和控件（与 Flutter 设置同一项）——
        findViewById<TextView>(R.id.valDisplaySize).text = displaySizeLabel(DisplaySize.get(this))
        findViewById<LinearLayout>(R.id.rowDisplaySize).setOnClickListener {
            showDisplaySizeDialog()
        }

        // —— 沉浸式状态栏 / 导航栏（issue #123 拆成两级）——
        //
        // 只有第一级开着的时第二级才有意义：没隐藏状态栏却单独隐藏导航栏，
        // 既不是用户想要的「真全屏」，也会让底部手势条消失而顶部还在，
        // 所以第二级行在第一级关闭时**整行禁用**（不是隐藏 —— 隐藏会让分组
        // 高度跳动，禁用态本身就传达了「先开上面那个」）。
        val swImmersive = findViewById<MaterialSwitch>(R.id.swImmersive)
        val rowImmersiveNav = findViewById<android.view.View>(R.id.rowImmersiveNav)
        val swImmersiveNav = findViewById<MaterialSwitch>(R.id.swImmersiveNav)

        // 局部函数只能捕获**在它之前**声明的局部变量 —— 三个控件必须先声明。
        fun syncImmersiveRows() {
            val mode = MainActivity.immersiveMode(this)
            swImmersive.isChecked = mode != ImmersiveMode.OFF
            swImmersiveNav.isChecked = mode == ImmersiveMode.STATUS_NAV
            val navAvailable = mode != ImmersiveMode.OFF
            swImmersiveNav.isEnabled = navAvailable
            rowImmersiveNav.isEnabled = navAvailable
            rowImmersiveNav.alpha = if (navAvailable) 1f else 0.45f
        }

        swImmersive.setOnCheckedChangeListener { _, checked ->
            // 关掉第一级时连第二级一起回落，避免留下「导航栏标记还开着但
            // 状态栏已显示」的半截状态。
            val next = if (!checked) {
                ImmersiveMode.OFF
            } else if (swImmersiveNav.isChecked) {
                ImmersiveMode.STATUS_NAV
            } else {
                ImmersiveMode.STATUS
            }
            MainActivity.setImmersiveMode(this, next)
            syncImmersiveRows()
        }
        swImmersiveNav.setOnCheckedChangeListener { _, checked ->
            val mode = MainActivity.immersiveMode(this)
            if (mode == ImmersiveMode.OFF) return@setOnCheckedChangeListener
            MainActivity.setImmersiveMode(
                this,
                if (checked) ImmersiveMode.STATUS_NAV else ImmersiveMode.STATUS,
            )
            syncImmersiveRows()
        }
        syncImmersiveRows()

        // —— 官方推荐手机 UI（v1.4.67）：两套竖屏布局插件二选一 ——
        // 切换需要重写 android-overlay.yml 并重启引擎才生效（插件在启动时加载）。
        val swOfficialUi = findViewById<MaterialSwitch>(R.id.swOfficialUi)
        swOfficialUi.isChecked = MainActivity.officialMobileUiEnabled(this)
        swOfficialUi.setOnCheckedChangeListener { _, checked ->
            MainActivity.setOfficialMobileUiEnabled(this, checked)
            // v1.5.0：mobile-layout 已改为用户态插件（profile bundle），overlay 里
            // 不再有它的 insert 行 —— 这个开关必须同时把插件挂上/摘下 bundles，
            // 否则拨开也只会得到「三件套关掉、什么布局都没上」的半残状态。
            // 引擎在跑，package.json 不能当场改，只记意图，下次启动落地。
            app.dsh.mobile.engine.ProfilePluginProvisioner.requestEnabled(
                this,
                app.dsh.mobile.engine.ProfilePluginProvisioner.MOBILE_LAYOUT_PKG,
                checked,
            )
            // 立刻重写 overlay，让「重启引擎」时用的是新方案
            runCatching { app.dsh.mobile.engine.EngineConfig.ensureAndroidOverlay(this) }
            app.dsh.mobile.ui.DshDialog(this@AppearanceActivity)
                .title(R.string.setting_official_ui)
                .message(R.string.setting_official_ui_restart_hint)
                .positive(R.string.action_restart_now) {
                    (application as app.dsh.mobile.DshApp).supervisor.restart()
                    notice(getString(R.string.engine_restarting))
                }
                .negative(R.string.action_cancel)
                .show()
        }

        // 主题页统一管理明暗模式和颜色方案；不再显示旧的预设色名。
        findViewById<LinearLayout>(R.id.rowTheme)?.setOnClickListener {
            startActivity(Intent(this, ThemeActivity::class.java))
        }

        // —— 设置页布局（v1.4.23）——
        findViewById<LinearLayout>(R.id.rowLayoutMode)?.setOnClickListener {
            showLayoutModeDialog()
        }

        // —— 自定义素材（v1.5.x）：设置页背景图 / 收起态圆点图 ——
        findViewById<LinearLayout>(R.id.rowSettingsBg)?.setOnClickListener {
            // 选图 / 不透明度 / 模糊都在子页里
            startActivity(Intent(this, SettingsBgActivity::class.java))
        }

        refreshValueRows()
    }

    /** 回到本页时重新对齐朝向：外观页可能刚改过开关/偏好。 */
    override fun onResume() {
        super.onResume()
        // 从外观页返回时偏好可能已变（开关/朝向），重新对齐一次；值未变时是空操作
        OrientationPrefs.applyToSettingsPage(this)
        // 从外观子页返回：主题/布局变化时重建，动态色角色由 Application 生命周期回调重新套用。
        val themeNow = ThemePref.get(this)
        val paletteNow = ThemeAccent.selected(this)
        val layoutNow = SettingsLayoutMode.current(this)
        val changed = appliedTheme != themeNow || appliedPalette != paletteNow || appliedLayout != layoutNow
        appliedTheme = themeNow
        appliedPalette = paletteNow
        appliedLayout = layoutNow
        if (changed) {
            recreate()
            return
        }
        // 值没变也刷一次：语言切换、或别的入口改了同一份偏好时文案要对得上。
        refreshValueRows()
        // 选图是异步回填的（系统相册在另一个 Activity），回来时刷新"已设置/未设置"
        refreshImageRows()
    }

    /**
     * 刷新本页四处「当前值」文字（v1.7.9）。
     *
     * 原先这些文字只在 onCreate 赋一次值，从子页返回时不再执行 —— 于是偏好改了、
     * 界面还写着旧值（用户反馈「切换没效果」的直观来源）。抽成一个方法，
     * 让 onCreate 与 onResume 共用同一份取值来源，不会再走岔。
     */
    private fun refreshValueRows() {
        findViewById<TextView>(R.id.valTheme)?.text = getString(ThemePref.get(this).labelRes)
        findViewById<TextView>(R.id.valLayoutMode)?.text =
            getString(SettingsLayoutMode.current(this).labelRes)
        findViewById<TextView>(R.id.valIslandDock)?.text =
            getString(islandDockLabel(CustomVisualPref.islandDock(this)))
    }

    /**
     * 刷新素材行的状态文字与缩略图预览。
     *
     * 预览直接读已落盘的私有文件（导入时就已缩到上限尺寸），不需要再解码原图。
     */
    private fun refreshImageRows() {
        val none = getString(R.string.setting_image_none)
        val yes = getString(R.string.setting_image_set)

        val bgFile = CustomVisualPref.settingsBgFile(this)
        findViewById<TextView>(R.id.valSettingsBg)?.text = if (bgFile != null) yes else none
        val bgPreview = findViewById<ImageView>(R.id.imgSettingsBgPreview)
        if (bgFile != null && bgPreview != null) {
            val bmp = runCatching {
                android.graphics.BitmapFactory.decodeFile(bgFile.absolutePath)
            }.getOrNull()
            if (bmp != null) {
                bgPreview.setImageBitmap(bmp)
                bgPreview.visibility = View.VISIBLE
            } else {
                bgPreview.visibility = View.GONE
            }
        } else {
            bgPreview?.visibility = View.GONE
        }
    }

    private fun orientLabel(mode: OrientationMode): Int = when (mode) {
        OrientationMode.PORTRAIT -> R.string.setting_orient_portrait
        OrientationMode.LANDSCAPE -> R.string.setting_orient_landscape
        OrientationMode.AUTO -> R.string.setting_orient_auto
    }

    private fun islandDockLabel(dock: IslandDock): Int = when (dock) {
        IslandDock.TOP -> R.string.setting_island_dock_top
        IslandDock.LEFT -> R.string.setting_island_dock_left
        IslandDock.RIGHT -> R.string.setting_island_dock_right
        IslandDock.BOTTOM -> R.string.setting_island_dock_toolbar
    }

    /**
     * 屏幕朝向选择：竖屏 / 横屏 / 自动 单选列表。
     * 落库后由 MainActivity.onResume 检测并统一应用。
     */
    private fun showOrientDialog() {
        val modes = listOf(
            OrientationMode.PORTRAIT,
            OrientationMode.LANDSCAPE,
            OrientationMode.AUTO,
        )
        val labels = modes.map { getString(orientLabel(it)) }.toTypedArray()
        app.dsh.mobile.ui.DshDialog(this)
            .title(getString(R.string.setting_landscape))
            .choices(labels.toList(), modes.indexOf(orientMode)) { which ->
                val picked = modes[which]
                if (picked == orientMode) return@choices
                orientMode = picked
                OrientationPrefs.set(this, picked)
                // v1.5.x：大屏（或用户打开了「设置页跟随屏幕方向」）时本页也跟着转，
                // 手机则保持 v1.4.64 的竖屏。判定与所有设置页共用同一个入口。
                OrientationPrefs.applyToSettingsPage(this)
                findViewById<TextView>(R.id.valLandscape).text = getString(orientLabel(picked))
                Toast.makeText(
                    this,
                    getString(orientLabel(picked)) + " · " + getString(R.string.setting_applied_now),
                    Toast.LENGTH_SHORT,
                ).show()
            }
            .negative(R.string.action_cancel)
            .show()
    }

    /**
     * 页面缩放对话框：Material Slider连续拖动（范围 50–150，步长 5），实时显示百分比。
     * 落库后 MainActivity onResume 读取并 reload 生效。
     */
    private fun displaySizeLabel(size: DisplaySize.Size): String = getString(
        when (size) {
            DisplaySize.Size.COMPACT -> R.string.display_size_compact
            DisplaySize.Size.STANDARD -> R.string.display_size_standard
            DisplaySize.Size.RELAXED -> R.string.display_size_relaxed
        },
    )

    /**
     * 显示大小三选一，点选即生效：弹窗淡出后本页按新大小重建；
     * 返回栈里的设置页回到前台时各自重建（见 ThemedActivity.onResume），
     * 对话界面（Flutter）下次打开时读同一份偏好。
     */
    private fun showDisplaySizeDialog() {
        val sizes = DisplaySize.Size.entries
        val current = DisplaySize.get(this)
        var changed = false
        app.dsh.mobile.ui.DshDialog(this)
            .title(getString(R.string.setting_display_size))
            .choices(sizes.map { displaySizeLabel(it) }, sizes.indexOf(current)) { index ->
                val picked = sizes[index]
                if (picked != current) changed = DisplaySize.set(this, picked)
            }
            .negative(R.string.action_cancel)
            .onDismiss { if (changed) recreate() }
            .show()
    }

    private fun showScaleDialog() {
        val value = TextView(this).apply {
            setTextAppearance(com.google.android.material.R.style.TextAppearance_Material3_HeadlineMedium)
            gravity = Gravity.CENTER
            text = "$pageScale%"
            setPadding(0, dp(8), 0, dp(4))
        }
        val bar = Slider(this).apply {
            valueFrom = MIN_PAGE_SCALE.toFloat()
            valueTo = MAX_PAGE_SCALE.toFloat()
            stepSize = SCALE_STEP.toFloat()
            val index = ((pageScale - MIN_PAGE_SCALE) / SCALE_STEP)
                .coerceIn(0, (MAX_PAGE_SCALE - MIN_PAGE_SCALE) / SCALE_STEP)
            this.value = (MIN_PAGE_SCALE + index * SCALE_STEP).toFloat()
            contentDescription = getString(R.string.scale_title)
            addOnChangeListener { _, scale, _ -> value.text = "${scale.toInt()}%" }
        }
        value.text = "${bar.value.toInt()}%"
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(8), 0, 0)
            addView(value)
            addView(bar)
        }
        app.dsh.mobile.ui.DshDialog(this)
            .title(getString(R.string.scale_title))
            .body(box)
            .negative(R.string.action_cancel)
            .positive(R.string.action_apply) {
                pageScale = bar.value.toInt()
                getSharedPreferences(PREFS_UI, MODE_PRIVATE)
                    .edit().putInt(KEY_PAGE_SCALE, pageScale).apply()
                findViewById<TextView>(R.id.valScale).text = "$pageScale%"
            }
            .show()
    }

    /** 外观主题：深色 / 浅色 / 跟随系统。选完 recreate 才会重新取 values(-night) 资源。 */
    private fun showThemeDialog() {
        val modes = ThemeMode.entries
        val labels = modes.map { getString(it.labelRes) }.toTypedArray()
        val checked = modes.indexOf(ThemePref.get(this))
        app.dsh.mobile.ui.DshDialog(this)
            .title(R.string.setting_theme)
            .choices(labels.toList(), checked) { which ->
                if (which == checked) return@choices
                ThemePref.set(this, modes[which])
                recreate()
            }
            .negative(R.string.action_cancel)
            .show()
    }


    /**
     * 设置页布局选择：LIST（单列）/ GRID（两列图标网格）。
     * 落库后设置主页在 onResume 检测到变化会重建并按新模式重排。
     *
     * 旧的 CARD 档已在 v1.5.0 去掉（与 LIST 只差分区间距 4dp→18dp，几乎看不出
     * 区别）；存过 `"card"` 的偏好由 [SettingsLayoutMode.fromId] 回落到 LIST。
     */
    private fun showLayoutModeDialog() {
        val modes = SettingsLayoutMode.entries
        val labels = modes.map { getString(it.labelRes) }.toTypedArray()
        val checked = modes.indexOf(SettingsLayoutMode.current(this))
        app.dsh.mobile.ui.DshDialog(this)
            .title(R.string.setting_layout_mode)
            .choices(labels.toList(), checked) { which ->
                if (which == checked) return@choices
                SettingsLayoutMode.set(this, modes[which])
                recreate()
            }
            .negative(R.string.action_cancel)
            .show()
    }

    /** dp → px 小工具（对话框内边距用） */
    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private companion object {
        const val PREFS_UI = DshApp.PREFS_UI
        const val KEY_PAGE_SCALE = "page_scale"
        const val DEFAULT_PAGE_SCALE = 90
        const val MIN_PAGE_SCALE = 50
        const val MAX_PAGE_SCALE = 150
        const val SCALE_STEP = 5
    }
}
