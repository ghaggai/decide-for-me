package com.ghaggai.decideforme

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.security.MessageDigest
import java.util.Calendar
import java.util.TimeZone

data class Pulse(val value: String, val round: Int?)

/** [followed] is null until the person checks in. */
data class Decision(
    val question: String,
    val yes: Boolean,
    val time: Long,
    val source: String,
    val followed: Boolean? = null,
)

/** Same rules as the Mac app (Sources/Decider.swift). */
object Logic {
    const val LOCK_MILLIS = 60 * 60 * 1000L

    fun parse(body: String): Pulse? =
        try { search(JSONTokener(body).nextValue()) } catch (e: org.json.JSONException) { null }

    private fun search(node: Any?): Pulse? {
        if (node is JSONArray) {
            for (i in 0 until node.length()) search(node.opt(i))?.let { return it }
        }
        if (node is JSONObject) {
            val raw = node.opt("randomness")
            val value = raw as? String
                ?: (raw as? JSONObject)?.optJSONObject("/")?.opt("bytes") as? String
            if (value != null && value.length >= 32) {
                return Pulse(value, node.opt("round") as? Int)
            }
            for (key in node.keys()) search(node.opt(key))?.let { return it }
        }
        return null
    }

    fun answer(beacon: String?, salt: ByteArray, question: String): Boolean {
        val hash = MessageDigest.getInstance("SHA-256")
        hash.update((beacon ?: "").toByteArray())
        hash.update(salt)
        hash.update(question.toByteArray())
        return hash.digest()[0].toInt() and 1 == 1
    }

    fun normalize(question: String): String =
        question.lowercase().split(Regex("[^\\p{L}\\p{N}]+")).filter { it.isNotEmpty() }.joinToString(" ")

    /** The standing answer to this question, if it was asked within the last hour. */
    fun locked(history: List<Decision>, question: String, now: Long): Decision? =
        history.firstOrNull {
            normalize(it.question) == normalize(question) && now - it.time < LOCK_MILLIS
        }

    /** Follow-throughs in a row, newest first. Unanswered check-ins are skipped. */
    fun streak(history: List<Decision>): Int =
        history.mapNotNull { it.followed }.takeWhile { it }.size

    /** The next time the clock reads [minuteOfDay] (minutes after midnight), strictly after [now]. */
    fun nextNudge(now: Long, minuteOfDay: Int, zone: TimeZone = TimeZone.getDefault()): Long {
        val c = Calendar.getInstance(zone)
        c.timeInMillis = now
        c.set(Calendar.HOUR_OF_DAY, minuteOfDay / 60)
        c.set(Calendar.MINUTE, minuteOfDay % 60)
        c.set(Calendar.SECOND, 0)
        c.set(Calendar.MILLISECOND, 0)
        if (c.timeInMillis <= now) c.add(Calendar.DAY_OF_YEAR, 1)
        return c.timeInMillis
    }

    fun toJson(history: List<Decision>): String = JSONArray(history.map {
        JSONObject()
            .put("question", it.question)
            .put("yes", it.yes)
            .put("time", it.time)
            .put("source", it.source)
            .putOpt("followed", it.followed)
    }).toString()

    fun fromJson(text: String): List<Decision> = try {
        val array = JSONArray(text)
        (0 until array.length()).map {
            val o = array.getJSONObject(it)
            Decision(
                o.getString("question"), o.getBoolean("yes"), o.getLong("time"), o.getString("source"),
                if (o.has("followed")) o.getBoolean("followed") else null,
            )
        }
    } catch (e: org.json.JSONException) {
        emptyList()
    }
}
