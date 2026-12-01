package app.dsh.mobile

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import app.dsh.mobile.MainActivity.Companion.ImmersiveMode
import app.dsh.mobile.engine.ProfilePluginProvisioner
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

internal class NativeAppearanceExtras(private val activity: NativeChatActivity) {
    private val context get() = activity.applicationContext
    private val prefs get() = context.getSharedPreferences(DshApp.PREFS_UI, Context.MODE_PRIVATE)
    private val imageIo = Executors.newSingleThreadExecutor()
    private var pendingImage: MethodChannel.Result? = null

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "appearanceExtrasBackgroundGet" -> {
                readBackground(result)
                return true
            }
            "appearanceExtrasBackgroundPick" -> {
                pickBackground(result)
                return true
            }
            "appearanceExtrasBackgroundClear" -> {
                readBackground(result, includePhoto = false) { CustomVisualPref.clearSettingsBg(context) }
                return true
            }
            "appearanceExtrasBackgroundSet" -> {
                readBackground(result, includePhoto = false) {
                    val change = (call.arguments as? Map<*, *>)?.entries?.singleOrNull()
                        ?: throw IllegalArgumentException("Expected one background preference")
                    val value = change.value as? Int
                        ?: throw IllegalArgumentException("Invalid background preference")
                    when (change.key) {
                        "alpha" -> {
                            require(value in 0..100)
                            CustomVisualPref.setSettingsBgAlpha(context, value)
                        }
                        "blur" -> {
                            require(value in 0..75)
                            CustomVisualPref.setSettingsBgBlur(context, value)
                        }
                        else -> throw IllegalArgumentException("Unknown background preference")
                    }
                }
                return true
            }
        }
        val operation: () -> Map<String, Any> = when (call.method) {
            "appearanceExtrasGet" -> ::snapshot
            "appearanceExtrasSet" -> {
                {
                    update(call.arguments)
                    snapshot()
                }
            }
            else -> return false
        }
        runCatching(operation).fold(
            onSuccess = result::success,
            onFailure = {
                val code = if (it is IllegalArgumentException) "appearance_extras_invalid"
                    else "appearance_extras_failed"
                result.error(code, null, null)
            },
        )
        return true
    }

    private fun pickBackground(result: MethodChannel.Result) {
        if (pendingImage != null) {
            result.error("appearance_background_busy", null, null)
            return
        }
        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
            type = "image/*"
            addCategory(Intent.CATEGORY_OPENABLE)
        }
        pendingImage = result
        @Suppress("DEPRECATION")
        runCatching { activity.startActivityForResult(intent, REQUEST_BACKGROUND) }.onFailure {
            pendingImage = null
            result.error("appearance_background_picker_unavailable", null, null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_BACKGROUND) return false
        val pending = pendingImage ?: return true
        pendingImage = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pending.success(mapOf("cancelled" to true))
        } else {
            readBackground(pending) { check(CustomVisualPref.importSettingsBg(context, uri)) }
        }
        return true
    }

    private fun readBackground(
        result: MethodChannel.Result,
        includePhoto: Boolean = true,
        update: () -> Unit = {},
    ) {
        imageIo.execute {
            val reply = runCatching {
                update()
                buildMap<String, Any?> {
                    if (includePhoto) put("photo", backgroundPhoto())
                    put("alpha", CustomVisualPref.settingsBgAlpha(context))
                    put("blur", CustomVisualPref.settingsBgBlur(context))
                }
            }
            activity.runOnUiThread {
                if (!activity.isDestroyed) reply.fold(result::success) {
                    result.error("appearance_background_failed", null, null)
                }
            }
        }
    }

    private fun backgroundPhoto(): ByteArray? {
        val file = CustomVisualPref.settingsBgFile(context) ?: return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 1080) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val bitmap = BitmapFactory.decodeFile(file.path, options) ?: return null
        return try {
            ByteArrayOutputStream().use { out ->
                check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, out))
                out.toByteArray()
            }
        } finally {
            bitmap.recycle()
        }
    }

    fun close() {
        pendingImage?.success(mapOf("cancelled" to true))
        pendingImage = null
        imageIo.shutdown()
    }

    private fun snapshot(): Map<String, Any> = mapOf(
        "orientation" to OrientationPrefs.get(activity).key,
        "immersive" to MainActivity.immersiveMode(context).name.lowercase(),
        "dock" to CustomVisualPref.islandDock(context).name.lowercase(),
        "zoom" to prefs.getInt(KEY_PAGE_SCALE, DEFAULT_PAGE_SCALE).coerceIn(MIN_PAGE_SCALE, MAX_PAGE_SCALE),
        "officialMobileLayout" to MainActivity.officialMobileUiEnabled(context),
    )

    private fun update(raw: Any?) {
        val change = (raw as? Map<*, *>)?.entries?.singleOrNull()
            ?: throw IllegalArgumentException("Expected one appearance preference")
        val value = change.value
        when (change.key) {
            "orientation" -> {
                val mode = OrientationMode.entries.firstOrNull { it.key == value }
                    ?: throw IllegalArgumentException("Invalid orientation")
                OrientationPrefs.set(context, mode)
            }
            "immersive" -> {
                val mode = ImmersiveMode.entries.firstOrNull { it.name.lowercase() == value }
                    ?: throw IllegalArgumentException("Invalid immersive mode")
                MainActivity.setImmersiveMode(context, mode)
            }
            "dock" -> {
                val dock = IslandDock.entries.firstOrNull { it.name.lowercase() == value }
                    ?: throw IllegalArgumentException("Invalid dock")
                CustomVisualPref.setIslandDock(context, dock)
            }
            "zoom" -> {
                require(
                    value is Int && value in MIN_PAGE_SCALE..MAX_PAGE_SCALE &&
                        (value - MIN_PAGE_SCALE) % SCALE_STEP == 0,
                ) { "Invalid Web zoom" }
                prefs.edit().putInt(KEY_PAGE_SCALE, value).apply()
            }
            "officialMobileLayout" -> {
                require(value is Boolean) { "Invalid mobile layout state" }
                MainActivity.setOfficialMobileUiEnabled(context, value)
                // The engine boot applies the bundle intent while the profile is not in use.
                ProfilePluginProvisioner.requestEnabled(context, ProfilePluginProvisioner.MOBILE_LAYOUT_PKG, value)
            }
            else -> throw IllegalArgumentException("Unknown appearance preference")
        }
    }

    private companion object {
        const val REQUEST_BACKGROUND = 4312
        // Shared with MainActivity.readUiPrefs and AppearanceActivity.
        const val KEY_PAGE_SCALE = "page_scale"
        const val DEFAULT_PAGE_SCALE = 90
        const val MIN_PAGE_SCALE = 50
        const val MAX_PAGE_SCALE = 150
        const val SCALE_STEP = 5
    }
}
