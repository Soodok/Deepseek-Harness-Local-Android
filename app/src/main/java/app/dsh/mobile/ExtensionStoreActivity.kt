package app.dsh.mobile

import android.content.res.ColorStateList
import android.graphics.Color
import android.os.Bundle
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import app.dsh.mobile.engine.EngineModeSelector
import app.dsh.mobile.engine.EntryState
import app.dsh.mobile.engine.ExtensionManager
import app.dsh.mobile.engine.ExtensionVersionPlan
import app.dsh.mobile.engine.LinuxExtensionBridge
import app.dsh.mobile.engine.LinuxPackageManager
import app.dsh.mobile.engine.LinuxRootfsCatalog
import app.dsh.mobile.engine.Privilege
import app.dsh.mobile.engine.VersionPresence
import com.google.android.material.appbar.MaterialToolbar
import com.google.android.material.button.MaterialButton
import com.google.android.material.card.MaterialCardView
import com.google.android.material.chip.Chip
import com.google.android.material.chip.ChipGroup
import com.google.android.material.color.MaterialColors
import com.google.android.material.imageview.ShapeableImageView
import com.google.android.material.loadingindicator.LoadingIndicator
import com.google.android.material.progressindicator.LinearProgressIndicator
import com.google.android.material.shape.ShapeAppearanceModel
import com.google.android.material.R as MaterialR
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Extension center (v1.10, rewritten on Material 3 Expressive).
 *
 * ## Why this version no longer freezes while installing
 *
 * The old jank was not one slow row; the same data was recomputed over and over:
 *
 * 1. [ExtensionManager.state] internally goes catalogById() -> loadCatalog(), i.e.
 *    every single state query re-opens assets/catalog.json and parses the whole
 *    JSON (60 entries, several arrays each). The old refreshRow() queried 2-3 times
 *    per entry, per row, and every download progress tick rebuilt the entire
 *    LinearLayout (dozens of findViewById + setText + tint). A 100MB extension
 *    meant thousands of "whole list x whole catalog JSON parse" passes on the main
 *    thread, which inevitably ends in an ANR dialog.
 * 2. The old list was a ScrollView with hand-written addView and zero view reuse,
 *    so every progress tick walked an already-attached view tree.
 * 3. In Linux mode 'apk info -v' (a container process call, seconds long) ran on
 *    the main thread.
 *
 * This rewrite replaces all three:
 *   - the list is a RecyclerView with a payload-based adapter; a progress tick only
 *     rebinds the single affected card,
 *   - the container package snapshot is fetched on the IO dispatcher, once,
 *   - ExtensionManager caches the catalog and throttles progress (see there).
 *
 * ## Visual language: official Material 3 Expressive components only
 *
 * | Element | Component | Reference |
 * |---|---|---|
 * | App bar | MaterialToolbar (small app bar) | components/TopAppBar.md |
 * | Page actions | MaterialButton (tonal / outlined, per ButtonSamples.kt) | components/Button.md |
 * | Category filter | Chip (filter + Show All menu, per ChipSamples.kt) | components/Chip.md |
 * | Extension card | MaterialCardView (outlined) | components/Card.md |
 * | Icon container | ShapeableImageView + ShapeAppearance.Material3.Corner.Medium | components/Card.md |
 * | Waiting | LoadingIndicator (new in M3E, replaces the spinner) | components/LoadingIndicator.md |
 * | Progress | LinearProgressIndicator (M3E style) | components/ProgressIndicator.md |
 * | Version switch | Chip (filter chip, replaces the blocking dialog) | components/Chip.md |
 *
 * Colours come from ?attr/color* semantic roles (Theme.Dsh extends
 * Theme.Material3Expressive.*). No hand-drawn buttons, no #RRGGBB literals.
 */
class ExtensionStoreActivity : ThemedActivity() {
    /** Settings family: uses the "settings background image" feature. */
    override val usesSettingsBackground: Boolean get() = true

    private val manager by lazy { (application as DshApp).extensionManager }

    /**
     * Whether the engine currently runs in Linux container mode.
     *
     * Linux mode uses a completely different package system: Termux .deb vs Alpine
     * .apk, installed into the global rootfs instead of per-extension directories.
     * So every "what is installed / install / remove" decision here must be
     * dispatched to [LinuxExtensionBridge], never to [ExtensionManager].
     *
     * Computed once: the mode cannot change while this screen is alive (switching
     * modes restarts the engine).
     */
    private val linuxMode: Boolean by lazy {
        EXT_LINUX_DOWNLOAD_ENABLED &&
            EngineModeSelector.isLinuxEnabled(this)
    }

    /** Linux-mode package manager (only used when [linuxMode] is true). */
    private val pkgManager by lazy { LinuxPackageManager.get(this) }

    /**
     * Whether root is actually available (v1.6.21). Only used to annotate
     * rootOnly entries with "needs Root"; never blocks an install.
     */
    private val rootAvailable: Boolean by lazy { Privilege.rootAvailableMinimal() }

    /** Active container distro; package names and availability differ per distro. */
    private val linuxFamily: LinuxRootfsCatalog.Family by lazy {
        LinuxExtensionBridge.activeFamily(this)
    }

    /**
     * Snapshot of installed container packages (package name -> version).
     *
     * 'apk info -v' is a container process call (seconds), so it is fetched
     * exactly once and only off the main thread (see [loadLinuxSnapshot]).
     * Every list render then reads memory only.
     */
    private var linuxInstalled: Map<String, String>? = null

    /** Per-extension selected version id (only meaningful for entries with versions). */
    private fun verPrefs() = getSharedPreferences("ext_versions", MODE_PRIVATE)

    private fun selectedVersion(ext: ExtensionManager.Extension): String? {
        if (ext.versions.isEmpty()) return null
        val v = verPrefs().getString(ext.id, null) ?: return null
        return v.takeIf { id -> ext.versions.any { it.id == id } }
    }

    private fun setSelectedVersion(ext: ExtensionManager.Extension, versionId: String) {
        verPrefs().edit().putString(ext.id, versionId).apply()
    }

    private val uiScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** Task state transitions already reported (dedupes the done/failed toast). */
    private val lastSeenTaskState = mutableMapOf<String, ExtensionManager.TaskState>()

    /** Last task snapshot pushed to the UI; only changed ids trigger a row rebind. */
    private var lastTaskSnapshot: Map<String, ExtensionManager.ExtTask> = emptyMap()

    private lateinit var listView: RecyclerView
    private lateinit var tvSubtitle: TextView
    private lateinit var emptyView: TextView
    private var items: List<ExtensionManager.Extension> = emptyList()

    private val adapter = ExtAdapter()

    /** Current category filter (null = all). Keyed by categoryKey, so language-independent. */
    private var categoryFilter: String? = null

