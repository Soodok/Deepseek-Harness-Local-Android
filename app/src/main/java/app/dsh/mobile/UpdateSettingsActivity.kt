package app.dsh.mobile

import android.os.Bundle
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import androidx.core.widget.doAfterTextChanged
import android.view.View
import android.widget.ImageView
import android.widget.LinearLayout
import com.google.android.material.materialswitch.MaterialSwitch
import android.widget.TextView
import android.widget.Toast
import app.dsh.mobile.engine.RuntimeDownloadConfig
import app.dsh.mobile.update.AppUpdatePrefs
import app.dsh.mobile.update.AppUpdateScheduler
import app.dsh.mobile.update.RuntimeStatusRow
import app.dsh.mobile.update.UpdateStatusCard

/**
 * 升级（v1.4.58：由「应用更新」更名并扩容）——设置→系统下的更新统一子页。
 *
 * 三个分区：
 *  1. 应用更新状态卡（[UpdateStatusCard]）：完整状态机（检查中/最新/可下载/
 *     下载中%/已下载/安装中/失败/重试）+ 主/次按钮，与自动流程同一条代码路径；
 *  2. 运行时更新（[RuntimeStatusRow]，v1.4.58 自关于页迁入）：拉起后台服务，
 *     进度看通知栏，行副标题常显当前已装运行时版本；
 *  3. 偏好（v1.4.46 六项）：自动检查、仅 WiFi、索引代理降级、安装包形态、
 *     已忽略版本、立即检查。
 *
 * 下载代理（运行时 zip、签名索引、更新信息共用）也在本页：原先放在 设置→网络，
 * 和本页「直连失败时经代理获取更新信息」分在两处，用户找不到两者的关系（设置页核查）。
 */
class UpdateSettingsActivity : ThemedActivity() {
    /** 属于设置体系：启用「设置页背景图」（见 ThemedActivity.usesSettingsBackground）。 */
    override val usesSettingsBackground: Boolean get() = true


    /** 应用更新状态卡：onDestroy 时 stop() 取消订阅。 */
    private lateinit var statusCard: UpdateStatusCard

    /** 运行时更新行：同上。 */
    private lateinit var runtimeRow: RuntimeStatusRow

