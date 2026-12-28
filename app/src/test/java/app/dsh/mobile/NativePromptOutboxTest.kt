package app.dsh.mobile

import io.flutter.plugin.common.MethodCall
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativePromptOutboxTest {
    private val data = "message and queued attachments".toByteArray()

    private fun op(
        root: File,
        action: String,
        id: String = "native-q-1234",
        domain: String = "local",
        session: String = "parent",
        shared: List<String> = emptyList(),
        previous: String? = null,
        body: ByteArray = data,
        retry: Boolean = true,
        queueOnly: Boolean = false,
        includeReceipt: Boolean = false,
    ): Any = NativePromptOutbox.run(root, MethodCall("queuedPrompt", mapOf(
        "domain" to domain,
        "sessionId" to session,
        "id" to id,
        "action" to action,
        "payload" to data,
        "previous" to previous,
        "body" to body,
        "retry" to retry,
        "queueOnly" to queueOnly,
        "includeReceipt" to includeReceipt,
        "shared" to shared,
    )))

    @Test
    fun receiptSurvivesReopenWithoutSavingTheDirectMessage() {
        val root = Files.createTempDirectory("direct-retry").toFile()
        val a = "native-q-1234"
        val b = "native-q-5678"
        fun receipt(domain: String = "local", session: String = "parent") =
            (op(root, "list", domain = domain, session = session, includeReceipt = true) as Map<*, *>)["receipt"]
        try {
            assertEquals(a, op(root, "prepare", a))
            assertEquals(a, receipt())
            val record = File(root, "native-outbox").listFiles()!!.single().listFiles()!!.single()
            assertFalse(record.readText().contains(String(data)))
            assertEquals(emptyList<String>(), op(root, "list"))
            org.junit.Assert.assertNull(receipt(domain = "different"))
            org.junit.Assert.assertNull(receipt(session = "other"))
            assertEquals(a, op(root, "prepare", b, previous = a))
            assertEquals(b, op(root, "prepare", b, previous = a, body = "edited".toByteArray()))
            op(root, "complete", a)
            assertEquals(b, receipt())
            op(root, "complete", b)
            org.junit.Assert.assertNull(receipt())
            assertEquals(a, op(root, "prepare", a))
            assertEquals(b, op(root, "prepare", b, previous = a, retry = false))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun queuedRetryKeepsOneTicketAndCannotOverwriteAnExistingItem() {
        val root = Files.createTempDirectory("queued-retry").toFile()
        try {
            val a = "native-q-1234"
            val b = "native-q-2234"
            op(root, "prepare", a)
            assertEquals(a, op(root, "prepare", b, previous = a, queueOnly = true))
            op(root, "save", a)
            val index = op(root, "list", includeReceipt = true) as Map<*, *>
            assertEquals(listOf(a), index["ids"])
            org.junit.Assert.assertNull(index["receipt"])
            assertTrue(runCatching { op(root, "prepare", a) }.isFailure)
            assertArrayEquals(data, op(root, "read", a) as ByteArray)
            assertEquals(b, op(root, "prepare", b, queueOnly = true))
            assertEquals(listOf(a), op(root, "list"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun corruptReceiptNeverHidesQueuedMessages() {
        val root = Files.createTempDirectory("damaged-receipt").toFile()
        try {
            op(root, "save")
            val directory = File(root, "native-outbox").listFiles()!!.single()
            File(directory, "unconfirmed").writeText("native-q-9999")
            val index = op(root, "list", includeReceipt = true) as Map<*, *>
            assertEquals(listOf("native-q-1234"), index["ids"])
            assertEquals("invalid", index["receipt"])
            op(root, "complete", "invalid")
            assertArrayEquals(data, op(root, "read") as ByteArray)
            op(root, "prepare", "native-q-4567")
            assertTrue(runCatching { op(root, "complete", "invalid") }.isFailure)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun durableEntriesAreOrderedAndScopedAndAnIncompleteWriteIsNotAQueueEntry() {
        val root = Files.createTempDirectory("pending-prompts").toFile()
        try {
            op(root, "save", "native-q-1235")
            op(root, "save")
            val directory = File(root, "native-outbox").listFiles()!!.single()
            val partial = File(directory, "pending-678.tmp").apply { writeText("half") }
            assertEquals(listOf("native-q-1234", "native-q-1235"), op(root, "list"))
            assertFalse(partial.exists())
            assertEquals(emptyList<String>(), op(root, "list", domain = "other"))
            assertEquals(emptyList<String>(), op(root, "list", session = "other"))
            assertTrue(runCatching { op(root, "save") }.isFailure)
            assertArrayEquals(data, op(root, "read") as ByteArray)
            op(root, "remove")
            assertEquals(listOf("native-q-1235"), op(root, "list"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun sharedCopiesSurviveQueueingUntilDeliveryOrExplicitRemoval() {
        val root = Files.createTempDirectory("pending-shares").toFile()
        try {
            val shared = File(root, "shared-drafts")
            val source = SharedDraftFiles.Source("memo.txt") { data.inputStream() }
            SharedDraftFiles.stage(shared, SharedDraftFiles.newBatch(), "parent", listOf(source))
            val item = SharedDraftFiles.list(shared, "parent").single()
            op(root, "save")
            assertTrue(item.file.isFile)
            assertArrayEquals(data, op(root, "read") as ByteArray)
            op(root, "remove", shared = listOf(item.id))
            assertFalse(item.file.exists())
            assertEquals(emptyList<String>(), op(root, "list"))
        } finally {
            root.deleteRecursively()
        }
    }
}