    override fun attachBaseContext(newBase: android.content.Context) {
        super.attachBaseContext(LocaleHelper.wrap(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Follow the app orientation preference; on tablets/landscape the list is
        // width-capped so rows do not stretch across the whole screen.
        OrientationPrefs.applyToSettingsPage(this)
        setContentView(R.layout.activity_extension_store)
        findViewById<MaxWidthLinearLayout>(R.id.extensionStoreBody).maxWidthDp =
            STORE_CONTENT_MAX_WIDTH_DP

        listView = findViewById(R.id.extList)
        tvSubtitle = findViewById(R.id.tvSubtitle)
        emptyView = findViewById(R.id.extEmpty)
        findViewById<MaterialToolbar>(R.id.toolbar).setNavigationOnClickListener { finish() }

        listView.layoutManager = LinearLayoutManager(this)
        listView.adapter = adapter
        // Item animations keep re-laying out under a high-frequency progress stream.
        listView.itemAnimator = null

        items = manager.loadCatalog()
        bindTools()
        buildFilterChips()
        renderAll()
        loadLinuxSnapshot()

        // Download task state stream: progress is restored after an Activity recreate,
        // and tasks keep running in ExtensionManager's process-level scope (background
        // download). This Activity is only one observer.
        lastSeenTaskState.putAll(manager.tasks.value.mapValues { it.value.state })
        lastTaskSnapshot = manager.tasks.value
        uiScope.launch {
            manager.tasks.collect { snapshot ->
                notifyTaskTransitions(snapshot)
                // Only changed ids are rebound: one progress tick now costs one
                // single-card refresh instead of a full list walk.
                val changed = snapshot.filterKeys { id -> lastTaskSnapshot[id] != snapshot[id] }
                lastTaskSnapshot = snapshot
                changed.keys.forEach { refreshRowById(it) }
            }
        }
    }

    /** Re-align orientation on return: the appearance page may have changed it. */
    override fun onResume() {
        super.onResume()
        OrientationPrefs.applyToSettingsPage(this)
    }

    private val progressDialogs = mutableSetOf<MaterialProgressDialog>()

    private fun showProgress(message: CharSequence): MaterialProgressDialog =
        MaterialProgressDialog(this, message).also { progressDialogs.add(it) }

    private fun dismissProgress(progress: MaterialProgressDialog) {
        progressDialogs.remove(progress)
        progress.dismiss()
    }

    override fun onDestroy() {
        progressDialogs.forEach { it.dismiss() }
        progressDialogs.clear()
        listView.adapter = null
        uiScope.cancel()
        super.onDestroy()
    }

    // ================= list =================

    /** A list row: either a section header or one extension card. */
    private sealed class RowItem {
        data class Section(val title: String) : RowItem()
        data class Ext(val ext: ExtensionManager.Extension) : RowItem()
    }

    /**
     * One row = one section header or one extension card.
     */
    /**
     * Plain Adapter, deliberately NOT a ListAdapter.
     *
     * Why: ListAdapter keeps its OWN internal copy of the data and exposes it only
     * through submitList(); getItemCount() reads that internal list. This class used
     * a custom submit() that touched a local `rows` field instead, so ListAdapter's
     * internal list stayed empty and the RecyclerView rendered nothing at all -- the
     * "extension center shows zero extensions" symptom. A plain RecyclerView.Adapter
     * with our own backing list removes that whole class of bug.
     *
     * Diffing is still done where it matters: single rows are refreshed with
     * notifyItemChanged(position, payload) instead of notifyDataSetChanged(), and the
     * full rebuild only happens on filter/install changes.
     */
    private inner class ExtAdapter : RecyclerView.Adapter<RecyclerView.ViewHolder>() {

        private val rows = ArrayList<RowItem>()

        fun positionOfExt(id: String): Int {
            for (i in rows.indices) {
                val r = rows[i]
                if (r is RowItem.Ext && r.ext.id == id) return i
            }
            return -1
        }

        fun submit(newRows: List<RowItem>) {
            rows.clear()
            rows.addAll(newRows)
            notifyDataSetChanged()
        }

        override fun getItemCount(): Int = rows.size

        override fun getItemViewType(position: Int): Int = when (rows[position]) {
            is RowItem.Section -> TYPE_SECTION
            else -> TYPE_EXT
        }

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): RecyclerView.ViewHolder {
            val inflater = LayoutInflater.from(parent.context)
            return if (viewType == TYPE_SECTION) {
                SectionHolder(inflater.inflate(R.layout.item_ext_section, parent, false))
            } else {
                ExtHolder(inflater.inflate(R.layout.item_extension, parent, false))
            }
        }

        override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {
            bind(holder, rows[position], position)
        }

        private fun bind(holder: RecyclerView.ViewHolder, item: RowItem, position: Int) {
            when (item) {
                is RowItem.Section -> (holder as SectionHolder).title.text = item.title
                is RowItem.Ext -> {
                    val refs = (holder as ExtHolder).refs
                    applySegmentShape(refs.card, position)
                    bindExt(refs, item.ext)
                }
            }
        }

        /**
         * Official segmented-list shape for this card.
         *
         * Material 3 defines four grouped-list shapes in
         * ShapeAppearance.Material3.ListItem.*:
         *   First  -> top corners shapeCornerSizeLarge (16dp in M3E),
         *             bottom corners shapeCornerSizeExtraSmall (4dp)
         *   Middle -> all corners ExtraSmall
         *   Last   -> top ExtraSmall, bottom Large
         *   Single -> all corners Large
         * The corners resolve through the theme's shapeCornerSize* tokens, so they
         * follow M3E/theme changes instead of being fixed numbers here. Two consecutive
         * cards are separated by a small gap (see EXT_CARD_GAP_DP) rather than a divider,
         * which is the official grouped-list treatment.
         *
         * "Is this the first/last card of its group" is decided by the neighbouring row
         * being a section header / another extension, so every category becomes one
         * connected stack.
         */
        private fun applySegmentShape(card: com.google.android.material.card.MaterialCardView, position: Int) {
            val prevIsExt = (position - 1) >= 0 && rows[position - 1] is RowItem.Ext
            val nextIsExt = (position + 1) < rows.size && rows[position + 1] is RowItem.Ext
            val style = when {
                !prevIsExt && !nextIsExt -> MaterialR.style.ShapeAppearance_Material3_ListItem_Single
                !prevIsExt -> MaterialR.style.ShapeAppearance_Material3_ListItem_First
                !nextIsExt -> MaterialR.style.ShapeAppearance_Material3_ListItem_Last
                else -> MaterialR.style.ShapeAppearance_Material3_ListItem_Middle
            }
            card.shapeAppearanceModel =
                ShapeAppearanceModel.builder(card.context, style, 0).build()
            // Physical gap between stacked cards (official grouped-list spacing), so
            // the corner change is actually visible. The last card of a group keeps no
            // bottom margin difference: the gap belongs to the card above it.
            (card.layoutParams as? ViewGroup.MarginLayoutParams)?.let { lp ->
                lp.bottomMargin = if (nextIsExt) dp(EXT_CARD_GAP_DP) else dp(GROUP_GAP_DP)
                card.layoutParams = lp
            }
        }
    }

    private class SectionHolder(view: View) : RecyclerView.ViewHolder(view) {
        val title: TextView = view.findViewById(R.id.sectionTitle)
    }

    /** Every mutable control inside one extension card (local refresh touches only these). */
    private class ExtRowRefs(
        val card: MaterialCardView,
        val icon: ShapeableImageView,
        val name: TextView,
        val desc: TextView,
        val dot: View,
        val state: TextView,
        /** Official tonal / filled / outlined action buttons; only one is visible. */
        val actionTonal: MaterialButton,
        val actionFilled: MaterialButton,
        val actionText: MaterialButton,
        val more: MaterialButton,
        val versionScroll: View,
        val versions: ChipGroup,
        val progress: LinearProgressIndicator,
        val loading: LoadingIndicator,
    )

    private class ExtHolder(view: View) : RecyclerView.ViewHolder(view) {
        val refs = ExtRowRefs(
            card = view.findViewById(R.id.extCard),
            icon = view.findViewById(R.id.extIcon),
            name = view.findViewById(R.id.extName),
            desc = view.findViewById(R.id.extDesc),
            dot = view.findViewById(R.id.extDot),
            state = view.findViewById(R.id.extState),
            actionTonal = view.findViewById(R.id.extActionTonal),
            actionFilled = view.findViewById(R.id.extActionFilled),
            actionText = view.findViewById(R.id.extActionText),
            more = view.findViewById(R.id.extMore),
            versionScroll = view.findViewById(R.id.extVersionScroll),
            versions = view.findViewById(R.id.extVersions),
            progress = view.findViewById(R.id.extProgress),
            loading = view.findViewById(R.id.extLoading),
        )
    }

    /** Rebuild the list for the current filter; section headers only appear once per category. */
    private fun renderAll() {
        val shown = items.filter {
            categoryFilter == null ||
                it.categoryKey.ifEmpty { legacyCategoryKey(it.category) } == categoryFilter
        }
        val rows = ArrayList<RowItem>(shown.size + 12)
        var lastCategory: String? = null
        shown.forEach { ext ->
            if (ext.category != lastCategory) {
                lastCategory = ext.category
                rows += RowItem.Section(ext.category)
            }
            rows += RowItem.Ext(ext)
        }
        adapter.submit(rows)
        emptyView.visibility = if (rows.isEmpty()) View.VISIBLE else View.GONE
        refreshHeader()
    }

    /** Find a row by id and rebind it (progress/state updates cost O(1) rows, not O(n)). */
    private fun refreshRowById(id: String) {
        val pos = adapter.positionOfExt(id)
        if (pos >= 0) adapter.notifyItemChanged(pos, PAYLOAD_STATE)
    }

    // ================= page controls (M3E) =================

    /**
     * Page-level actions: check / install all / repair broken.
     *
     * The three buttons live directly in the layout (toolsRow) instead of being built
     * here, because each one is a different official Material 3 style:
     *   - check       -> FilledTonalButtonSample  (?attr/materialButtonTonalStyle)
     *   - install all -> FilledTonalButtonSample  (?attr/materialButtonTonalStyle)
     *   - repair      -> OutlinedButtonSample     (?attr/materialButtonOutlinedStyle)
     * Styles are fixed at construction time by the theme, so picking them in XML is
     * the only way to get the official look without hand-painting a button.
     *
     * The row is not scrollable: three short labels fit on one line. See
     * activity_extension_store.xml.
     */
    private fun bindTools() {
        findViewById<MaterialButton>(R.id.toolCheck).setOnClickListener { runHealthCheck() }
        findViewById<MaterialButton>(R.id.toolInstallAll).setOnClickListener { installAllMissing() }
        findViewById<MaterialButton>(R.id.toolRepair).setOnClickListener { repairBroken() }
    }

    /**
     * Category filter chips, built after the official ChipSamples.kt sample
     * "ChipGroupSingleLineSample":
     *
     *   Row(Modifier.horizontalScroll(...)) {
     *       AssistChip("Show All", leadingIcon = Tune)  -> opens a menu with every option
     *       FilterChip(...)  (leadingIcon = Done when selected, null otherwise)
     *   }
     *
     * The sample's own comment says: when the chip list exceeds the screen width, offer
     * a chip button that opens a menu listing all options, so every option stays
     * reachable without moving the content below. That is exactly what this does --
     * a horizontally scrollable row led by a "Show All" chip whose menu holds every
     * category, rather than squeezing N categories into one equal-width line.
     *
     * Each FilterChip mirrors the sample's leadingIcon rule: Done when checked, gone
     * when not (leadingIcon = null in Compose maps to iconVisible=false here).
     */
    private fun buildFilterChips() {
        val row = findViewById<android.widget.LinearLayout>(R.id.filterRow)
        row.removeAllViews()

        // Leading "Show All" chip: opens the full category menu (official pattern).
        val showAll = Chip(this, null, MaterialR.attr.chipStyle).apply {
            text = getString(R.string.ext_filter_show_all)
            isCheckable = false
            isClickable = true
            setChipIconResource(R.drawable.ic_tune)
            setChipIconVisible(true)
            setOnClickListener { showCategoryMenu(it) }
        }
        row.addView(showAll)

        // One filter chip per category; the "all" state is the absence of a filter,
        // which the Show All chip covers, so it is not repeated here.
        items.map { it.categoryKey.ifEmpty { legacyCategoryKey(it.category) } to it.category }
            .distinctBy { it.first }
            .forEach { (key, label) ->
                val chip = Chip(this, null, MaterialR.attr.chipStyle).apply {
                    text = label
                    isCheckable = true
                    isChecked = categoryFilter == key
                    // Official FilterChipSample: leadingIcon is Done only while selected.
                    if (isChecked) {
                        setChipIconResource(R.drawable.ic_check)
                        setChipIconVisible(true)
                    } else {
                        setChipIconVisible(false)
                    }
                    setOnClickListener {
                        categoryFilter = if (categoryFilter == key) null else key
                        buildFilterChips()
                        renderAll()
                    }
                }
                row.addView(chip)
            }
    }

    /**
     * The "Show All" menu (official DropdownMenu equivalent).
     *
     * Every category plus an "All" entry, so any filter is reachable from one place
     * even when the chip row is scrolled off-screen.
     */
    private fun showCategoryMenu(anchor: View) {
        val entries = items.map { it.categoryKey.ifEmpty { legacyCategoryKey(it.category) } to it.category }
            .distinctBy { it.first }
        val labels = ArrayList<String>(entries.size + 1)
        labels.add(getString(R.string.ext_filter_all))
        entries.forEach { labels.add(it.second) }

        val current = entries.indexOfFirst { it.first == categoryFilter } + 1  // 0 == all
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(R.string.ext_filter_title)
            .setSingleChoiceItems(labels.toTypedArray(), current) { dialog, which ->
                categoryFilter = if (which == 0) null else entries[which - 1].first
                dialog.dismiss()
                buildFilterChips()
                renderAll()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    // ================= state =================

    /**
     * Single state entry point, dispatched by mode.
     *
     * Native mode reads engine/extensions/<id>/ and the MARKER file; Linux mode
     * reads the rootfs package database. Different semantics, both normalized to
     * [ExtensionManager.ExtState] so the UI can share one render path.
     */
    private fun stateOf(ext: ExtensionManager.Extension): ExtensionManager.ExtState {
        if (!linuxMode) return manager.state(ext.id)
        // Linux state is an entry-level fact, not inferred from the selected version:
        // count the default package set and every optional version; any one fully
        // installed means ACTIVATED. The selection only decides what gets installed.
        return when (ExtensionVersionPlan.state(versionInventory(ext))) {
            EntryState.COMPLETE -> ExtensionManager.ExtState.ACTIVATED
            EntryState.PARTIAL -> ExtensionManager.ExtState.DOWNLOADED
            EntryState.NONE -> ExtensionManager.ExtState.NOT_DOWNLOADED
        }
    }

    /** Packages currently installed in the container (name -> version); empty means "none". */
    private fun linuxHave(): Map<String, String> = linuxInstalled ?: emptyMap()

    /**
     * Count the default package set plus every optional version
     * ([ExtensionVersionPlan.inventory]).
     *
     * Package names are mapped for the active distro here (Alpine's openjdk-17 is
     * openjdk17, Ubuntu's is openjdk-17-jdk).
     */
    private fun versionInventory(ext: ExtensionManager.Extension): List<VersionPresence> =
        ExtensionVersionPlan.inventory(
            defaultPackages = LinuxExtensionBridge.packagesOf(ext.packages, linuxFamily),
            versions = ext.versions.map { v ->
                v.id to LinuxExtensionBridge.packagesOf(v.packages, linuxFamily)
            },
            installed = linuxHave(),
        )

    /**
     * Container package snapshot, fetched once on the IO dispatcher.
     *
     * Why it cannot be a plain call in onCreate: 'apk info -v' is a container
     * process call lasting seconds; waiting for it on the main thread is exactly
     * what makes Android show the "app isn't responding" dialog.
     */
    private fun loadLinuxSnapshot() {
        if (!linuxMode) return
        uiScope.launch {
            val have = withContext(Dispatchers.IO) { readLinuxSnapshot() }
            linuxInstalled = have
            renderAll()
        }
    }

    private fun readLinuxSnapshot(): Map<String, String>? {
        if (linuxMode) linuxInstalled = runCatching { pkgManager.installed() }.getOrNull()
        return linuxInstalled
    }

    /** Re-read the snapshot after an install/remove/repair (also off the main thread). */
    private suspend fun refreshLinuxSnapshotFromIo() {
        if (!linuxMode) return
        val have = withContext(Dispatchers.IO) { readLinuxSnapshot() }
        linuxInstalled = have
        renderAll()
    }

    /** Refresh one entry (all other call sites go through here, never through a full rebuild). */
    private fun refreshRow(ext: ExtensionManager.Extension) {
        val state = stateOf(ext)
        refreshRowById(ext.id)
        refreshHeader()
        // The state is computed here (not only inside the binder) so callers that hold
        // a stale row can rely on it; the binder recomputes for payload refreshes.
        if (state == ExtensionManager.ExtState.ACTIVATED) refreshHeader()
    }

    private fun refreshHeader() {
        if (linuxMode) {
            // Linux "installed" counts rootfs packages, a different measure from the
            // native extension directories, hence a different sentence.
            val active = items.count { stateOf(it) == ExtensionManager.ExtState.ACTIVATED }
            val osName = runCatching {
                app.dsh.mobile.engine.LinuxEnvironmentManager.get(this).activeOption().displayName
            }.getOrDefault("Linux")
            tvSubtitle.text = getString(
                R.string.ext_subtitle_linux, osName, active, items.size
            )
            return
        }
        val active = manager.activeCount()
        tvSubtitle.text = getString(
            R.string.ext_subtitle, manager.deviceAbiKey(), active, items.size
        )
    }
    /**
     * Render one extension card (called by the RecyclerView binder and by payload
     * refreshes).
     *
     * All colours come from theme semantic roles: the status dot uses the
     * dshSuccess/Warning/Danger design tokens (which map to official roles such as
     * colorTertiary / colorError), so there are no hardcoded colours left.
     */
    private fun bindExt(refs: ExtRowRefs, ext: ExtensionManager.Extension) {
        // The AI channel (/ext/install) and the UI share the installing state source.
        // The task snapshot is merged in too, so a recreated Activity recovers the
        // "installing" state (background download + progress restore).
        val task = manager.tasks.value[ext.id]
        val downloadingNow = manager.isInstalling(ext.id) ||
            (task != null && (task.state == ExtensionManager.TaskState.QUEUED ||
                task.state == ExtensionManager.TaskState.RUNNING))
        val state = stateOf(ext)

        // Linux mode has no two-step "download then activate" semantics: apk packages
        // are usable as soon as they install, so the copy differs.
        val linuxUnavailable = linuxMode &&
            LinuxExtensionBridge.unavailableReason(ext, linuxFamily) != null
        // linuxOnly entries have no Termux package (gcovr / lcov only exist in Alpine).
        val termuxUnavailable = !linuxMode && ext.linuxOnly
        val (stateLabel, dotColor) = when {
            linuxUnavailable ->
                getString(R.string.ext_linux_state_unavailable) to getColor(COLOR_RED)
            termuxUnavailable ->
                getString(R.string.ext_state_linux_only) to getColor(COLOR_YELLOW)
            downloadingNow ->
                getString(R.string.ext_state_installing) to getColor(COLOR_YELLOW)
            state == ExtensionManager.ExtState.ACTIVATED ->
                (if (linuxMode) getString(R.string.ext_linux_state_installed)
                else if (manager.needsRestart(ext.id)) getString(R.string.ext_state_pending_restart)
                else getString(R.string.ext_state_activated)) to getColor(COLOR_GREEN)
            state == ExtensionManager.ExtState.DOWNLOADED ->
                (if (linuxMode) getString(R.string.ext_linux_state_partial)
                else getString(R.string.ext_state_downloaded)) to getColor(COLOR_YELLOW)
            else ->
                (if (linuxMode) getString(R.string.ext_linux_state_none)
                else getString(R.string.ext_state_none)) to getColor(COLOR_RED)
        }

        // Name / description / icon (the category colour is the only colour anchor
        // in this list, keyed by categoryKey).
        refs.name.text = ext.name
        if (ext.desc.isEmpty()) {
            refs.desc.visibility = View.GONE
        } else {
            refs.desc.visibility = View.VISIBLE
            refs.desc.text = ext.desc
        }
        val tint = categoryColor(ext)
        val resId = ext.iconRes.takeIf { it.isNotEmpty() }
            ?.let { resources.getIdentifier(it, "drawable", packageName) } ?: 0
        if (resId != 0) {
            refs.icon.setImageResource(resId)
            refs.icon.imageTintList = ColorStateList.valueOf(tint)
        } else {
            refs.icon.setImageDrawable(null)
        }
        // The icon container shape/radius comes from the layout
        // (app:shapeAppearance = ShapeAppearance.Material3.Corner.Medium); only the
        // glyph tint is ours, because the category colour is data.

        // Version chips follow: the check mark must appear after install and the
        // selection must update immediately.
        refreshVersionBar(ext, refs)

        // Installed extensions append the actual version (recorded from the Termux
        // repository index during install).
        val ver = if (downloadingNow || state == ExtensionManager.ExtState.NOT_DOWNLOADED) ""
        else if (linuxMode) {
            // Linux: show the version of the packages actually installed (multi-package
            // entries report the first one that has a version).
            val have = linuxHave()
            val insPkgs = ExtensionVersionPlan.installed(versionInventory(ext), selectedVersion(ext))
                ?.packages
                ?: LinuxExtensionBridge.packagesOf(ext.packages, linuxFamily)
            insPkgs.firstNotNullOfOrNull { have[it] }?.let { " v$it" } ?: ""
        } else manager.installedVersion(ext.id)?.let { " v$it" } ?: ""
        // Partially available packages (Ubuntu's android-buildtools lacks aapt2/d8)
        // are flagged on the row too.
        val partial = if (linuxMode) LinuxExtensionBridge.partialNote(ext, linuxFamily) else null
        // rootOnly entries install fine without root but cannot do their job.
        val needsRoot = ext.rootOnly && !rootAvailable
        refs.state.text = buildString {
            append(stateLabel)
            append(ver)
            if (partial != null && !linuxUnavailable) {
                append(SEP_DOT)
                append(getString(R.string.ext_linux_partial_tag, partial))
            }
            if (needsRoot) {
                append(SEP_DOT)
                append(getString(R.string.ext_state_needs_root))
            }
        }
        refs.dot.backgroundTintList = ColorStateList.valueOf(dotColor)

        // Progress: M3E's LoadingIndicator for "unknown duration", the linear indicator
        // once a byte ratio is known.
        if (downloadingNow) {
            // All three official action buttons hide while the row shows progress.
            refs.actionTonal.visibility = View.GONE
            refs.actionFilled.visibility = View.GONE
            refs.actionText.visibility = View.GONE
            refs.more.visibility = View.GONE
            val p = task?.progress ?: 0f
            if (p <= 0f) {
                refs.loading.visibility = View.VISIBLE
                refs.loading.show()
                refs.progress.visibility = View.GONE
                refs.state.text = task?.stage?.ifEmpty { null } ?: stateLabel
            } else {
                refs.loading.visibility = View.GONE
                refs.loading.hide()
                refs.progress.visibility = View.VISIBLE
                refs.progress.isIndeterminate = false
                refs.progress.setProgressCompat((p * 100).toInt(), true)
                refs.state.text = if (p < 0.95f)
                    getString(R.string.ext_downloading_pct, ext.name, (p * 100).toInt())
                else task?.stage?.ifEmpty { null } ?: stateLabel
            }
        } else {
            refs.loading.visibility = View.GONE
            refs.loading.hide()
            refs.progress.visibility = View.GONE
            // The overflow only exists once something is installed (for a fresh entry
            // "download" is already the install).
            refs.more.visibility =
                if (state == ExtensionManager.ExtState.NOT_DOWNLOADED) View.GONE
                else View.VISIBLE
            when {
                linuxUnavailable -> {
                    // No such package in the container: grey out and disable (tapping it
                    // only yields "ERROR: unable to select packages").
                    showAction(refs, ActionStyle.TEXT, getString(R.string.ext_linux_action_unavailable), false)
                    disableAction(refs)
                }
                termuxUnavailable -> {
                    // The reverse case (v1.6.20): the entry only exists in Alpine.
                    // The button is shown but disabled, so the reason stays readable.
                    showAction(refs, ActionStyle.TEXT, getString(R.string.ext_linux_action_unavailable), false)
                    disableAction(refs)
                }
                linuxMode && state == ExtensionManager.ExtState.ACTIVATED -> {
                    showAction(refs, ActionStyle.TEXT, getString(R.string.ext_linux_action_remove), true) { linuxRemove(ext) }
                }
                linuxMode -> {
                    showAction(refs, ActionStyle.TONAL, getString(R.string.ext_linux_action_install), true) { linuxInstall(ext) }
                }
                state == ExtensionManager.ExtState.NOT_DOWNLOADED -> {
                    showAction(refs, ActionStyle.TONAL, getString(R.string.ext_action_download), true) { startDownload(ext) }
                }
                state == ExtensionManager.ExtState.DOWNLOADED -> {
                    showAction(refs, ActionStyle.FILLED, getString(R.string.ext_action_activate), true) { activate(ext) }
                }
                else -> {
                    showAction(refs, ActionStyle.TEXT, getString(R.string.ext_action_deactivate), true) { deactivate(ext) }
                }
            }
        }

        // The visible action button owns the tap (wired in showAction). The card is NOT
        // clickable: both being clickable made the button tap bubble into the card tap,
        // running the action twice (and, for "remove", opening two dialogs).
        refs.card.isClickable = false
        refs.more.setOnClickListener { showMoreMenu(ext, it) }
        // Long-press reinstall stays available on the card background, but the card is
        // not clickable, so a long press cannot be confused with the button action.
        refs.card.isLongClickable = true
        refs.card.setOnLongClickListener {
            confirmReinstall(ext)
            true
        }
    }

    /**
     * Which official MaterialButton style renders the inline action.
     *
     * All three are official M3 styles; none of them draws a border. The previous
     * version used the outlined style for "secondary" states, whose 1dp stroke was the
     * "ugly box" the user reported -- the official treatment for a low-emphasis action
     * is a **text button**, not an outlined one.
     */
    private enum class ActionStyle { TONAL, FILLED, TEXT }

    /**
     * Disable whichever official action button is currently visible.
     *
     * Used by the two "this entry cannot be installed here" branches: the button stays
     * on screen so its label explains why, but tapping it must do nothing (it used to
     * produce "ERROR: unable to select packages").
     */
    private fun disableAction(refs: ExtRowRefs) {
        // All three official buttons get the disabled treatment; whichever one is
        // currently shown is the one the user sees, but the state must hold for all so
        // a later state change cannot re-enable a stale one.
        refs.actionTonal.isEnabled = false
        refs.actionFilled.isEnabled = false
        refs.actionText.isEnabled = false
        // Not clickable either: a disabled MaterialButton still swallows taps in some
        // ROMs when only isEnabled is flipped.
        refs.actionTonal.isClickable = false
        refs.actionFilled.isClickable = false
        refs.actionText.isClickable = false
    }

    /**
     * Show exactly one of the three pre-inflated official buttons and wire its tap.
     *
     * Why three buttons instead of one re-styled button: a MaterialButton's style
     * (tonal / filled / text) is fixed at construction time by the theme, and Material
     * exposes no public API to swap it afterwards.
     *
     * Why the click is wired HERE and not on the card: the visible button is the thing
     * the user taps, so it must own the action. The previous version only bound
     * refs.card.setOnClickListener and never bound the buttons, which is why "tapping
     * the button does nothing while tapping the card background works".
     *
     * Colours: tonal/filled containers are re-pointed at the semantic role (the entry's
     * category colour is data). The text button keeps the official text-button colours
     * and draws **no border** -- the outlined style used earlier was the source of the
     * "ugly box".
     */
    private fun showAction(
        refs: ExtRowRefs,
        style: ActionStyle,
        label: String,
        enabled: Boolean,
        onClick: (() -> Unit)? = null,
    ) {
        val buttons = listOf(
            ActionStyle.TONAL to refs.actionTonal,
            ActionStyle.FILLED to refs.actionFilled,
            ActionStyle.TEXT to refs.actionText,
        )
        buttons.forEach { (s, btn) ->
            val visible = s == style
            btn.visibility = if (visible) View.VISIBLE else View.GONE
            btn.isEnabled = enabled
            btn.isClickable = enabled
            // Drop any listener left on a hidden button so a stale closure cannot fire
            // after the row has been rebound to another extension.
            btn.setOnClickListener(null)
            if (visible) {
                btn.text = label
                // Only the semantic colour role is ours; shape / ripple / typography
                // stay with the official style.
                //
                // Contrast: a tonal container must NOT be painted with the raw accent.
                // The accent is a *dark* blue in this theme, so filling the button with
                // it and leaving the label at its default dark colour gave the reported
                // "dark blue background, black text, unreadable". The official tonal
                // button uses colorSecondaryContainer behind colorOnSecondaryContainer,
                // which is a guaranteed-contrast pair -- so the accent is applied as a
                // *tint over the container role*, not as the container itself.
                when (s) {
                    ActionStyle.TONAL, ActionStyle.FILLED -> {
                        val container = when (s) {
                            ActionStyle.TONAL ->
                                MaterialColors.getColor(btn, MaterialR.attr.colorSecondaryContainer, Color.GRAY)
                            else -> dshColor(R.attr.dshWarning, R.color.warning)
                        }
                        btn.backgroundTintList = ColorStateList.valueOf(container)
                        btn.setTextColor(
                            when (s) {
                                ActionStyle.TONAL ->
                                    MaterialColors.getColor(btn, MaterialR.attr.colorOnSecondaryContainer, Color.BLACK)
                                else -> dshColor(R.attr.dshOnAccent, R.color.on_accent)
                            },
                        )
                    }
                    // Text button: leave the official colours untouched.
                    ActionStyle.TEXT -> {
                        btn.backgroundTintList = null
                        btn.setTextColor(MaterialColors.getColor(btn, androidx.appcompat.R.attr.colorPrimary, Color.BLUE))
                    }
                }
                if (enabled && onClick != null) {
                    btn.setOnClickListener { onClick.invoke() }
                }
            }
        }
    }


    private fun showMoreMenu(ext: ExtensionManager.Extension, anchor: View) {
        if (stateOf(ext) == ExtensionManager.ExtState.NOT_DOWNLOADED) return
        val content = layoutInflater.inflate(R.layout.menu_ext_actions, null)
        val popup = android.widget.PopupWindow(
            content,
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
            true,
        ).apply {
            elevation = dp(10).toFloat()
            setBackgroundDrawable(android.graphics.drawable.ColorDrawable(Color.TRANSPARENT))
            isOutsideTouchable = true
            isClippingEnabled = false
        }
        content.findViewById<View>(R.id.menuReinstall).setOnClickListener {
            popup.dismiss()
            confirmReinstall(ext)
        }
        content.findViewById<View>(R.id.menuUninstall).setOnClickListener {
            popup.dismiss()
            confirmUninstall(ext)
        }
        content.measure(
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        popup.showAsDropDown(anchor, anchor.width - content.measuredWidth, dp(4))
    }

    /**
     * Render the inline version chips (v1.10: official filter chips, replacing the
     * hand-drawn pills).
     *
     * The reason for going inline has not changed: the version is a high-frequency,
     * predictable setting, so a blocking dialog is over-design. Only the pill itself
     * is now an official Chip: checked state, spring motion and light/dark handling
     * all belong to the component.
     */
    private fun refreshVersionBar(ext: ExtensionManager.Extension, refs: ExtRowRefs) {
        // Single-version entries have nothing to choose: hide the row entirely.
        if (ext.versions.size <= 1) {
            refs.versionScroll.visibility = View.GONE
            refs.versions.removeAllViews()
            return
        }
        refs.versionScroll.visibility = View.VISIBLE
        val have = linuxHave()
        val cur = selectedVersion(ext)
        // The highlighted chip follows "which version is actually installed"
        // (ExtensionVersionPlan.highlight), never "which chip was tapped last" --
        // that was the root cause of "switching back still shows not installed".
        val hi = ExtensionVersionPlan.highlight(versionInventory(ext), cur)

        // ── Reuse the existing chips when the version list did not change ──────────
        //
        // The previous implementation always did removeAllViews() + addView(), which
        // destroyed the chip the user had just tapped -- together with the check
        // morph animation that Chip starts on a checked-state change. The result was
        // exactly the reported symptom: "some version chips switch instantly with no
        // animation".
        //
        // Official behaviour: a Chip animates its checked icon and shape when
        // setChecked() flips an *already attached* chip. So the chips are built once
        // per version set and afterwards only have their checked state updated.
        val wanted = ext.versions.map { it.id }
        val current = (0 until refs.versions.childCount).map { refs.versions.getChildAt(it).tag as? String }
        val reuse = current.size == wanted.size && current == wanted

        if (!reuse) {
            refs.versions.removeAllViews()
            ext.versions.forEach { v ->
                val chip = Chip(this).apply {
                    // Version number only: chip width is limited, "OpenJDK 17" would be
                    // truncated, and the entry name (OpenJDK) is already on the line above.
                    text = v.label.substringAfterLast(' ')
                    isCheckable = true
                    isCheckedIconVisible = true
                    tag = v.id
                    // Clicking must give instant visual feedback: the chip flips its
                    // own checked state (official morph animation runs), then the
                    // version logic decides whether a confirmation is needed.
                    setOnClickListener { view ->
                        val chip = view as Chip
                        chip.isChecked = true
                        onPickVersion(ext, v.id, LinuxExtensionBridge.packagesOf(v.packages, linuxFamily))
                    }
                }
                refs.versions.addView(chip)
            }
        }

        // Update text (check marks / partial counts change after an install) and checked
        // state in place -- setChecked on an attached chip animates.
        ext.versions.forEachIndexed { index, v ->
            val chip = refs.versions.getChildAt(index) as? Chip ?: return@forEachIndexed
            val pkgs = LinuxExtensionBridge.packagesOf(v.packages, linuxFamily)
            val n = pkgs.count { have.containsKey(it) }
            val fully = pkgs.isNotEmpty() && n == pkgs.size
            val partially = n > 0 && !fully
            chip.text = buildString {
                append(v.label.substringAfterLast(' '))
                when {
                    fully -> append(CHECK_SUFFIX)
                    partially -> append("  ").append(n).append('/').append(pkgs.size)
                }
            }
            chip.isChecked = hi == v.id
        }
    }

    /**
     * The currently installed version (null = nothing fully installed). Removal must
     * target it, never the selection.
     *
     * [VersionPresence] rather than String?: the latter collapses two opposite
     * situations into one null -- "nothing installed" and "default set installed"
     * (the default version id is null to begin with).
     */
    private fun installedPresence(ext: ExtensionManager.Extension): VersionPresence? =
        ExtensionVersionPlan.installed(versionInventory(ext), selectedVersion(ext))

    /**
     * Version id -> "label (actual package names)".
     *
     * Both are shown because they rarely match in the user's head: the catalog label
     * is "OpenJDK 17" while Alpine calls the package openjdk17 and Ubuntu
     * openjdk-17-jdk. The switch confirmation must say exactly what is removed and
     * what is installed.
     */
    private fun versionName(ext: ExtensionManager.Extension, versionId: String?): String {
        val v = versionId?.let { id -> ext.versions.firstOrNull { it.id == id } }
        val label = v?.label ?: getString(R.string.ext_version_default)
        val pkgs = LinuxExtensionBridge.packagesOf(v?.packages ?: ext.packages, linuxFamily)
        return label + " (" + pkgs.joinToString(" ") + ")"
    }

    /**
     * Tapping a version chip (v1.7.12). Rule: only one version exists in the
     * container at a time, so switching means removing the installed one first.
     *
     * Three cases:
     * - tapping the installed version: nothing to do (it is already highlighted),
     * - that version is already fully installed (multi-version leftovers): record it,
     * - another version is installed: confirm "remove X, then install Y".
     */
    private fun onPickVersion(ext: ExtensionManager.Extension, versionId: String, pkgs: List<String>) {
        val have = linuxHave()
        if (ExtensionVersionPlan.isReady(pkgs, have)) {
            setSelectedVersion(ext, versionId)
            refreshRow(ext)
            return
        }
        // Presence, not String?: when the default set is fully installed its
        // versionId is null, and treating "id == null" as "nothing installed" would
        // silently switch without ever showing the removal confirmation.
        val ins = installedPresence(ext)
        if (ins == null) {
            // Nothing fully installed yet: just record the choice and wait for the
            // main button.
            setSelectedVersion(ext, versionId)
            refreshRow(ext)
            return
        }
        val insName = versionName(ext, ins.versionId)
        val targetName = versionName(ext, versionId)
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(ext.name)
            .setMessage(getString(R.string.ext_version_switch_msg, targetName, insName))
            .setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton(getString(R.string.ext_version_switch_go, insName)) { _, _ ->
                // Removal must name the installed version explicitly: selectedVersion
                // has already moved to the tapped chip.
                linuxRemove(ext, ins.versionId, onRemoved = {
                    setSelectedVersion(ext, versionId)
                    refreshRow(ext)
                })
            }
            .show()
    }
    // ================= actions =================

    private fun onAction(ext: ExtensionManager.Extension) {
        // Linux mode has no two-step download/activate: an apk is usable once
        // installed, so install and remove are single steps.
        if (linuxMode) {
            if (stateOf(ext) == ExtensionManager.ExtState.ACTIVATED) linuxRemove(ext)
            else linuxInstall(ext)
            return
        }
        // linuxOnly entries have no Termux package and their button is already greyed
        // out. This catches keyboard/accessibility paths that bypass the greying and
        // explains why, instead of "Package gcovr is not in the Termux repository index".
        if (ext.linuxOnly) {
            com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                .setTitle(ext.name)
                .setMessage(getString(R.string.ext_state_linux_only_hint))
                .setPositiveButton(android.R.string.ok, null)
                .show()
            return
        }
        when (stateOf(ext)) {
            ExtensionManager.ExtState.NOT_DOWNLOADED -> startDownload(ext)
            ExtensionManager.ExtState.DOWNLOADED -> activate(ext)
            ExtensionManager.ExtState.ACTIVATED -> deactivate(ext)
        }
    }

    /**
     * Linux-mode install: apk add <packages...>.
     *
     * Differences from native mode: installs into the global rootfs, has no
     * "activate" step, and takes noticeably longer (unpacking plus post-install
     * scripts), hence the progress dialog.
     */
    private fun linuxInstall(ext: ExtensionManager.Extension) {
        LinuxExtensionBridge.unavailableReason(ext, linuxFamily)?.let { reason ->
            com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                .setTitle(ext.name)
                .setMessage(getString(R.string.ext_linux_unavailable, reason))
                .setPositiveButton(android.R.string.ok, null)
                .show()
            return
        }
        val ver = selectedVersion(ext)
        val pkgs = LinuxExtensionBridge.resolvePackages(ext, ver, linuxFamily)
            ?: LinuxExtensionBridge.packagesOf(ext.packages, linuxFamily)
        val shownName = ver?.let { id -> ext.versions.firstOrNull { it.id == id }?.label ?: id }
            ?.let { "$ver ($it)" } ?: ext.name
        // rootOnly entries still install without root (they are useful to a root user,
        // and reading --help works), but the dialog must say up front that they cannot
        // do their job yet.
        if (ext.rootOnly && !rootAvailable) {
            com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                .setTitle(ext.name)
                .setMessage(getString(R.string.ext_state_needs_root_hint))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.ext_linux_action_install) { _, _ ->
                    doLinuxInstall(ext, pkgs, ver, shownName)
                }
                .show()
            return
        }
        // Partially available entries are not greyed out, but what is missing must be
        // stated before installing.
        LinuxExtensionBridge.partialNote(ext, linuxFamily)?.let { missing ->
            com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                .setTitle(ext.name)
                .setMessage(getString(R.string.ext_linux_partial_note, missing))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.ext_linux_action_install) { _, _ ->
                    doLinuxInstall(ext, pkgs, ver, shownName)
                }
                .show()
            return
        }
        doLinuxInstall(ext, pkgs, ver, shownName)
    }

    /**
     * Actually run the package install ([linuxInstall]'s confirmed path).
     *
     * [PkgProgressDialog] streams the raw apk add / apt-get output, allows one-tap
     * copy, keeps the window open on failure (to preserve evidence) and can be sent to
     * the background while the user does something else.
     */
    private fun doLinuxInstall(
        ext: ExtensionManager.Extension,
        pkgs: List<String>,
        versionId: String?,
        shownName: String,
    ) {
        PkgProgressDialog.run(
            activity = this,
            title = getString(R.string.ext_linux_installing, shownName, pkgs.joinToString(" ")),
            subtitle = getString(R.string.ext_linux_install_subtitle, pkgs.size, LinuxExtensionBridge.label(linuxFamily)),
            failedTitle = getString(R.string.ext_linux_install_failed, ext.name),
            work = { onLine -> LinuxExtensionBridge.install(this, ext, versionId, onLine) },
            failed = { !it.ok },
            resultText = { it.rawOutput },
            onDone = { r ->
                // The installed table must be re-read after an install, otherwise the
                // status dot keeps showing the cached (stale) state.
                uiScope.launch {
                    refreshLinuxSnapshotFromIo()
                    if (r.ok) {
                        // 'this' inside a coroutine lambda is the CoroutineScope, not the
                        // Activity, so the toast context has to be named explicitly.
                        Toast.makeText(
                            this@ExtensionStoreActivity,
                            getString(R.string.ext_linux_install_done, ext.name),
                            Toast.LENGTH_SHORT
                        ).show()
                    }
                }
            },
        )
    }

    /**
     * Linux-mode remove: apk del <packages...>.
     *
     * Removal no longer trusts selectedVersion: tapping a chip changes the selection
     * immediately, while the user wants to delete what was actually installed. The
     * default is [installedPresence]; only an explicit argument overrides it.
     *
     * @param versionId explicit version to remove; null removes the installed one
     * @param onRemoved callback after a successful removal (the version-switch flow
     *        records the new selection and refreshes afterwards)
     */
    private fun linuxRemove(
        ext: ExtensionManager.Extension,
        versionId: String? = null,
        onRemoved: (() -> Unit)? = null,
    ) {
        // Without an explicit version, remove the installed one. Note that a null
        // presence.versionId means "the default package set is installed" (a legal
        // result, not a failure); resolvePackages(null) resolves back to the default
        // set, so null must not be treated as "not found".
        val target = versionId ?: installedPresence(ext)?.versionId
        val pkgs = LinuxExtensionBridge.resolvePackages(ext, target, linuxFamily)
            ?: LinuxExtensionBridge.packagesOf(ext.packages, linuxFamily)
        if (pkgs.isEmpty()) return
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.ext_uninstall_title, ext.name))
            .setMessage(getString(R.string.ext_linux_uninstall_msg, pkgs.joinToString(" ")))
            .setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton(getString(R.string.ext_dialog_uninstall)) { _, _ ->
                PkgProgressDialog.run(
                    activity = this,
                    title = getString(R.string.ext_linux_removing, ext.name),
                    subtitle = getString(R.string.ext_linux_install_subtitle, pkgs.size, LinuxExtensionBridge.label(linuxFamily)),
                    failedTitle = getString(R.string.ext_linux_remove_failed, ext.name),
                    work = { onLine -> LinuxExtensionBridge.remove(this, ext, target, onLine) },
                    failed = { !it.ok },
                    resultText = { it.rawOutput },
                    onDone = {
                        uiScope.launch {
                            refreshLinuxSnapshotFromIo()
                            onRemoved?.invoke()
                        }
                    },
                )
            }
            .show()
    }

