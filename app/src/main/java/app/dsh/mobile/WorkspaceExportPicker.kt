package app.dsh.mobile

import android.app.Activity
import android.app.Dialog
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.RelativeSizeSpan
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.ListView
import android.widget.Toast
import app.dsh.mobile.engine.DataExport
import app.dsh.mobile.engine.WorkspaceChoice
import app.dsh.mobile.engine.WorkspaceExportRequest
import app.dsh.mobile.ui.DshDialog
import com.google.android.material.button.MaterialButton
import com.google.android.material.checkbox.MaterialCheckBox
import com.google.android.material.textview.MaterialTextView

/** Both backup screens choose the files before asking the system to create a document. */
internal class WorkspaceExportPicker(private val host: Activity) {
    private var dialog: Dialog? = null
    private var closed = false
    var busy = false
        private set

    fun show(
        onFailure: (Throwable) -> Unit,
        onCancel: () -> Unit = {},
        onConfirm: (WorkspaceExportRequest) -> Unit,
    ) {
        if (busy || closed) return
        busy = true
        Thread({
            val choices = runCatching { DataExport.workspaceChoices(host) }
            host.runOnUiThread {
                if (closed || host.isFinishing || host.isDestroyed) return@runOnUiThread
                choices.mapCatching { rows ->
                    val candidates = rows.map { it.id }.toSet()
                    val selected = candidates.toMutableSet()
                    val allChats = MaterialCheckBox(host).apply {
                        setText(R.string.backup_choose_all_chats)
                        setSingleLine(false)
                        isChecked = true
                        isEnabled = false
                    }
                    var confirmed = false
                    DshDialog(host)
                        .title(R.string.backup_choose_title)
                        .body(choiceList(rows, selected, allChats))
                        .positive(host.getString(R.string.ob_dialog_continue), dismiss = false) {
                            if (closed || confirmed) return@positive
                            if (selected.isEmpty() && !allChats.isChecked) {
                                Toast.makeText(host, R.string.backup_choose_required, Toast.LENGTH_SHORT).show()
                                return@positive
                            }
                            confirmed = true
                            dialog?.dismiss()
                            onConfirm(WorkspaceExportRequest(selected.toSet(), candidates, allChats.isChecked))
                        }
                        .negative(R.string.action_cancel)
                        .onDismiss {
                            busy = false
                            dialog = null
                            if (!closed && !confirmed) onCancel()
                        }
                        .show()
                }.onSuccess { dialog = it }.onFailure {
                    busy = false
                    onFailure(it)
                }
            }
        }, "backup-workspace-list").start()
    }

    fun close() {
        closed = true
        dialog?.dismiss()
        dialog = null
    }

    private fun choiceList(
        rows: List<WorkspaceChoice>,
        selected: MutableSet<String>,
        allChats: MaterialCheckBox,
    ): View {
        // Keep the explanation scrollable too, so the action buttons stay reachable.
        val list = object : ListView(host) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val screen = resources.displayMetrics.heightPixels
                val bound = if (resources.configuration.screenHeightDp < 480) screen / 3 else screen / 2
                super.onMeasure(widthMeasureSpec, View.MeasureSpec.makeMeasureSpec(bound, View.MeasureSpec.AT_MOST))
            }
        }
        list.divider = null
        list.addHeaderView(MaterialTextView(host).apply {
            setText(if (rows.isEmpty()) R.string.backup_choose_empty else R.string.backup_choose_hint)
        }, null, false)
        val toggle = MaterialButton(host, null, androidx.appcompat.R.attr.borderlessButtonStyle).apply {
            isAllCaps = false
        }
        fun updateToggle() {
            val full = selected.size == rows.size
            val action = if (full) R.string.backup_choose_none else R.string.wipe_chats_select_all
            toggle.text = host.getString(R.string.backup_choose_count, selected.size, rows.size, host.getString(action))
            // Never carry an implicit full backup into a partial selection.
            // Preserve an explicit opt-in while the user changes that selection.
            if (full) {
                allChats.isChecked = true
                allChats.isEnabled = false
            } else if (!allChats.isEnabled) {
                allChats.isChecked = false
                allChats.isEnabled = true
            }
        }
        val items = object : BaseAdapter() {
            override fun getCount() = rows.size
            override fun getItem(position: Int) = rows[position]
            override fun getItemId(position: Int) = position.toLong()
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
                val row = getItem(position)
                val check = convertView as? MaterialCheckBox ?: MaterialCheckBox(host)
                check.setOnCheckedChangeListener(null)
                check.setSingleLine(false)
                check.text = SpannableStringBuilder(row.label).apply {
                    if (row.path.isNotBlank() && row.path != row.label) {
                        append('\n')
                        val start = length
                        append(row.path)
                        setSpan(RelativeSizeSpan(0.85f), start, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    }
                }
                check.isChecked = row.id in selected
                check.setOnCheckedChangeListener { _, checked ->
                    if (checked) selected.add(row.id) else selected.remove(row.id)
                    updateToggle()
                }
                return check
            }
        }
        if (rows.isNotEmpty()) {
            updateToggle()
            toggle.setOnClickListener {
                if (selected.size == rows.size) selected.clear() else rows.mapTo(selected) { it.id }
                items.notifyDataSetChanged()
                updateToggle()
            }
            list.addHeaderView(allChats, null, true)
            list.addHeaderView(toggle, null, true)
        }
        list.adapter = items
        return list
    }
}
