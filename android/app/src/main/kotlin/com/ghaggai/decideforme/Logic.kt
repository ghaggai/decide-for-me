package com.ghaggai.decideforme

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.security.MessageDigest
import java.util.Calendar
import java.util.TimeZone

data class Pulse(val value: String, val round: Int?)

/**
 * [followed] is null until the person checks in.
 * [kind] is "yesno", "options" (then [options] and [chosen] are set) or "quick".
 * [feeling] is "relieved" or "disappointed" once the gut-check is answered.
 */
data class Decision(
    val question: String,
    val yes: Boolean,
    val time: Long,
    val source: String,
    val followed: Boolean? = null,
    val options: List<String>? = null,
    val chosen: Int? = null,
    val feeling: String? = null,
    val kind: String = "yesno",
)

/** One of the four colour themes. [onAccent] is the text colour used on top of [accent]. */
data class Palette(
    val name: String,
    val bg: Int,
    val text: Int,
    val accent: Int,
    val onAccent: Int,
    val yes: Int,
    val no: Int,
    val dark: Boolean = false,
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

    /** The standing answer to this yes/no question, if it was asked within the last hour. */
    fun locked(history: List<Decision>, question: String, now: Long): Decision? =
        lockedBy(history, lockKey(question, null), now)

    /** Key used to lock a question: yes/no is the normalized question; options adds the sorted options. */
    fun lockKey(question: String, options: List<String>?): String =
        if (options.isNullOrEmpty()) normalize(question)
        else normalize(question) + "|" + options.map(::normalize).sorted().joinToString("|")

    /** Quick flips are never locked, so they have no key. */
    fun keyOf(d: Decision): String? = if (d.kind == "quick") null else lockKey(d.question, d.options)

    fun lockedBy(history: List<Decision>, key: String, now: Long): Decision? =
        history.firstOrNull { keyOf(it) == key && now - it.time < LOCK_MILLIS }

    /** 2 to 8 options, split on commas or newlines, trimmed, empties dropped, case-insensitive de-duplication. */
    fun parseOptions(text: String): List<String> {
        val seen = HashSet<String>()
        return text.split(',', '\n', '\r').map { it.trim() }.filter { it.isNotEmpty() && seen.add(it.lowercase()) }
    }

    /** Index of the chosen option: first 4 bytes of the digest (big-endian, unsigned) mod n. */
    fun answerOptions(beacon: String?, salt: ByteArray, question: String, options: List<String>): Int {
        val hash = MessageDigest.getInstance("SHA-256")
        hash.update((beacon ?: "").toByteArray())
        hash.update(salt)
        hash.update(normalize(question).toByteArray())
        hash.update("|".toByteArray())
        hash.update(options.map(::normalize).joinToString("|").toByteArray())
        val d = hash.digest()
        var v = 0L
        for (i in 0 until 4) v = (v shl 8) or (d[i].toLong() and 0xFF)
        return (v % options.size).toInt()
    }

    /** The text shown for a question: the question, or the options joined, or "Quick flip". */
    fun labelOf(d: Decision): String = when {
        d.kind == "quick" -> "Quick flip"
        d.question.isNotBlank() -> d.question
        !d.options.isNullOrEmpty() -> d.options.joinToString(" / ")
        else -> d.question
    }

    /** YES, NO, or the chosen option. */
    fun resultOf(d: Decision): String {
        val options = d.options
        val chosen = d.chosen
        if (d.kind == "options" && options != null && chosen != null && chosen in options.indices) return options[chosen]
        return if (d.yes) "YES" else "NO"
    }

    // Stale beacon

    const val STALE_MILLIS = 6 * 60 * 60 * 1000L

    /** True when the beacon has shown the same round for more than six hours. */
    fun isStale(storedRound: Int?, storedFirstSeen: Long?, fetchedRound: Int?, now: Long): Boolean =
        storedRound != null && storedFirstSeen != null && fetchedRound != null &&
            storedRound == fetchedRound && now - storedFirstSeen > STALE_MILLIS

    /** When this round was first seen: kept if the round is unchanged, otherwise now. */
    fun firstSeenFor(storedRound: Int?, storedFirstSeen: Long?, fetchedRound: Int?, now: Long): Long =
        if (storedRound != null && storedFirstSeen != null && storedRound == fetchedRound) storedFirstSeen else now

    fun staleSource(dateText: String) =
        "Beacon last updated $dateText: stale, your device's randomness did most of the work"

    const val STALE_NOTE = "The beacon has not updated in over 6 hours. Your answer still works: your phone's randomness is mixed in."

    // Daily limit

    val DAILY_LIMITS = listOf(3, 5, 10, 0)
    const val DEFAULT_LIMIT = 5
    const val LIMIT_MESSAGE = "That's enough deciding for today. Go do something."

    fun nextLimit(limit: Int): Int = DAILY_LIMITS[(DAILY_LIMITS.indexOf(limit) + 1) % DAILY_LIMITS.size]

    fun limitLabel(limit: Int) = if (limit <= 0) "unlimited" else "$limit per day"

    /** New answers since local midnight. Locked repeats are never stored, so they do not count. */
    fun decisionsToday(history: List<Decision>, now: Long, zone: TimeZone = TimeZone.getDefault()): Int {
        val c = Calendar.getInstance(zone)
        c.timeInMillis = now
        c.set(Calendar.HOUR_OF_DAY, 0)
        c.set(Calendar.MINUTE, 0)
        c.set(Calendar.SECOND, 0)
        c.set(Calendar.MILLISECOND, 0)
        val midnight = c.timeInMillis
        return history.count { it.time >= midnight && it.time <= now }
    }

    fun limitReached(history: List<Decision>, limit: Int, now: Long, zone: TimeZone = TimeZone.getDefault()) =
        limit > 0 && decisionsToday(history, now, zone) >= limit

    // Gut-check and milestones

    const val DISAPPOINTED_NOTE = "That feeling tells you what you wanted. It's still your call."

    fun feelingSummary(history: List<Decision>): String =
        "Relieved ${history.count { it.feeling == "relieved" }}, disappointed ${history.count { it.feeling == "disappointed" }}"

    fun milestone(streak: Int): String? = when (streak) {
        3 -> "Streak 3: three in a row"
        7 -> "Streak 7: a week of following through"
        14 -> "Streak 14: two weeks of following through"
        30 -> "Streak 30: a month of following through"
        100 -> "Streak 100: one hundred in a row"
        else -> null
    }

    fun timerText(millisLeft: Long): String {
        val s = (millisLeft + 999) / 1000
        return "${s / 60}:${(s % 60).toString().padStart(2, '0')}"
    }

    const val TIMER_MILLIS = 2 * 60 * 1000L
    const val TIMER_DONE = "Two minutes done. Keep going or stop, your call."

    // Themes

    val THEMES = listOf(
        Palette("Indigo", 0xFFFFFFFF.toInt(), 0xFF111827.toInt(), 0xFF4F46E5.toInt(), 0xFFFFFFFF.toInt(), 0xFF15803D.toInt(), 0xFFB91C1C.toInt()),
        Palette("Sunset", 0xFFFFF7ED.toInt(), 0xFF431407.toInt(), 0xFFC2410C.toInt(), 0xFFFFFFFF.toInt(), 0xFF166534.toInt(), 0xFF9F1239.toInt()),
        Palette("Forest", 0xFFF0FDF4.toInt(), 0xFF052E16.toInt(), 0xFF166534.toInt(), 0xFFFFFFFF.toInt(), 0xFF166534.toInt(), 0xFFB91C1C.toInt()),
        Palette("Midnight", 0xFF0F172A.toInt(), 0xFFF1F5F9.toInt(), 0xFF818CF8.toInt(), 0xFF0F172A.toInt(), 0xFF4ADE80.toInt(), 0xFFF87171.toInt(), dark = true),
    )

    fun themeNamed(name: String?): Palette = THEMES.firstOrNull { it.name == name } ?: THEMES[0]

    fun isUnlocked(name: String, unlocked: Set<String>) = name == THEMES[0].name || name in unlocked

    private fun channel(v: Int): Double {
        val c = v / 255.0
        return if (c <= 0.03928) c / 12.92 else Math.pow((c + 0.055) / 1.055, 2.4)
    }

    private fun luminance(color: Int): Double =
        0.2126 * channel((color shr 16) and 0xFF) + 0.7152 * channel((color shr 8) and 0xFF) + 0.0722 * channel(color and 0xFF)

    /** WCAG contrast ratio between two colours. */
    fun contrast(a: Int, b: Int): Double {
        val la = luminance(a)
        val lb = luminance(b)
        return (maxOf(la, lb) + 0.05) / (minOf(la, lb) + 0.05)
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
            .put("kind", it.kind)
            .putOpt("followed", it.followed)
            .putOpt("options", it.options?.let { list -> JSONArray(list) })
            .putOpt("chosen", it.chosen)
            .putOpt("feeling", it.feeling)
    }).toString()

    /** Reads v1 history (no new fields) as well as v2. */
    fun fromJson(text: String): List<Decision> = try {
        val array = JSONArray(text)
        (0 until array.length()).map {
            val o = array.getJSONObject(it)
            val options = o.optJSONArray("options")?.let { a -> (0 until a.length()).map { i -> a.getString(i) } }
            Decision(
                o.getString("question"), o.optBoolean("yes", false), o.getLong("time"), o.getString("source"),
                if (o.has("followed") && !o.isNull("followed")) o.getBoolean("followed") else null,
                options,
                if (o.has("chosen") && !o.isNull("chosen")) o.getInt("chosen") else null,
                if (o.has("feeling") && !o.isNull("feeling")) o.getString("feeling") else null,
                o.optString("kind", "yesno").ifEmpty { "yesno" },
            )
        }
    } catch (e: org.json.JSONException) {
        emptyList()
    }
}