    private fun startDownload(ext: ExtensionManager.Extension) {
        // Enqueue and return: the task runs in the manager's process-level scope
        // (background download, survives leaving this screen) and reports progress
        // through the tasks StateFlow -- this Activity is one observer.
        Toast.makeText(this, getString(R.string.ext_download_start, ext.name), Toast.LENGTH_SHORT).show()
        runCatching { manager.enqueue(ext) }
            .onFailure { e ->
                com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                    .setTitle(getString(R.string.ext_download_failed, ext.name))
                    .setMessage(e.message ?: getString(R.string.ext_unknown_error))
                    .setPositiveButton(android.R.string.ok, null)
                    .show()
            }
        refreshRow(ext)
    }

    /** Report task transitions: toast/dialog on DONE/FAILED (decoupled from enqueue). */
    private fun notifyTaskTransitions(snapshot: Map<String, ExtensionManager.ExtTask>) {
        snapshot.forEach { (id, task) ->
            val last = lastSeenTaskState[id]
            if (last == task.state) return@forEach
            lastSeenTaskState[id] = task.state
            val name = items.firstOrNull { it.id == id }?.name ?: id
            when (task.state) {
                ExtensionManager.TaskState.DONE -> {
                    Toast.makeText(this, getString(R.string.ext_download_done, name), Toast.LENGTH_SHORT).show()
                    refreshHeader()
                }
                ExtensionManager.TaskState.FAILED ->
                    com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                        .setTitle(getString(R.string.ext_download_failed, name))
                        .setMessage(task.error ?: getString(R.string.ext_unknown_error))
                        .setPositiveButton(android.R.string.ok, null)
                        .show()
                else -> {}
            }
        }
    }

