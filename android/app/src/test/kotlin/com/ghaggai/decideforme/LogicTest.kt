package com.ghaggai.decideforme

import org.junit.Assert.assertEquals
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
}
