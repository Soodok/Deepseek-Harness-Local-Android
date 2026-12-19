package app.dsh.mobile.engine

import java.io.File
import org.json.JSONObject

/** Package metadata is diagnostic evidence, not the result of executing the selected Node. */
internal data class LinuxNodeMetadata(val version: String?, val requirement: String?) {
    val compatible: Boolean?
        get() {
            val v = version?.takeIf { stable.matches(it) } ?: return null
            // Only interpret the exact range shipped by DSH 0.3. Unknown ranges stay unknown.
            if (requirement != "^24.22.3 || >=26.13.1") return null
            return (v.startsWith("24.") && NativePluginCheck.compareSemver(v, "24.22.3") >= 0) ||
                NativePluginCheck.compareSemver(v, "26.13.1") >= 0
        }

    companion object {
        private val stable = Regex("""\d+\.\d+\.\d+""")
        private val revision = Regex("""-r\d+$""")
        private val define = Regex("""#define\s+NODE_(MAJOR|MINOR|PATCH)_VERSION\s+(\d+)\s*""")

        fun inspect(manifest: File, rootfs: File, officialTarball: Boolean): LinuxNodeMetadata {
            val requirement = runCatching {
                if (!manifest.isFile || manifest.length() !in 1..262144L) return@runCatching null
                JSONObject(manifest.readText()).optJSONObject("engines")?.optString("node")?.trim()
                    ?.takeIf { it.isNotEmpty() }
            }.getOrNull()
            val source = if (officialTarball) "opt/node/include/node/node_version.h" else "lib/apk/db/installed"
            val version = runCatching {
                File(rootfs, source).takeIf { it.isFile }?.useLines {
                    if (officialTarball) headerVersion(it) else apkVersion(it)
                }
            }.getOrNull()
            return LinuxNodeMetadata(version, requirement)
        }

        internal fun headerVersion(lines: Sequence<String>): String? {
            val fields = lines.mapNotNull { define.matchEntire(it)?.destructured }
                .associate { (key, value) -> key to value }
            val major = fields["MAJOR"] ?: return null
            val minor = fields["MINOR"] ?: return null
            val patch = fields["PATCH"] ?: return null
            return "$major.$minor.$patch"
        }

        internal fun apkVersion(lines: Sequence<String>): String? {
            var node = false
            for (line in lines) {
                when {
                    line.isBlank() -> node = false
                    line.startsWith("P:") -> node = line == "P:nodejs" || line == "P:nodejs-current"
                    node && line.startsWith("V:") ->
                        return line.removePrefix("V:").replace(revision, "").takeIf { stable.matches(it) }
                }
            }
            return null
        }
    }
}
