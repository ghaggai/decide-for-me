package com.ghaggai.decideforme

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.SecureRandom

class LogicTest {
    private val hex = "ab".repeat(64)
    private fun decision(followed: Boolean?, time: Long = 0) = Decision("q", true, time, "s", followed)

    @Test fun parsesBothValueForms() {
        assertEquals(Pulse(hex, 7), Logic.parse("""[{"round":7},{"data":{"randomness":"$hex","round":7}}]"""))
        assertEquals(hex, Logic.parse("""{"payload":{"randomness":{"/":{"bytes":"$hex"}}}}""")?.value)
        assertNull(Logic.parse("<html>"))
    }

    @Test fun locksTheSameQuestionForAnHour() {
        val history = listOf(Decision("Skip breakfast?", true, 1000, "s"))
        assertEquals(history[0], Logic.locked(history, "skip   BREAKFAST", 2000))
        assertNull(Logic.locked(history, "skip breakfast", 1000 + Logic.LOCK_MILLIS))
    }

    @Test fun countsTheStreak() {
        assertEquals(2, Logic.streak(listOf(null, true, null, true, false, true).map { decision(it) }))
        assertEquals(0, Logic.streak(listOf(decision(false), decision(true))))
    }

    @Test fun picksTheNextNudgeTime() {
        val utc = java.util.TimeZone.getTimeZone("UTC")
        val midnight = java.util.Calendar.getInstance(utc).apply {
            clear(); set(2026, java.util.Calendar.DECEMBER, 9)
        }.timeInMillis
        val hour = 3_600_000L
        val day = 24 * hour
        val now = midnight + 10 * hour
        assertEquals(midnight + day + 9 * hour, Logic.nextNudge(now, 9 * 60, utc))
        assertEquals(midnight + 11 * hour + 30 * 60_000, Logic.nextNudge(now, 11 * 60 + 30, utc))
        assertEquals(midnight + day + 10 * hour, Logic.nextNudge(now, 10 * 60, utc))
    }

    @Test fun savesAndLoads() {
        val history = listOf(decision(null, 1), decision(true, 2), decision(false, 3))
        assertEquals(history, Logic.fromJson(Logic.toJson(history)))
    }

    @Test fun isCloseToFair() {
        val random = SecureRandom()
        val yes = (1..10_000).count {
            Logic.answer(hex, ByteArray(32).also(random::nextBytes), "q")
        }
        assertTrue("$yes of 10000", yes in 4700..5300)
    }

    private val utc = java.util.TimeZone.getTimeZone("UTC")
    private val hour = 3_600_000L
    private fun midnight() = java.util.Calendar.getInstance(utc).apply {
        clear(); set(2026, java.util.Calendar.DECEMBER, 9)
    }.timeInMillis

    @Test fun v1HistoryStillLoads() {
        val v1 = """[{"question":"Skip breakfast?","yes":true,"time":1000,"source":"s","followed":false},
            {"question":"Walk","yes":false,"time":2000,"source":"s"}]"""
        val loaded = Logic.fromJson(v1)
        assertEquals(2, loaded.size)
        assertEquals(Decision("Skip breakfast?", true, 1000, "s", false), loaded[0])
        assertEquals("yesno", loaded[1].kind)
        assertNull(loaded[1].followed)
        assertNull(loaded[1].options)
        assertNull(loaded[1].feeling)
    }

    @Test fun savesNewFields() {
        val h = listOf(
            Decision("", true, 1, "s", null, listOf("rice", "eggs"), 1, "relieved", "options"),
            Decision("Quick flip", false, 2, "s", true, null, null, "disappointed", "quick"),
        )
        assertEquals(h, Logic.fromJson(Logic.toJson(h)))
    }

    @Test fun staleBeaconCheck() {
        val now = 10 * 24 * hour
        assertTrue(Logic.isStale(5, now - 7 * hour, 5, now))
        assertFalse(Logic.isStale(5, now - 5 * hour, 5, now))
        assertFalse(Logic.isStale(5, now - 7 * hour, 6, now))
        assertFalse(Logic.isStale(null, null, 5, now))
        assertFalse(Logic.isStale(5, now - 7 * hour, null, now))
        assertEquals(now - 7 * hour, Logic.firstSeenFor(5, now - 7 * hour, 5, now))
        assertEquals(now, Logic.firstSeenFor(5, now - 7 * hour, 6, now))
        assertEquals(now, Logic.firstSeenFor(null, null, 6, now))
    }

    @Test fun parsesOptions() {
        assertEquals(listOf("rice", "eggs", "nothing"), Logic.parseOptions(" rice, eggs\nnothing ,, Rice\r\n EGGS "))
        assertEquals(emptyList<String>(), Logic.parseOptions(" , \n"))
    }