    override fun attachBaseContext(newBase: android.content.Context) {
        super.attachBaseContext(LocaleHelper.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        OrientationPrefs.applyToSettingsPage(this)
        setContentView(R.layout.activity_update_settings)

        findViewById<com.google.android.material.appbar.MaterialToolbar>(R.id.toolbar).setNavigationOnClickListener { finish() }

        // 状态卡 + 运行时行（长按不跳 Release：旧入口习惯只保留在历史里，
        // 这里是收拢后的唯一入口，所有动作都摆在明面上）
        statusCard = UpdateStatusCard(this)
        statusCard.start()
        runtimeRow = RuntimeStatusRow(this)
        runtimeRow.start()

        bindUpdateSection()
    }

    /** 回到本页时重新对齐朝向：外观页可能刚改过开关/偏好。 */
    override fun onResume() {
        super.onResume()
        // 从外观页返回时偏好可能已变（开关/朝向），重新对齐一次；值未变时是空操作
        OrientationPrefs.applyToSettingsPage(this)
    }

    override fun onDestroy() {
        statusCard.stop()
        runtimeRow.stop()
        super.onDestroy()
    }

    private fun bindUpdateSection() {
        val swAuto = findViewById<MaterialSwitch>(R.id.swUpdateAutoCheck)
        swAuto.isChecked = AppUpdatePrefs.autoCheck(this)
        swAuto.setOnCheckedChangeListener { _, checked -> AppUpdatePrefs.setAutoCheck(this, checked) }

        val swWifi = findViewById<MaterialSwitch>(R.id.swUpdateWifiOnly)
        swWifi.isChecked = AppUpdatePrefs.wifiOnly(this)
        swWifi.setOnCheckedChangeListener { _, checked ->
            if (checked) {
                AppUpdatePrefs.setWifiOnly(this, true)
                return@setOnCheckedChangeListener
            }
            // 关掉"仅 WiFi"= 允许移动网络静默下 200MB+，第一次必须二次确认（§11）。
            // 取消则把开关拨回去（会再触发一次监听，那时 checked=true，走上面的分支）。
            app.dsh.mobile.ui.DshDialog(this)
                .icon(R.drawable.ic_download)
                .title(R.string.settings_update_wifi_only)
                .message(R.string.settings_update_wifi_warn)
                .negative(android.R.string.cancel) { swWifi.isChecked = true }
                .positive(android.R.string.ok) {
                    AppUpdatePrefs.setWifiOnly(this, false)
                }
                .onCancel { swWifi.isChecked = true }
                .show()
        }

        val swProxy = findViewById<MaterialSwitch>(R.id.swUpdateIndexProxy)
        swProxy.isChecked = AppUpdatePrefs.proxyFallback(this)
        swProxy.setOnCheckedChangeListener { _, checked ->
            AppUpdatePrefs.setProxyFallback(this, checked)
        }

        refreshRuntimeProxyRow()
        findViewById<LinearLayout>(R.id.rowRuntimeProxy)?.setOnClickListener { showRuntimeProxyDialog() }

        refreshUpdateStrategyRow()
        findViewById<LinearLayout>(R.id.rowUpdateStrategy)?.setOnClickListener {
            showUpdateStrategyDialog()
        }

        refreshIgnoredRow()
        findViewById<LinearLayout>(R.id.rowUpdateIgnored)?.setOnClickListener {
            if (AppUpdatePrefs.ignoredVersionCode(this) > 0) clearIgnoredVersion()
        }
        findViewById<View>(R.id.btnUpdateIgnoredClear)?.setOnClickListener {
            clearIgnoredVersion()
        }

        findViewById<LinearLayout>(R.id.rowUpdateCheckNow)?.setOnClickListener {
            AppUpdateScheduler.checkNow(this)
            Toast.makeText(this, R.string.settings_update_check_started, Toast.LENGTH_SHORT).show()
        }
    }

    private fun refreshUpdateStrategyRow() {
        val sub = findViewById<TextView>(R.id.subUpdateStrategy) ?: return
        val auto = AppUpdatePrefs.packageStrategy(this) == AppUpdatePrefs.STRATEGY_AUTO
        sub.text = getString(
            if (auto) R.string.settings_update_strategy_auto else R.string.settings_update_strategy_keep,
        ) + " · " + getString(R.string.settings_update_strategy_desc)
    }

    private fun showUpdateStrategyDialog() {
        val auto = AppUpdatePrefs.packageStrategy(this) == AppUpdatePrefs.STRATEGY_AUTO
        val labels = arrayOf(
            getString(R.string.settings_update_strategy_auto),
            getString(R.string.settings_update_strategy_keep),
        )
        app.dsh.mobile.ui.DshDialog(this)
            .title(R.string.settings_update_strategy)
            .message(R.string.settings_update_strategy_desc)
            .choices(labels.toList(), if (auto) 0 else 1) { which ->
                AppUpdatePrefs.setPackageStrategy(
                    this,
                    if (which == 0) AppUpdatePrefs.STRATEGY_AUTO else AppUpdatePrefs.STRATEGY_KEEP,
                )
                refreshUpdateStrategyRow()
            }
            .negative(android.R.string.cancel)
            .show()
    }

    /** 下载代理行的说明：默认 / 自定义（带地址）/ 直连。 */
    private fun refreshRuntimeProxyRow() {
        val sub = findViewById<TextView>(R.id.subRuntimeProxy) ?: return
        val current = RuntimeDownloadConfig.proxy(this)
        sub.text = when {
            current.isBlank() -> getString(R.string.setting_runtime_proxy_value_direct)
            RuntimeDownloadConfig.isDefault(this) ||
                current.equals(RuntimeDownloadConfig.DEFAULT_PROXY.trimEnd('/'), ignoreCase = true) ->
                getString(R.string.setting_runtime_proxy_value_default)
            else -> getString(R.string.setting_runtime_proxy_value_custom, current)
        }
    }

    /**
     * 下载代理编辑：在行下面原地展开（issue #111：弹窗会把当前值藏起来，用户要先看到
     * 当前值再决定改不改，所以这一项不用弹窗）。校验与保存语义与原来完全一致：
     * RuntimeDownloadConfig.isValid → setProxy → toast；格式不对时错误显示在输入框下。
     *
     * 样式换成设置体系的标准件：描边输入框（圆角取控件令牌）+ 文字按钮「重置」+
     * 实心按钮「保存」—— 原来是一块裸 EditText 加两个纯文字按钮（设置页核查截图）。
     */
    private fun showRuntimeProxyDialog() {
        val row = findViewById<LinearLayout>(R.id.rowRuntimeProxy) ?: return
        val host = SettingUi.rowContainer(row) ?: return
        val panel = InlinePanels.attach(host, row) { p ->
            val c = p.context
            val radius = TypedValue().let {
                if (c.theme.resolveAttribute(R.attr.dshControlRadius, it, true)) it.getDimension(resources.displayMetrics) else 0f
            }
            val til = com.google.android.material.textfield.TextInputLayout(
                c, null, com.google.android.material.R.attr.textInputOutlinedStyle,
            ).apply {
                setBoxCornerRadii(radius, radius, radius, radius)
                hint = getString(R.string.setting_runtime_proxy)
                placeholderText = RuntimeDownloadConfig.DEFAULT_PROXY
                helperText = getString(R.string.setting_runtime_proxy_dialog_hint, RuntimeDownloadConfig.DEFAULT_PROXY)
            }
            val edit = com.google.android.material.textfield.TextInputEditText(til.context).apply {
                setText(RuntimeDownloadConfig.proxy(c))
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
                isSingleLine = true
                setSelection(text?.length ?: 0)
            }
            til.addView(edit)
            edit.doAfterTextChanged { til.error = null }

            val buttons = LinearLayout(c).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.END
                setPadding(0, c.dp(8), 0, 0)
            }
            buttons.addView(
                com.google.android.material.button.MaterialButton(c, null, androidx.appcompat.R.attr.borderlessButtonStyle).apply {
                    text = getString(R.string.setting_runtime_proxy_reset)
                    isAllCaps = false
                    setOnClickListener {
                        RuntimeDownloadConfig.setProxy(this@UpdateSettingsActivity, null)
                        refreshRuntimeProxyRow()
                        edit.setText("")
                        til.error = null
                        Toast.makeText(
                            this@UpdateSettingsActivity,
                            getString(R.string.setting_runtime_proxy_reset_done), Toast.LENGTH_SHORT,
                        ).show()
                    }
                },
            )
            buttons.addView(
                com.google.android.material.button.MaterialButton(c).apply {
                    text = getString(R.string.user_prompt_save)
                    isAllCaps = false
                    setOnClickListener {
                        val raw = edit.text?.toString().orEmpty()
                        if (!RuntimeDownloadConfig.isValid(raw)) {
                            til.error = getString(R.string.setting_runtime_proxy_invalid)
                            return@setOnClickListener
                        }
                        til.error = null
                        RuntimeDownloadConfig.setProxy(this@UpdateSettingsActivity, raw)
                        refreshRuntimeProxyRow()
                        Toast.makeText(
                            this@UpdateSettingsActivity,
                            getString(R.string.setting_runtime_proxy_saved), Toast.LENGTH_SHORT,
                        ).show()
                        // 保存后收起：p 就是面板本体（panel 这个 val 此刻还在被 attach 赋值）
                        p.visibility = View.GONE
                    }
                    layoutParams = LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                    ).apply { marginStart = c.dp(8) }
                },
            )
            p.addView(LinearLayout(c).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(c.dp(16), c.dp(12), c.dp(16), c.dp(12))
                addView(til)
                addView(buttons)
            })
        }
        InlinePanels.toggle(panel)
    }

    /** 已忽略的版本行：显示版本名（拿不到就退回 versionCode）+「清除」按钮。 */
    private fun refreshIgnoredRow() {
        val sub = findViewById<TextView>(R.id.subUpdateIgnored) ?: return
        val clear = findViewById<View>(R.id.btnUpdateIgnoredClear) ?: return
        val code = AppUpdatePrefs.ignoredVersionCode(this)
        if (code <= 0) {
            sub.text = getString(R.string.settings_update_ignored_none)
            clear.visibility = android.view.View.GONE
            return
        }
        val name = AppUpdatePrefs.pending(this)?.takeIf { it.versionCode == code }?.versionName
        sub.text = name ?: getString(R.string.settings_update_ignored_code, code)
        clear.visibility = android.view.View.VISIBLE
    }

    private fun clearIgnoredVersion() {
        AppUpdatePrefs.clearIgnored(this)
        refreshIgnoredRow()
        Toast.makeText(this, R.string.settings_update_cleared, Toast.LENGTH_SHORT).show()
    }
}