    private fun activate(ext: ExtensionManager.Extension) {
        runCatching { manager.activate(ext.id) }
            .onSuccess {
                // Never restart the engine synchronously: waiting for it on the main
                // thread is an ANR (a real incident). The row shows the
                // "takes effect after an engine restart" warning instead.
                Toast.makeText(this, getString(R.string.ext_activate_toast), Toast.LENGTH_SHORT).show()
                refreshRow(ext)
            }
    }

    private fun deactivate(ext: ExtensionManager.Extension) {
        manager.deactivate(ext.id)
        Toast.makeText(this, getString(R.string.ext_deactivate_toast), Toast.LENGTH_SHORT).show()
        refreshRow(ext)
    }

    // ================= one-tap tools (check / install all / repair) =================

    /**
     * One-tap check: a read-only health inspection, reported per row in a dialog.
     *
     * ## Why it must dispatch by mode (fixed in v1.5.1)
     *
     * [ExtensionManager.checkHealth] reads engine/extensions/<id>/MARKER, which is a
     * product of the Termux .deb unpack pipeline. In Linux mode packages land in the
     * global rootfs and there is no MARKER at all, so "installed" is always empty:
     * the check would claim "no extensions installed yet" even right after five
     * successful installs on the very same screen.
     */
    private fun runHealthCheck() {
        if (linuxMode) { runLinuxHealthCheck(); return }
        val progress = showProgress(getString(R.string.ext_checking))
        Thread({
            val health = runCatching { manager.checkHealth() }.getOrElse { emptyList() }
            runOnUiThread {
                dismissProgress(progress)
                if (isFinishing || isDestroyed) return@runOnUiThread
                val installed = health.filter { it.installed }
                if (installed.isEmpty()) {
                    alert(getString(R.string.ext_check_title), getString(R.string.ext_check_none)); return@runOnUiThread
                }
                val broken = installed.filter { !it.ok }
                val detail = if (broken.isEmpty()) ""
                    else broken.joinToString(NEWLINE) { LIST_BULLET + " " + it.name + ": " + it.reason() }
                val msg = if (broken.isEmpty())
                    getString(R.string.ext_check_all_ok, installed.size)
                else getString(R.string.ext_check_summary, installed.size, installed.size - broken.size, broken.size, detail)
                com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                    .setTitle(getString(R.string.ext_check_title))
                    .setMessage(msg)
                    .setPositiveButton(android.R.string.ok, null)
                    .apply {
                        if (broken.isNotEmpty()) setNeutralButton(getString(R.string.ext_repair_go)) { _, _ -> confirmRepair(broken) }
                    }
                    .show()
            }
        }, "ext-health").apply { isDaemon = true; start() }
    }

