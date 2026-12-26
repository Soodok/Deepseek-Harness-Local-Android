package app.dsh.mobile

import io.flutter.plugin.common.MethodCall
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID

/** Local, per-session outbox. Only explicitly queued messages retain their payload. */
internal object NativePromptOutbox {
    private val ticket = Regex("native-q-[0-9]{1,20}")
    private const val INVALID_RECEIPT = "invalid"
    private val digestPattern = Regex("[A-Za-z0-9+/]{43}=")

    private fun write(file: File, bytes: ByteArray) {
        val dir = requireNotNull(file.parentFile)
        check(dir.isDirectory || dir.mkdirs())
        val tmp = File.createTempFile("pending-", ".tmp", dir)
        try {
            tmp.outputStream().use {
                it.write(bytes)
                it.fd.sync()
            }
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING)
        } finally {
            tmp.delete()
        }
    }

    // A direct send stores only its id and a fingerprint of text and ordered
    // attachment names/bytes. Never restore permissions or issue an RPC here.
    private fun receiptId(receipt: File): String? {
        if (!receipt.exists()) return null
        if (receipt.length() !in 1L..128L) return INVALID_RECEIPT
        val text = receipt.readText()
        val id = text.substringBefore('\n')
        return if (ticket.matches(id) && digestPattern.matches(text.substringAfter('\n', ""))) {
            id
        } else INVALID_RECEIPT
    }

    @Synchronized
    fun run(root: File, call: MethodCall): Any {
        val session = requireNotNull(call.argument<String>("sessionId"))
        val domain = requireNotNull(call.argument<String>("domain"))
        require(session.isNotBlank() && session.length <= 256)
        val key = UUID.nameUUIDFromBytes("${domain.length}:$domain$session".toByteArray())
        val directory = File(root, "native-outbox/$key")
        val receipt = File(directory, "unconfirmed")
        val action = call.argument<String>("action")
        if (action == "list") {
            val entries = if (directory.exists()) checkNotNull(directory.listFiles()) else emptyArray<File>()
            // The writer holds this same lock. Only interrupted writes remain.
            entries.filter { it.name.endsWith(".tmp") }.forEach { it.delete() }
            val ids = entries.filter { it.isFile && ticket.matches(it.name) }.map { it.name }.sorted()
            if (call.argument<Boolean>("includeReceipt") != true) return ids
            // If a retry was durably queued just before exit, the queue owns its id.
            val pending = runCatching { receiptId(receipt) }.getOrElse { INVALID_RECEIPT }
            if (pending != null && pending in ids) {
                runCatching { Files.deleteIfExists(receipt.toPath()) }
            }
            return mapOf("ids" to ids, "receipt" to pending?.takeUnless { it in ids })
        }
        val id = requireNotNull(call.argument<String>("id"))
        if (action == "complete" && id == INVALID_RECEIPT) {
            // Explicit user acknowledgement only. Never discard a newer valid receipt.
            check(receiptId(receipt) == INVALID_RECEIPT)
            Files.deleteIfExists(receipt.toPath())
            return true
        }
        require(ticket.matches(id))
        val file = File(directory, id)
        return when (action) {
            "prepare" -> {
                val previous = receiptId(receipt)
                check(previous != INVALID_RECEIPT && previous == call.argument<String>("previous"))
                val body = requireNotNull(call.argument<ByteArray>("body"))
                val fingerprint = java.util.Base64.getEncoder().encodeToString(
                    MessageDigest.getInstance("SHA-256").digest(body)
                )
                val same = previous != null && call.argument<Boolean>("retry") == true &&
                    receipt.readText() == "$previous\n$fingerprint"
                val chosen = if (same) requireNotNull(previous) else id
                check(!File(directory, chosen).exists())
                if (!same && call.argument<Boolean>("queueOnly") != true) {
                    write(receipt, "$chosen\n$fingerprint".toByteArray())
                }
                chosen
            }
            "complete" -> {
                if (receiptId(receipt) == id) Files.deleteIfExists(receipt.toPath())
                true
            }
            "read" -> file.readBytes()
            "save" -> {
                val payload = requireNotNull(call.argument<ByteArray>("payload"))
                check(!file.exists())
                write(file, payload)
                true
            }
            "remove" -> {
                // If interrupted here, the queue record still holds all bytes.
                // A receipt retry reuses its id, including across process death.
                val shared = File(root, "shared-drafts")
                for (attachment in call.argument<List<String>>("shared").orEmpty()) {
                    SharedDraftFiles.remove(shared, session, attachment)
                }
                Files.deleteIfExists(file.toPath())
                true
            }
            else -> error("Unknown outbox operation")
        }
    }
}