    @Test fun optionsAnswerMatchesTheSpec() {
        val salt = ByteArray(32) { it.toByte() }
        val options = listOf("Rice", "Eggs!", "nothing")
        val d = java.security.MessageDigest.getInstance("SHA-256").digest(
            hex.toByteArray() + salt + "what to eat".toByteArray() + "|".toByteArray() + "rice|eggs|nothing".toByteArray()
        )
        val v = ((d[0].toLong() and 0xFF) shl 24) or ((d[1].toLong() and 0xFF) shl 16) or
            ((d[2].toLong() and 0xFF) shl 8) or (d[3].toLong() and 0xFF)
        assertEquals((v % 3).toInt(), Logic.answerOptions(hex, salt, "What to eat?", options))
    }

    @Test fun optionsAreCloseToFair() {
        val random = SecureRandom()
        val counts = IntArray(3)
        repeat(9_000) {
            counts[Logic.answerOptions(hex, ByteArray(32).also(random::nextBytes), "q", listOf("a", "b", "c"))]++
        }
        counts.forEach { assertTrue(counts.toList().toString(), it in 2700..3300) }
    }

    @Test fun lockKeysAndLocking() {
        assertEquals("skip breakfast", Logic.lockKey("Skip  breakfast?", null))
        assertEquals("dinner|eggs|rice", Logic.lockKey("Dinner", listOf("Rice", "eggs")))
        assertEquals(Logic.lockKey("Dinner", listOf("Rice", "eggs")), Logic.lockKey("dinner!", listOf("EGGS", "rice")))
        assertEquals("|eggs|rice", Logic.lockKey("", listOf("rice", "eggs")))
        val opt = Decision("", true, 1000, "s", options = listOf("rice", "eggs"), chosen = 0, kind = "options")
        val quick = Decision("Quick flip", true, 1000, "s", kind = "quick")
        val h = listOf(opt, quick)
        assertEquals(opt, Logic.lockedBy(h, Logic.lockKey("", listOf("eggs", "rice")), 2000))
        assertNull(Logic.lockedBy(h, Logic.lockKey("quick flip", null), 2000))
        assertNull(Logic.locked(h, "rice", 2000))
        assertNull(Logic.lockedBy(h, Logic.lockKey("", listOf("eggs", "rice")), 1000 + Logic.LOCK_MILLIS))
    }

    @Test fun labelsAndResults() {
        val opt = Decision("", true, 1, "s", options = listOf("rice", "eggs"), chosen = 1, kind = "options")
        assertEquals("rice / eggs", Logic.labelOf(opt))
        assertEquals("eggs", Logic.resultOf(opt))
        assertEquals("Quick flip", Logic.labelOf(Decision("Quick flip", false, 1, "s", kind = "quick")))
        assertEquals("NO", Logic.resultOf(Decision("q", false, 1, "s")))
        assertEquals("YES", Logic.resultOf(decision(null)))
    }

    @Test fun countsDecisionsSinceMidnight() {
        val now = midnight() + 10 * hour
        val h = listOf(
            decision(null, now - hour), decision(null, midnight() + 1), decision(null, midnight() - 1),
            decision(null, now - 30 * hour),
        )
        assertEquals(2, Logic.decisionsToday(h, now, utc))
        assertTrue(Logic.limitReached(h, 2, now, utc))
        assertFalse(Logic.limitReached(h, 3, now, utc))
        assertFalse(Logic.limitReached(h, 0, now, utc))
        assertEquals(5, Logic.nextLimit(3))
        assertEquals(3, Logic.nextLimit(0))
    }

    @Test fun milestones() {
        assertNull(Logic.milestone(2))
        assertEquals("Streak 3: three in a row", Logic.milestone(3))
        assertEquals("Streak 7: a week of following through", Logic.milestone(7))
        assertNull(Logic.milestone(8))
        listOf(14, 30, 100).forEach { assertTrue(Logic.milestone(it)!!.startsWith("Streak $it: ")) }
    }

    @Test fun feelingSummaryAndTimer() {
        val h = listOf("relieved", "disappointed", "relieved", null).map { decision(null).copy(feeling = it) }
        assertEquals("Relieved 2, disappointed 1", Logic.feelingSummary(h))
        assertEquals("2:00", Logic.timerText(120_000))
        assertEquals("0:05", Logic.timerText(4_001))
        assertEquals("0:00", Logic.timerText(0))
    }

    @Test fun themesAreReadable() {
        assertEquals(listOf("Indigo", "Sunset", "Forest", "Midnight"), Logic.THEMES.map { it.name })
        for (t in Logic.THEMES) {
            assertTrue(t.name, Logic.contrast(t.text, t.bg) >= 4.5)
            assertTrue(t.name, Logic.contrast(t.onAccent, t.accent) >= 4.5)
            assertTrue(t.name, Logic.contrast(t.yes, t.bg) >= 4.5)
            assertTrue(t.name, Logic.contrast(t.no, t.bg) >= 4.5)
            assertTrue(t.name, Logic.contrast(t.accent, t.bg) >= 3.0)
        }
        assertEquals("Indigo", Logic.themeNamed("nope").name)
        assertTrue(Logic.isUnlocked("Indigo", emptySet()))
        assertFalse(Logic.isUnlocked("Sunset", emptySet()))
        assertTrue(Logic.isUnlocked("Sunset", setOf("Sunset")))
    }
}
