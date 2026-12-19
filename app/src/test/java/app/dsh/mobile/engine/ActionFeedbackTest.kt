package app.dsh.mobile.engine

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ActionFeedbackTest {
    @Test fun replayUsesWholeVerdictAndBatchCannotOverrideFailure() {
        val replay = JSONObject("""{"ok":true,"memoryId":"x","verified":true,"steps":[{"status":"skipped"},{"status":"ok","verified":true}]}""")
        assertTrue(ActionFeedback.parse(200, replay.toString()).verified)
        replay.put("verified", false)
        assertFalse(ActionFeedback.parse(200, replay.toString()).verified)
        assertFalse(ActionFeedback.parse(200, """{"ok":true,"verified":false,"steps":[{"ok":true,"verified":true}]}""").verified)
        assertFalse(ActionFeedback.parse(200, """{"ok":true,"steps":[{"ok":true,"asserted":false,"verified":true}]}""").verified)
    }

    @Test fun replayMatchesNewClockDescriptionWithoutConfusingOldLabelsOrState() {
        val clock = "pkg:com.google.android.deskclock"
        val before = setOf(clock, "Timer", "d:Stopwatch")
        val after = setOf(clock, "Stopwatch", "d:Start")
        val target = listOf("Start")
        assertTrue(ActionFeedback.replayProof(target, before, after))
        assertFalse(ActionFeedback.replayProof(target, before + "Start", after))
        assertFalse(ActionFeedback.replayProof(target, before + "d:Start", after))
        assertFalse(ActionFeedback.replayProof(target, before, before + "d:Start later"))
        assertFalse(ActionFeedback.replayProof(listOf("v:Start"), before, after))
        assertFalse(ActionFeedback.replayProof(listOf("v:Start"), before, before + "o:Start"))
        assertFalse(ActionFeedback.replayProof(target, before, setOf("pkg:other", "d:Start")))
        assertFalse(ActionFeedback.replayProof(target, before, before + "p:Start"))
    }

    @Test fun replayRequiresNewAndSpecificEvidence() {
        val before = setOf("pkg:A", "Settings", "o:Music")
        val expected = listOf("pkg:A", "Settings", "v:Music")
        assertFalse(ActionFeedback.replayProof(expected, before, before))
        assertFalse(ActionFeedback.replayProof(expected, before, setOf("pkg:A", "Settings", "Music")))
        assertTrue(ActionFeedback.replayProof(expected, before, setOf("pkg:A", "Settings", "v:Music")))
        assertFalse(ActionFeedback.replayProof(expected, before, setOf("pkg:B", "v:Music")))
        assertFalse(ActionFeedback.replayProof(listOf("pkg:A"), before, before))
        assertTrue(ActionFeedback.replayProof(listOf("Result"), before, setOf("pkg:A", "Result")))
    }

    @Test fun automaticReuseNeedsFreshConfirmedMemory() {
        val e = MemoryEntry(id="x", pkg="a", createdAt=1, intent="go", pending=false, appVersion="1")
        assertTrue(ActionFeedback.reusable(e, "1", 1000))
        assertFalse(ActionFeedback.reusable(e.copy(pending=true), "1", 1000))
        assertFalse(ActionFeedback.reusable(e, "2", 1000))
        assertFalse(ActionFeedback.reusable(e, "1", 100L * 86400000))
    }

    @Test fun httpSuccessIsNotProof() {
        fun read(s: String) = ActionFeedback.parse(200, s)
        assertEquals("error", read("""{ "ok" : false }""").decision)
        assertEquals("unknown", read("""{"ok":"true"}""").decision)
        assertEquals("unknown", read("oops").decision)
        assertEquals("ok", read("""{"ok":true,"nested":{"ok":false}}""").decision)
        assertFalse(read("""{"ok":true}""").verified)
        assertTrue(read("""{"ok":true,"verified":true}""").verified)
        assertFalse(ActionFeedback.parse(504, """{"ok":true,"verified":true}""").verified)
        assertEquals("refused", read("""{"ok":false,"terminationReason":"paused"}""").decision)
    }

    @Test fun lastStepAndWholeTaskMatter() {
        val result = JSONObject("""{"ok":true,"steps":[{"ok":true,"verified":true},{"ok":true,"verified":false}]}""")
        assertFalse(ActionFeedback.parse(200, result.toString()).verified)
        result.getJSONArray("steps").getJSONObject(1).put("verified", true)
        assertTrue(ActionFeedback.parse(200, result.toString()).verified)
        result.put("userInterference", true)
        assertFalse(ActionFeedback.parse(200, result.toString()).verified)
        assertFalse(ActionFeedback.parse(200, result.toString()).canLearn(2))
        assertFalse(ActionFeedback.parse(200, """{"ok":false}""").canLearn(2))
    }

    @Test fun noLearningFromOptimisticOrSkippedEnd() {
        val steps = JSONArray("""[{"status":"ok","verified":true}]""")
        assertTrue(ActionFeedback.loopVerified(steps))
        steps.getJSONObject(0).put("optimisticPass", true)
        assertFalse(ActionFeedback.loopVerified(steps))
        assertFalse(ActionFeedback.loopVerified(JSONArray("""[{"status":"skipped"}]""")))
    }

    @Test fun failuresAreSanitizedAndPersisted() {
        val e = MemoryEntry(id="one", pkg="example", intent="open", createdAt=1)
        val failed = e.afterMiss("verify-failed: personal text", 42)
        val saved = MemoryCodec.decodeEntry(MemoryCodec.encodeEntry(failed))
        assertEquals("verify-failed", saved.lastFailure)
        assertEquals(42L, saved.lastFailureAt)
        assertEquals("", saved.afterHit(50).lastFailure)
        assertEquals("", MemoryCodec.decodeEntry(JSONObject("""{"id":"one","pkg":"example","intent":"open"}""")).lastFailure)
        assertFalse(ActionFeedback.penalize("interrupted: thread"))
        assertFalse(ActionFeedback.penalize("protected-page"))
        assertTrue(ActionFeedback.penalize("anchor-mismatch"))
    }
}
