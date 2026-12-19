package app.dsh.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class WorkspaceDedupeTest {
    private fun row(id: String, path: String, vararg sessions: String) =
        WorkspaceDedupe.Record(id, path, "", sessions.toList(), "", "")

    @Test
    fun posixNamesAreNotWindowsAliases() {
        val rows = listOf(
            row("a", "/home/a/b"), row("b", "/home/a\\b"), row("c", "/home/a/b "),
            row("d", "/home/A/b"), row("e", "/home/link/../a/b"),
        )
        val plan = WorkspaceDedupe.plan(rows.map { it.id }, rows)
        assertFalse(plan.changed)
        assertEquals(rows, plan.keep)
    }

    @Test
    fun mergeKeepsOrderAndEverySessionExactlyOnce() {
        val plan = WorkspaceDedupe.plan(
            listOf("b", "b", "a"),
            listOf(
                row("a", "/x//project/", "s1", "s3"),
                row("b", "/x/project", "s2", "s2", "s1"),
                row("unlisted", "/other", "s4"),
                row("c", "/x/./project", "s5"),
            ),
        )
        assertEquals(listOf("b", "unlisted"), plan.order)
        assertEquals(listOf("b", "unlisted"), plan.keep.map { it.id })
        assertEquals(listOf("s2", "s1", "s3", "s5"), plan.keep.first().sessionIds)
        assertEquals(listOf("s4"), plan.keep.last().sessionIds)
        assertFalse(WorkspaceDedupe.plan(plan.order, plan.keep).changed)
    }
}