    /**
     * Linux-mode one-tap check: only asks the rootfs package database, never
     * ExtensionManager.
     *
     * All three verdicts match [bindExt]'s status labels exactly (otherwise the
     * dialog says "available" while the row says "incomplete", which users read as a
     * bug):
     * - every package present -> available,
     * - some packages present -> incomplete,
     * - none present          -> not installed (not counted, not repaired).
     */
    private fun runLinuxHealthCheck() {
        val progress = showProgress(getString(R.string.ext_checking))
        Thread({
            val have = runCatching { pkgManager.installed() }.getOrElse { emptyMap() }
            linuxInstalled = have
            val checked = items.map { it to stateOf(it) }
            val installed = checked.filter {
                it.second == ExtensionManager.ExtState.ACTIVATED ||
                    it.second == ExtensionManager.ExtState.DOWNLOADED
            }
            val partial = installed.filter { it.second == ExtensionManager.ExtState.DOWNLOADED }
            runOnUiThread {
                dismissProgress(progress)
                if (isFinishing || isDestroyed) return@runOnUiThread
                renderAll()
                if (installed.isEmpty()) {
                    alert(getString(R.string.ext_check_title), getString(R.string.ext_linux_check_none))
                    return@runOnUiThread
                }
                val detail = partial.joinToString(NEWLINE) { entry ->
                    // Naming the missing packages is far more useful than "incomplete"
                    // (same source as the per-row partial tag).
                    val missing = LinuxExtensionBridge.partialNote(entry.first, linuxFamily)
                    LIST_BULLET + " " + entry.first.name + (missing?.let { m -> " (missing: $m)" } ?: "")
                }
                val msg = if (partial.isEmpty())
                    getString(R.string.ext_check_all_ok, installed.size)
                else getString(
                    R.string.ext_linux_check_summary,
                    installed.size,
                    installed.size - partial.size,
                    partial.size,
                    detail,
                )
                com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                    .setTitle(getString(R.string.ext_check_title))
                    .setMessage(msg)
                    .setPositiveButton(android.R.string.ok, null)
                    .apply {
                        // Repair reuses repairBroken()'s Linux branch; confirmRepair()
                        // must never run here (that is the Termux download queue, a
                        // different system from the container package database).
                        if (partial.isNotEmpty()) {
                            setNeutralButton(getString(R.string.ext_repair_go)) { _, _ -> repairBroken() }
                        }
                    }
                    .show()
            }
        }, "ext-linux-health").apply { isDaemon = true; start() }
    }

    private fun alert(title: String, msg: String) {
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this).setTitle(title).setMessage(msg)
            .setPositiveButton(android.R.string.ok, null).show()
    }

    /** Install all missing: enqueue every not-installed extension (concurrent downloads). */
    private fun installAllMissing() {
        val missing = items.filter { stateOf(it) == ExtensionManager.ExtState.NOT_DOWNLOADED }
        if (missing.isEmpty()) { alert(getString(R.string.ext_install_all_title), getString(R.string.ext_install_all_none)); return }
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.ext_install_all_title))
            .setMessage(getString(R.string.ext_install_all_msg, missing.size))
            .setPositiveButton(getString(R.string.ext_install_all_go)) { _, _ ->
                if (linuxMode) {
                    // Linux mode adds every package in one apk call: apk resolves the
                    // dependency closure itself, and calling it once per extension
                    // re-parses the index every time (measured: 20 entries took 4+ min).
                    val pkgs = missing.flatMap { LinuxExtensionBridge.packagesOf(it.packages, linuxFamily) }
                        .distinct()
                    val progress = showProgress(getString(R.string.ext_linux_installing_all, pkgs.size))
                    Thread({
                        val r = runCatching { pkgManager.install(pkgs) }
                            .getOrElse { LinuxPackageManager.OpResult(false, pkgs, it.message ?: "unknown error") }
                        runOnUiThread {
                            dismissProgress(progress)
                            if (isFinishing || isDestroyed) return@runOnUiThread
                            linuxInstalled = runCatching { pkgManager.installed() }.getOrNull()
                            Toast.makeText(
                                this,
                                if (r.ok) getString(R.string.ext_install_all_started, missing.size)
                                else getString(R.string.ext_linux_install_failed, missing.size) +
                                    ": " + r.rawOutput.take(200),
                                Toast.LENGTH_LONG
                            ).show()
                            renderAll()
                        }
                    }, "ext-linux-install-all").start()
                } else {
                    missing.forEach { runCatching { manager.enqueue(it) } }
                    Toast.makeText(this, getString(R.string.ext_install_all_started, missing.size), Toast.LENGTH_SHORT).show()
                    refreshHeader()
                }
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    /** Repair broken entries: health-check failures get reinstalled through the same queue. */
    private fun repairBroken() {
        // Linux mode has no MARKER/health-check system: package completeness is
        // guaranteed by apk's own database (apk fix can repair it), so "repair" means
        // re-running apk add for the installed entries.
        if (linuxMode) {
            val progress = showProgress(getString(R.string.ext_checking))
            Thread({
                linuxInstalled = runCatching { pkgManager.installed() }.getOrElse { emptyMap() }
                val partial = items.filter { stateOf(it) == ExtensionManager.ExtState.DOWNLOADED }
                runOnUiThread {
                    dismissProgress(progress)
                    if (isFinishing || isDestroyed) return@runOnUiThread
                    if (partial.isEmpty()) {
                        alert(getString(R.string.ext_repair_title), getString(R.string.ext_repair_none))
                        return@runOnUiThread
                    }
                    val pkgs = partial.flatMap { LinuxExtensionBridge.packagesOf(it.packages, linuxFamily) }.distinct()
                    val p2 = showProgress(getString(R.string.ext_linux_installing_all, pkgs.size))
                    Thread({
                        val r = runCatching { pkgManager.install(pkgs) }
                            .getOrElse { LinuxPackageManager.OpResult(false, pkgs, it.message ?: "unknown error") }
                        runOnUiThread {
                            dismissProgress(p2)
                            if (isFinishing || isDestroyed) return@runOnUiThread
                            linuxInstalled = runCatching { pkgManager.installed() }.getOrNull()
                            Toast.makeText(
                                this,
                                if (r.ok) getString(R.string.ext_repair_started, partial.size)
                                else getString(R.string.ext_unknown_error) + ": " + r.rawOutput.take(200),
                                Toast.LENGTH_LONG
                            ).show()
                            renderAll()
                        }
                    }, "ext-linux-repair").start()
                }
            }, "ext-linux-repair-scan").start()
            return
        }
        val progress = showProgress(getString(R.string.ext_checking))
        Thread({
            val broken = runCatching { manager.checkHealth() }.getOrElse { emptyList() }
                .filter { it.installed && !it.ok }
            runOnUiThread {
                dismissProgress(progress)
                if (isFinishing || isDestroyed) return@runOnUiThread
                if (broken.isEmpty()) { alert(getString(R.string.ext_repair_title), getString(R.string.ext_repair_none)); return@runOnUiThread }
                confirmRepair(broken)
            }
        }, "ext-repair-scan").apply { isDaemon = true; start() }
    }

    /**
     * Native-mode repair confirmation (the Termux download/unpack queue).
     *
     * WARNING: Linux mode must never reach this. It calls [ExtensionManager.enqueue],
     * which is a different system from the container package database (it would unpack
     * .deb files into engine/extensions while nothing changes in the container).
     * Linux repair goes through [repairBroken]'s Linux branch; this is a defence in
     * depth that delegates instead of silently installing the wrong thing.
     */
    private fun confirmRepair(broken: List<ExtensionManager.ExtHealth>) {
        if (linuxMode) {
            android.util.Log.w("ExtStore", "confirmRepair() reached in Linux mode; delegating to repairBroken()")
            repairBroken()
            return
        }
        val detail = broken.joinToString(NEWLINE) { LIST_BULLET + " " + it.name + ": " + it.reason() }
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.ext_repair_title))
            .setMessage(getString(R.string.ext_repair_msg, broken.size, detail))
            .setPositiveButton(getString(R.string.ext_repair_go)) { _, _ ->
                val byId = items.associateBy { it.id }
                var n = 0
                broken.forEach { h -> byId[h.id]?.let { runCatching { manager.enqueue(it) }.onSuccess { n++ } } }
                Toast.makeText(this, getString(R.string.ext_repair_started, n), Toast.LENGTH_SHORT).show()
                refreshHeader()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun confirmUninstall(ext: ExtensionManager.Extension) {
        if (stateOf(ext) == ExtensionManager.ExtState.NOT_DOWNLOADED) return
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.ext_uninstall_title))
            .setMessage(getString(R.string.ext_uninstall_msg, ext.name))
            .setPositiveButton(getString(R.string.ext_dialog_uninstall)) { _, _ ->
                if (linuxMode) {
                    linuxRemove(ext)
                } else {
                    manager.remove(ext.id)   // no auto restart (same as activate): the row warns about the restart
                    refreshRow(ext)
                }
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    /** Reinstall: overwrite by re-downloading (wipe the old directory, then unpack and publish). */
    private fun confirmReinstall(ext: ExtensionManager.Extension) {
        if (stateOf(ext) == ExtensionManager.ExtState.NOT_DOWNLOADED) return
        val installPresence = installedPresence(ext)
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(getString(R.string.ext_reinstall_title))
            .setMessage(
                if (linuxMode)
                    getString(R.string.ext_linux_reinstall_msg, ext.name,
                        (LinuxExtensionBridge.resolvePackages(
                            ext,
                            installPresence?.versionId ?: if (installPresence == null) selectedVersion(ext) else null,
                            linuxFamily,
                        ) ?: LinuxExtensionBridge.packagesOf(ext.packages, linuxFamily)).joinToString(" + "))
                else getString(R.string.ext_reinstall_msg, ext.name, ext.packages.joinToString(" + "))
            )
            .setPositiveButton(getString(R.string.ext_dialog_reinstall)) { _, _ ->
                if (linuxMode) {
                    linuxInstall(ext)   // apk has no "re-download": add again and it overwrites
                    return@setPositiveButton
                }
                Toast.makeText(this, getString(R.string.ext_reinstall_start, ext.name), Toast.LENGTH_SHORT).show()
                runCatching { manager.enqueue(ext) }
                    .onFailure { e ->
                        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                            .setTitle(getString(R.string.ext_download_failed, ext.name))
                            .setMessage(e.message ?: getString(R.string.ext_unknown_error))
                            .setPositiveButton(android.R.string.ok, null)
                            .show()
                    }
                refreshRow(ext)
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    // ================= misc =================

    /**
     * Category colour. Uses [ExtensionManager.Extension.categoryKey] (a stable key)
     * rather than localized display names: when the resource language and the
     * catalog language disagree, neither name matches and every icon falls into the
     * else branch (the "all icons went purple" report).
     */
    private fun categoryColor(ext: ExtensionManager.Extension): Int {
        val key = ext.categoryKey.ifEmpty { legacyCategoryKey(ext.category) }
        return when (key) {
            "lang" -> dshColor(R.attr.dshSuccess, R.color.success)
            "build" -> dshColor(R.attr.dshWarning, R.color.warning)
            "debug" -> dshColor(R.attr.dshDanger, R.color.danger)
            "cross" -> getColor(R.color.accent_alt)
            "media" -> dshColor(R.attr.dshAccent, R.color.accent)
            // Reverse engineering: deep teal. Deliberately not the danger red --
            // reverse-engineering entries would read as a warning area.
            "reverse" -> getColor(R.color.reverse)
            // Terminal tools (purple) / networking (teal). Networking is teal rather
            // than red: sniffing and tunnels are routine operations.
            "cli" -> getColor(R.color.cli)
            "net" -> getColor(R.color.net)
            else -> getColor(R.color.accent_alt)
        }
    }

    /**
     * Fallback for old catalogs without categoryKey: map the display name back to the
     * stable key. The Chinese side compares against resources, never literals.
     */
    private fun legacyCategoryKey(category: String): String = when (category) {
        "Language runtimes", getString(R.string.ext_cat_lang) -> "lang"
        "Build & tooling", getString(R.string.ext_cat_build) -> "build"
        "Debugging", getString(R.string.ext_cat_debug) -> "debug"
        "Cross compiling", getString(R.string.ext_cat_cross) -> "cross"
        "System & media", getString(R.string.ext_cat_media) -> "media"
        "Reverse engineering", getString(R.string.ext_cat_reverse) -> "reverse"
        "Terminal tools", getString(R.string.ext_cat_cli) -> "cli"
        "Networking", getString(R.string.ext_cat_network) -> "net"
        else -> ""
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private companion object {
        // Status colours resolve through the theme resources (companion holds resIds,
        // the instance resolves them), so light/dark and palettes follow.
        val COLOR_RED = R.color.danger
        val COLOR_YELLOW = R.color.warning
        val COLOR_GREEN = R.color.success

        /** Accent colour (follows the palette, so it cannot be fixed in the companion). */
        fun accentColor(ctx: android.content.Context): Int = Accent.current(ctx).argb

        /** Max list content width on tablets/landscape (dp). */
        const val STORE_CONTENT_MAX_WIDTH_DP = 900

        /**
         * Gap between two cards of the same group (dp).
         *
         * This is the official grouped-list separation: consecutive list items are
         * separated by a small gap, not by a divider. It is also what makes the
         * First/Middle/Last corner styles read as one connected stack.
         */
        const val EXT_CARD_GAP_DP = 2

        /** Gap between two groups (after the last card of a category), dp. */
        const val GROUP_GAP_DP = 16

        const val TYPE_SECTION = 0
        const val TYPE_EXT = 1

        /** Payload used for local refreshes (currently: state/progress changed). */
        val PAYLOAD_STATE: Any = Any()

        /** Text fragments reused by the dialogs (kept out of the copy as literals). */
        const val NEWLINE = "\n"
        const val LIST_BULLET = "\u00b7"
        const val SEP_DOT = " \u00b7 "
        const val CHECK_SUFFIX = "  ✓"

        /**
         * Linux-mode download channel switch.
         *
         * Currently true (enabled 2026-11-07 at the user's request).
         *
         * Basis: the whole container package-manager chain was verified on an
         * emulator (x86_64 / Android 14):
         *  - apk update -> "OK: 26337 distinct packages available",
         *  - apk add sway -> 91 packages / 360 MiB from mirrors.aliyun.com,
         *  - apk add grim wlr-protocols foot font-noto -> all succeeded,
         *  - the installed sway actually ran and opened a window (same-round GUI test).
         *
         * Per-distro evidence (v1.6 dual distro):
         *  - Alpine: apk add --no-progress nodejs -> on device "OK: 409 MiB in 88 packages",
         *  - Ubuntu: apt-get -d install -> dpkg -i -> on the emulator sqlite3 installed
         *    and --version works.
         */
        const val EXT_LINUX_DOWNLOAD_ENABLED = true
    }
}
