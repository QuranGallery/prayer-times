/*
 * Islamic prayer times 0.1.1 in one file. Kotlin 1.9 or later, JVM 8 or later, Android. Standard library only.
 *
 * Copy this file into your project, package com.qurangallery.prayertimes:
 *
 *     import com.qurangallery.prayertimes.*
 *     import java.text.SimpleDateFormat
 *     import java.util.Locale
 *     import java.util.TimeZone
 *
 *     val times = PrayerCalculator.prayerTimes(
 *         PrayerOptions(lat = 21.4225, lng = 39.8262, timeZone = "Asia/Riyadh", method = "umm-al-qura"),
 *     )
 *     // Each time is a java.util.Date, or null where the method gives no such time. Show it in the place's own zone:
 *     val format = SimpleDateFormat("HH:mm", Locale.ROOT).apply { timeZone = TimeZone.getTimeZone("Asia/Riyadh") }
 *     val fajr: String? = times.fajr?.let { format.format(it) }
 *
 * https://github.com/QuranGallery/prayer-times - MIT License, Copyright (c) 2026 Quran Gallery.
 * The coefficients of the seasonal Fajr and Isha curves come from adhan-js, MIT License, Copyright (c) 2016 Batoul Apps.
 * Both licences: permission is granted, free of charge, to any person obtaining a copy of this software to deal in it
 * without restriction, provided that these copyright notices and this permission notice are included in all copies or
 * substantial portions of the software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.
 *
 * Calculation settings are generated from the project's source. Do not edit the data region at the end of this file.
 */
package com.qurangallery.prayertimes

import java.util.Date
import java.util.SimpleTimeZone
import java.util.TimeZone
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/** Prayer times, the qibla and the list of methods. Every function may be called from any thread. */
object PrayerCalculator {
    /** Version of the calculation settings embedded in this file. */
    @JvmStatic
    val VERSION: String
        get() = rules["version"] as String

    /**
     * The times of one place on one local date. Throws IllegalArgumentException for a wrong option, naming it.
     */
    @JvmStatic
    fun prayerTimes(options: PrayerOptions): DayTimes {
        val o = Options(options)
        val day = localDay(o.zone, options.date)
        return dayTimes(day, if (options.date is String && skipped(day, o.zone)) emptyMap() else timesOn(o, day))
    }

    /**
     * The current and the next prayer at [instant] (default: now). [options] must not have a date.
     * [PrayerNow.current] is null between sunrise and Dhuhr.
     */
    @JvmStatic
    @JvmOverloads
    fun prayerAt(options: PrayerOptions, instant: Date = Date()): PrayerNow {
        require(options.date == null) { "prayerAt takes an instant, not a date" }
        val o = Options(options)
        val now = instant.time.toDouble()
        val today = localDay(o.zone, instant)
        val events = ArrayList<Event>()
        for (day in listOf(if (skipped(today - 1, o.zone)) today - 2 else today - 1, today, today + 1)) {
            val times = timesOn(o, day)
            for (prayer in Prayer.entries) times[prayer.key]?.let { events.add(Event(it, prayer)) }
            // Where the sun never sets for someone high up, the day begins when it is lowest.
            // A day with no times at all ends the evening before it, 3 hours after midnight by the sun.
            val evening = day * MS_PER_DAY + (3 - o.lng / 15) * MS_PER_HOUR
            events.add(Event(times["sunrise"] ?: times["dhuhr"]?.minus(12 * MS_PER_HOUR) ?: evening, null))
        }
        // A Maghrib or Isha that would begin together with Fajr has no time of its own.
        val fajrs = events.filter { it.prayer == Prayer.FAJR }.map { it.at }.toSet()
        val sorted = events.filter { (it.prayer != Prayer.MAGHRIB && it.prayer != Prayer.ISHA) || it.at !in fajrs }.sortedBy { it.at }
        val coming = sorted.firstOrNull { it.prayer != null && it.at > now }
        return PrayerNow(
            current = sorted.lastOrNull { it.at <= now }?.prayer,
            next = coming?.prayer,
            nextAt = coming?.let { Date(it.at.toLong()) },
        )
    }

    /** The middle and the last third of the night that begins at the date's sunset. Options as for [prayerTimes]. */
    @JvmStatic
    fun nightParts(options: PrayerOptions): NightParts {
        val o = Options(options)
        val day = localDay(o.zone, options.date)
        val start = if (options.date is String && skipped(day, o.zone)) null else uncapped(o, day)["sunset"]
        val end = start?.let { uncapped(o, if (skipped(day + 1, o.zone)) day + 2 else day + 1)["fajr"] }
        if (start == null || end == null || end <= start) return NightParts(null, null)
        val night = end - start
        return NightParts(
            midnight = Date(floor((start + night / 2) / 60_000).toLong() * 60_000),
            lastThird = Date(ceil((end - night / 3) / 60_000).toLong() * 60_000),
        )
    }

    /** Direction of the Kaaba along the great circle, in degrees clockwise from true north, in [0, 360). */
    @JvmStatic
    fun qibla(lat: Double, lng: Double): Double {
        checkedNumber("lat", lat, -90.0..90.0)
        checkedNumber("lng", lng, -180.0..180.0)
        val kaaba = 21.4225 * D2R
        val dLng = (39.8262 - lng) * D2R
        val east = sin(dLng) * cos(kaaba)
        val north = cos(lat * D2R) * sin(kaaba) - sin(lat * D2R) * cos(kaaba) * cos(dLng)
        return pyMod(atan2(east, north) / D2R + 360, 360.0)
    }

    /** The method ids with the name of their authority and its country. */
    @JvmStatic
    fun methods(): Map<String, MethodInfo> = methodTable.mapValues { (_, method) ->
        MethodInfo(name = method.getValue("name") as String, country = method["country"] as String?)
    }
}

/** The five prayers, in the order of the day. [key] is the name the calculation settings use. */
enum class Prayer(internal val key: String) {
    FAJR("fajr"),
    DHUHR("dhuhr"),
    ASR("asr"),
    MAGHRIB("maghrib"),
    ISHA("isha"),
}

/**
 * The place, the method and the options of one calculation.
 *
 * - [timeZone]: an IANA name such as "Asia/Riyadh", or an offset such as "+03:00".
 * - [method]: a method id (see [PrayerCalculator.methods]), or your own [MethodParameters].
 * - [date]: the place's local date as "YYYY-MM-DD", or a [Date], converted to the local date. Null means now.
 * - [asr]: "standard" or "hanafi". The method never decides this for you.
 * - [highLatitude]: "none", a rule name, or null for the method's own rule (or none if it has none).
 * - [match]: "cautious" (never before the authority's published time) or "closest" (nearest to it).
 * - [elevation]: metres, used only by methods that correct for it.
 * - [height]: metres above the surrounding horizon, for someone up a tower or a mountain or in an aircraft. Moves
 *   sunrise, sunset and Maghrib, and what a method counts from them.
 * - [imsakMinutes]: imsak as minutes before Fajr, rounded down by most methods. Without it, imsak is null.
 * - [ramadan]: overrides Ramadan detection by the Umm al-Qura calendar.
 * - [adjustments]: minutes to add to each time, such as mapOf("dhuhr" to 2.0).
 */
data class PrayerOptions @JvmOverloads constructor(
    val lat: Double,
    val lng: Double,
    val timeZone: String,
    val method: Any,
    val date: Any? = null,
    val asr: String = "standard",
    val highLatitude: String? = null,
    val match: String = "cautious",
    val elevation: Double? = null,
    val imsakMinutes: Double? = null,
    val ramadan: Boolean? = null,
    val adjustments: Map<String, Double> = emptyMap(),
    val height: Double? = null,
)

/** The times of one day. Each is null where the method gives no such time on that day. */
data class DayTimes(
    val date: String,
    val imsak: Date?,
    val suhoorEnd: Date?,
    val fajr: Date?,
    val sunrise: Date?,
    val dhuhr: Date?,
    val asr: Date?,
    val sunset: Date?,
    val maghrib: Date?,
    val isha: Date?,
)

/** The prayer now and the next one. [current] is null between sunrise and Dhuhr. */
data class PrayerNow(val current: Prayer?, val next: Prayer?, val nextAt: Date?)

/**
 * Parts of the night that begins on one local date: [midnight] is halfway from sunset to the next Fajr, rounded down;
 * [lastThird] is when the last third begins, rounded up. Null where the date has no sunset or the night no Fajr.
 */
data class NightParts(val midnight: Date?, val lastThird: Date?)

/** A method of the data: the name of its authority and the country (ISO 3166-1 alpha-2), or null. */
data class MethodInfo(val name: String, val country: String?)

/**
 * A method of your own. Set the parameters your authority uses; leave the others null.
 *
 * Required: [fajrAngle], and one of [ishaAngle] or [ishaMinutes]. A [seasonalRule] needs a [shafaq] or [ishaMinutes];
 * a [shafaq] needs a [seasonalRule]. Angles are degrees, minutes are minutes.
 */
data class MethodParameters(
    val fajrAngle: Double? = null,
    val ishaAngle: Double? = null,
    val maghribAngle: Double? = null,
    val sunriseAltitude: Double? = null,
    val ishaMinutes: Double? = null,
    val ishaRamadanMinutes: Double? = null,
    val maghribMinutes: Double? = null,
    val fajrSafetyMinutes: Double? = null,
    val sunriseSafetyMinutes: Double? = null,
    val dhuhrSafetyMinutes: Double? = null,
    val asrSafetyMinutes: Double? = null,
    val maghribSafetyMinutes: Double? = null,
    val ishaSafetyMinutes: Double? = null,
    val rounding: String? = null,
    val seasonalRule: String? = null,
    val shafaq: String? = null,
    val elevationCorrection: Boolean? = null,
    val sunPosition: String? = null,
) {
    /** The settings in the engine's own format, checked. Parameters that are null are left out. */
    internal fun toSettings(): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        for ((name, value) in fields()) {
            when (value) {
                null -> continue
                is Double -> checkedNumber("method $name", value, METHOD_NUMBER_RANGES.getValue(name))
                is String -> oneOf("method $name", value, METHOD_NAMED.getValue(name))
                else -> Unit
            }
            out[name] = value
        }
        if ("seasonalRule" in out) {
            require("shafaq" in out || "ishaMinutes" in out) { "method seasonalRule needs a shafaq or ishaMinutes" }
        } else {
            require("shafaq" !in out) { "method shafaq needs a seasonalRule" }
            require("fajrAngle" in out) { "method needs a fajrAngle" }
            require("ishaAngle" in out || "ishaMinutes" in out) { "method needs an ishaAngle or ishaMinutes" }
        }
        return out
    }

    private fun fields(): Map<String, Any?> = mapOf(
        "fajrAngle" to fajrAngle,
        "ishaAngle" to ishaAngle,
        "maghribAngle" to maghribAngle,
        "sunriseAltitude" to sunriseAltitude,
        "ishaMinutes" to ishaMinutes,
        "ishaRamadanMinutes" to ishaRamadanMinutes,
        "maghribMinutes" to maghribMinutes,
        "fajrSafetyMinutes" to fajrSafetyMinutes,
        "sunriseSafetyMinutes" to sunriseSafetyMinutes,
        "dhuhrSafetyMinutes" to dhuhrSafetyMinutes,
        "asrSafetyMinutes" to asrSafetyMinutes,
        "maghribSafetyMinutes" to maghribSafetyMinutes,
        "ishaSafetyMinutes" to ishaSafetyMinutes,
        "rounding" to rounding,
        "seasonalRule" to seasonalRule,
        "shafaq" to shafaq,
        "elevationCorrection" to elevationCorrection,
        "sunPosition" to sunPosition,
    )

    companion object {
        /**
         * A method from parameter names and values, as in a map from a form or a file. A null value leaves the
         * parameter out. Refuses a name that is not a parameter, and a value of the wrong type.
         */
        @JvmStatic
        fun fromMap(values: Map<String, Any?>): MethodParameters {
            for (name in values.keys) require(name in METHOD_PARAMETER_NAMES) { "unknown method parameter '$name'" }
            fun number(name: String): Double? = values[name]?.let {
                (it as? Number ?: throw IllegalArgumentException("method $name must be a number, got $it")).toDouble()
            }
            fun text(name: String): String? = values[name]?.let {
                it as? String ?: throw IllegalArgumentException("method $name must be text, got $it")
            }
            fun flag(name: String): Boolean? = values[name]?.let {
                it as? Boolean ?: throw IllegalArgumentException("method $name must be true or false, got $it")
            }
            return MethodParameters(
                fajrAngle = number("fajrAngle"),
                ishaAngle = number("ishaAngle"),
                maghribAngle = number("maghribAngle"),
                sunriseAltitude = number("sunriseAltitude"),
                ishaMinutes = number("ishaMinutes"),
                ishaRamadanMinutes = number("ishaRamadanMinutes"),
                maghribMinutes = number("maghribMinutes"),
                fajrSafetyMinutes = number("fajrSafetyMinutes"),
                sunriseSafetyMinutes = number("sunriseSafetyMinutes"),
                dhuhrSafetyMinutes = number("dhuhrSafetyMinutes"),
                asrSafetyMinutes = number("asrSafetyMinutes"),
                maghribSafetyMinutes = number("maghribSafetyMinutes"),
                ishaSafetyMinutes = number("ishaSafetyMinutes"),
                rounding = text("rounding"),
                seasonalRule = text("seasonalRule"),
                shafaq = text("shafaq"),
                elevationCorrection = flag("elevationCorrection"),
                sunPosition = text("sunPosition"),
            )
        }
    }
}

// --- Options ------------------------------------------------------------------------------------------------------

private val METHOD_NUMBER_RANGES: Map<String, ClosedFloatingPointRange<Double>> = mapOf(
    "fajrAngle" to 0.0..90.0,
    "ishaAngle" to 0.0..90.0,
    "maghribAngle" to 0.0..90.0,
    "sunriseAltitude" to -90.0..90.0,
    "ishaMinutes" to 0.0..1440.0,
    "ishaRamadanMinutes" to 0.0..1440.0,
    "maghribMinutes" to 0.0..1440.0,
    "fajrSafetyMinutes" to -1440.0..1440.0,
    "sunriseSafetyMinutes" to -1440.0..1440.0,
    "dhuhrSafetyMinutes" to -1440.0..1440.0,
    "asrSafetyMinutes" to -1440.0..1440.0,
    "maghribSafetyMinutes" to -1440.0..1440.0,
    "ishaSafetyMinutes" to -1440.0..1440.0,
)
private val METHOD_NAMED: Map<String, List<String>> = mapOf(
    "rounding" to listOf("nearest", "up", "down", "safe", "none"),
    "seasonalRule" to listOf("moonsighting_committee"),
    "shafaq" to listOf("general", "ahmer", "abyad"),
    "sunPosition" to listOf("instant", "daily_0h_ut"),
)
private val METHOD_PARAMETER_NAMES: Set<String> = METHOD_NUMBER_RANGES.keys + METHOD_NAMED.keys + "elevationCorrection"
private val ADJUSTABLE = listOf("fajr", "dhuhr", "asr", "maghrib", "isha", "sunrise")
private val FIXED_OFFSET = Regex("""([+-])([01]\d|2[0-3]):([0-5]\d)""")
/** Names only Java knows. It gives each a zone, so "BST" would quietly mean Bangladesh. */
private val JAVA_ONLY_ZONES: Set<String> =
    "ACT AET AGT ART AST BET BST CAT CNT CST CTT EAT ECT IET IST JST MIT NET NST PLT PNT PRT PST SST VST".split(" ").toSet()
/** IANA names of GMT that Java would read as custom offsets. */
private val GMT_ALIASES = setOf("GMT+0", "GMT-0")
/** The form Java gives its custom zones, which the IANA database does not have. */
private val JAVA_CUSTOM_ZONE = Regex("""GMT[+-]\d\d:\d\d""")
private val ISO_DATE = Regex("""[0-9]{4}-[0-9]{2}-[0-9]{2}""")

private fun checkedNumber(name: String, value: Double, range: ClosedFloatingPointRange<Double>): Double {
    require(value in range) { "$name must be a number from ${range.start} to ${range.endInclusive}, got $value" }
    return value
}

private fun oneOf(name: String, value: String, allowed: Collection<String>): String {
    require(value in allowed) { "$name must be one of ${allowed.joinToString()}; got '$value'" }
    return value
}

/**
 * A time zone from an offset such as "+03:00", or from an IANA name. Refuses a name the time zone database does not
 * know: Java would otherwise quietly give GMT.
 */
private fun zoneOf(name: String): TimeZone {
    FIXED_OFFSET.matchEntire(name)?.let { match ->
        val minutes = match.groupValues[2].toInt() * 60 + match.groupValues[3].toInt()
        val signed = if (match.groupValues[1] == "-") -minutes else minutes
        return SimpleTimeZone(signed * 60_000, name)
    }
    if (name in GMT_ALIASES) return SimpleTimeZone(0, name)
    val zone = TimeZone.getTimeZone(name)
    val known = zone.id == name && name !in JAVA_ONLY_ZONES && !name.startsWith("SystemV/") &&
        !JAVA_CUSTOM_ZONE.matches(name)
    require(known) { "timeZone must be an IANA name such as Asia/Riyadh, or an offset such as +03:00; got '$name'" }
    return zone
}

/** The options of one call, checked, in the order of the Python reference. */
private class Options(private val input: PrayerOptions) {
    val lat = checkedNumber("lat", input.lat, -90.0..90.0)
    val lng = checkedNumber("lng", input.lng, -180.0..180.0)
    val zone = zoneOf(input.timeZone)

    /** The method's settings from the data; empty when the caller gives its own parameters. */
    val method: Settings = when (val id = input.method) {
        is String -> methodTable[id] ?: throw IllegalArgumentException("unknown method '$id'")
        is MethodParameters -> emptyMap()
        else -> throw IllegalArgumentException("method must be a method id or a MethodParameters")
    }

    /** The caller's own settings, checked; null for a method id. */
    val custom: Settings? = (input.method as? MethodParameters)?.toSettings()
    val methodId: Any = input.method
    val asr = oneOf("asr", input.asr, listOf("standard", "hanafi"))
    val match = oneOf("match", input.match, listOf("cautious", "closest"))
    val highLatitude: String? = input.highLatitude?.also {
        oneOf("highLatitude", it, listOf("none") + highLatitudeRules.keys)
    }
    val elevation: Double? = input.elevation?.let { checkedNumber("elevation", it, -1000.0..100000.0) }
    val height: Double? = input.height?.let { checkedNumber("height", it, 0.0..100000.0) }
    val imsakMinutes: Double? = input.imsakMinutes?.let { checkedNumber("imsakMinutes", it, 0.0..120.0) }
    val ramadan: Boolean? = input.ramadan
    val adjustments: Map<String, Double> = checkedAdjustments(input.adjustments)
}

/** A checked copy. A Java caller's map can hold null values: they are left out. */
private fun checkedAdjustments(given: Map<String, Double?>): Map<String, Double> {
    val out = LinkedHashMap<String, Double>()
    for ((name, minutes) in given) {
        if (minutes == null) continue
        require(name in ADJUSTABLE) { "adjustments must name one of ${ADJUSTABLE.joinToString()}; got '$name'" }
        out[name] = checkedNumber("adjustments $name", minutes, -1440.0..1440.0)
    }
    return out
}

// --- Data -----------------------------------------------------------------------------------------------------------

private typealias Settings = Map<String, Any?>

/** The calculation data, parsed once on first use. Read-only after that. */
private val rules: Settings by lazy { parseSettings(DATA.joinToString("")) }

@Suppress("UNCHECKED_CAST")
private fun parseSettings(text: String): Settings = JsonReader(text).document() as Settings

@Suppress("UNCHECKED_CAST")
private val methodTable: Map<String, Settings> by lazy { rules.getValue("methods") as Map<String, Settings> }

@Suppress("UNCHECKED_CAST")
private val highLatitudeRules: Map<String, List<Settings>> by lazy {
    rules.getValue("highLatitudeRules") as Map<String, List<Settings>>
}

/** Ramadan as [first day, length in days] of each month, in days since 1970-01-01. */
private val ramadanTable: List<Pair<Long, Long>> by lazy {
    (rules.getValue("ramadan") as List<*>).map { row ->
        val pair = row as List<*>
        Pair((pair[0] as Double).toLong(), (pair[1] as Double).toLong())
    }
}

@Suppress("UNCHECKED_CAST")
private fun Settings.obj(key: String?): Settings? = key?.let { this[it] as Settings? }

@Suppress("UNCHECKED_CAST")
private fun Settings.list(key: String): List<Settings> = (this[key] as List<Settings>?).orEmpty()

private fun Settings.number(key: String?): Double? = key?.let { this[it] as Double? }

private fun Settings.num(key: String): Double = getValue(key) as Double

private fun Settings.text(key: String?): String? = key?.let { this[it] as String? }

private fun Settings.flag(key: String): Boolean? = this[key] as Boolean?

// --- A minimal JSON reader for the data -------------------------------------------------------------------------------

/** Parses JSON into Maps, Lists, Strings, Doubles (all numbers), Booleans and null. Throws IllegalArgumentException. */
private class JsonReader(private val text: String) {
    private var pos = 0

    fun document(): Any? {
        val value = value()
        skipSpace()
        if (pos != text.length) fail("text after the value")
        return value
    }

    private fun value(): Any? {
        skipSpace()
        return when (peek()) {
            '{' -> obj()
            '[' -> array()
            '"' -> string()
            't' -> literal("true", true)
            'f' -> literal("false", false)
            'n' -> literal("null", null)
            else -> number()
        }
    }

    private fun obj(): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        expect('{')
        skipSpace()
        if (accept('}')) return out
        do {
            skipSpace()
            if (peek() != '"') fail("a key")
            val key = string()
            skipSpace()
            expect(':')
            out[key] = value()
            skipSpace()
        } while (accept(','))
        expect('}')
        return out
    }

    private fun array(): List<Any?> {
        val out = ArrayList<Any?>()
        expect('[')
        skipSpace()
        if (accept(']')) return out
        do {
            out.add(value())
            skipSpace()
        } while (accept(','))
        expect(']')
        return out
    }

    private fun string(): String {
        expect('"')
        val out = StringBuilder()
        while (true) {
            val c = text.getOrNull(pos++) ?: fail("the closing quote")
            when (c) {
                '"' -> return out.toString()
                '\\' -> out.append(escape())
                else -> out.append(c)
            }
        }
    }

    private fun escape(): Char {
        val c = text.getOrNull(pos++) ?: fail("an escape")
        return when (c) {
            '"', '\\', '/' -> c
            'b' -> '\b'
            'f' -> '\u000C'
            'n' -> '\n'
            'r' -> '\r'
            't' -> '\t'
            'u' -> {
                val hex = text.substring(pos, minOf(pos + 4, text.length))
                if (hex.length != 4 || !hex.all { it.digitToIntOrNull(16) != null }) fail("a \\u escape")
                pos += 4
                hex.toInt(16).toChar()
            }
            else -> fail("a known escape")
        }
    }

    private fun number(): Double {
        val start = pos
        while (pos < text.length && text[pos] in "+-0123456789.eE") pos++
        return text.substring(start, pos).toDoubleOrNull() ?: fail("a value")
    }

    private fun literal(word: String, value: Any?): Any? {
        if (!text.startsWith(word, pos)) fail(word)
        pos += word.length
        return value
    }

    private fun peek(): Char? = text.getOrNull(pos)

    private fun accept(c: Char): Boolean {
        if (peek() != c) return false
        pos++
        return true
    }

    private fun expect(c: Char) {
        if (!accept(c)) fail("'$c'")
    }

    private fun skipSpace() {
        while (pos < text.length && text[pos] in " \t\r\n") pos++
    }

    private fun fail(expected: String): Nothing =
        throw IllegalArgumentException("bad JSON at $pos: expected $expected")
}

// --- Dates and zones --------------------------------------------------------------------------------------------------

private val D2R = PI / 180
private const val JULIAN_DAY_AT_UNIX_EPOCH = 2440587.5
private const val MS_PER_DAY = 86_400_000L
private const val MS_PER_HOUR = 3_600_000L

/** A date in the Gregorian calendar. */
private class CivilDate(val year: Int, val month: Int, val day: Int)

private fun isLeapYear(year: Int): Boolean = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)

/** Days since 1970-01-01 of a Gregorian date, by integer arithmetic (no java.time, which Android 8 lacks). */
private fun daysFromCivil(year: Int, month: Int, day: Int): Long {
    val y = (if (month <= 2) year - 1 else year).toLong()
    val era = y.floorDiv(400L)
    val yearOfEra = y - era * 400
    val dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
    val dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * 146_097 + dayOfEra - 719_468
}

/** The Gregorian date of a day since 1970-01-01. */
private fun civilDate(days: Long): CivilDate {
    val z = days + 719_468
    val era = z.floorDiv(146_097L)
    val dayOfEra = z - era * 146_097
    val yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    val dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    val mp = (5 * dayOfYear + 2) / 153
    val day = dayOfYear - (153 * mp + 2) / 5 + 1
    val month = if (mp < 10) mp + 3 else mp - 9
    val year = yearOfEra + era * 400 + (if (month <= 2) 1 else 0)
    return CivilDate(year.toInt(), month.toInt(), day.toInt())
}

/** YYYY-MM-DD. Built by hand: String.format would follow the default locale's digits. */
private fun isoDate(days: Long): String {
    val date = civilDate(days)
    return date.year.toString().padStart(4, '0') + "-" +
        date.month.toString().padStart(2, '0') + "-" +
        date.day.toString().padStart(2, '0')
}

/** Days since 1970-01-01 of a YYYY-MM-DD date that exists. */
private fun parseIsoDay(text: String): Long {
    require(ISO_DATE.matches(text)) { "invalid date '$text': expected YYYY-MM-DD" }
    val year = text.substring(0, 4).toInt()
    val month = text.substring(5, 7).toInt()
    val day = text.substring(8, 10).toInt()
    val monthLengths = intArrayOf(31, if (isLeapYear(year)) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
    require(year >= 1 && month in 1..12 && day in 1..monthLengths[month - 1]) { "invalid date '$text'" }
    return daysFromCivil(year, month, day)
}

/** The local day of an instant in [zone], as days since 1970-01-01. */
private fun localDayAt(ms: Long, zone: TimeZone): Long {
    require(ms in -62_135_596_800_000..253_402_300_799_999) { "date is out of range: expected a year from 1 to 9999" }
    return (ms + zone.getOffset(ms)).floorDiv(MS_PER_DAY)
}

/** A place that moved across the date line skipped a day, as Samoa did on 30 December 2011. */
private fun skipped(day: Long, zone: TimeZone): Boolean = utcOffsetHours(day + 1, zone) - utcOffsetHours(day, zone) >= 24

/** The local day of [date] in [zone]: a YYYY-MM-DD text, a Date, or null for now. */
private fun localDay(zone: TimeZone, date: Any?): Long = when (date) {
    null -> localDayAt(System.currentTimeMillis(), zone)
    is Date -> localDayAt(date.time, zone)
    is String -> parseIsoDay(date)
    else -> throw IllegalArgumentException("date must be YYYY-MM-DD text or a java.util.Date, got '$date'")
}

/** UTC offset in hours at 12:00 local time on [day]. Where the clocks change on that day, see the comment. */
private fun utcOffsetHours(day: Long, zone: TimeZone): Double {
    fun offsetAt(hours: Double): Double {
        val ms = day * MS_PER_DAY + Math.round((12 + hours) * MS_PER_HOUR)
        return zone.getOffset(ms) / MS_PER_HOUR.toDouble()
    }

    val before = offsetAt(-16.0)
    val after = offsetAt(14.0) // before and after local noon in every zone
    // On a day the clocks change, the new offset applies only when noon is unambiguously after the change.
    return if (before != after && offsetAt(-after) == after && offsetAt(-before) != before) after else before
}

/** Python's float modulo: the result has the sign of the divisor. */
private fun pyMod(x: Double, y: Double): Double {
    val r = x % y
    return if (r != 0.0 && (r < 0) != (y < 0)) r + y else r
}

/** Rounds a minute value: "nearest" (floor of x + 0.5), "up", "down", "safe" or "none". */
private fun roundMinutes(x: Double, name: String, rounding: String): Double {
    // What starts a prayer is never early, what ends something never late.
    val how = if (rounding == "safe") (if (name in listOf("imsak", "sunrise", "sunset")) "down" else "up") else rounding
    return when (how) {
        "none" -> x
        "up" -> ceil(x - 1e-9)
        "down" -> floor(x + 1e-9)
        else -> floor(x + 0.5)
    }
}

// --- One day ----------------------------------------------------------------------------------------------------------

/** An event on the time line: a prayer, or sunrise (prayer null), in epoch milliseconds. */
private class Event(val at: Double, val prayer: Prayer?)

/** The settings in force on a day, and the place to calculate for. */
private class Place(val settings: Settings, val lat: Double, val lng: Double)

/** Everything one day's calculation needs. */
private class Calc(
    val v: Settings,
    val lat: Double,
    val lng: Double,
    val offset: Double,
    val asr: String,
    val ramadan: Boolean,
    val steps: List<Settings>,
    val elevation: Double?,
    val height: Double?,
    val imsakMinutes: Double?,
)

/** The settings in force on [day], and the place to calculate for (a town's own place when it applies). */
private fun placeOn(o: Options, day: Long): Place {
    o.custom?.let { return Place(it, o.lat, o.lng) }
    val date = isoDate(day)
    val version = o.method.list("versions").lastOrNull { candidate ->
        (candidate.text("from") ?: "") <= date && candidate.text("until").let { it == null || date < it }
    } ?: throw IllegalArgumentException("method ${o.methodId} has no version in force on $date")
    val v = version.obj(o.match) ?: checkNotNull(version.obj("cautious"))
    var town: Settings? = null
    var least = rules.num("townRadiusKm")
    for (t in v.list("towns")) {
        val km = hypot((t.num("lat") - o.lat) * 111.2, (t.num("lng") - o.lng) * 111.2 * cos(o.lat * D2R))
        if (km < least) {
            town = t
            least = km
        }
    }
    val chosen = town ?: return Place(v, o.lat, o.lng)
    val merged = v + chosen
    return if (v.flag("atTown") == true) {
        Place(merged, chosen.num("lat"), chosen.num("lng"))
    } else {
        Place(merged, o.lat, o.lng)
    }
}

/** The high-latitude steps in force: the method's own, or the rule the caller chose. */
private fun stepsOn(o: Options, v: Settings): List<Settings> {
    val rule = o.highLatitude
    if (rule == null || rule == o.method.text("highLatitude")) return v.list("steps")
    return if (rule == "none" || "seasonalRule" in v) emptyList() else checkNotNull(highLatitudeRules[rule])
}

/** Whether a day is in Ramadan, by the table of months: the estimate is close, then the walk back finds the month. */
private fun isRamadan(day: Long): Boolean {
    val table = ramadanTable
    val last = table.last()
    require(day >= table.first().first && day < last.first + last.second) {
        "no Ramadan dates are known for that year: pass the `ramadan` option"
    }
    // A Hijri year is at least 354 days, so the entry sought is never far from this estimate.
    var i = minOf(((day - table[0].first) / 354.3).toInt(), table.size - 1)
    while (table[i].first > day) i--
    return day < table[i].first + table[i].second
}

/** Milliseconds since 1970 of each time of a local day that exists, after the Isha rules. */
private fun timesOn(o: Options, day: Long): MutableMap<String, Double> {
    val times = uncapped(o, day)
    val dhuhr = times["dhuhr"]
    val isha = times["isha"]
    // On short nights both can fall near the middle of the night, and margins can push Isha past the next day's Fajr.
    if (isha != null && !(dhuhr != null && isha - dhuhr < 9 * MS_PER_HOUR)) {
        val fajr = uncapped(o, day + 1)["fajr"]
        if (fajr != null && fajr < isha) {
            val evening = times["maghrib"] ?: times["sunset"]
            // No Isha is left where the next Fajr comes before this evening's Maghrib.
            if (evening != null && fajr > evening) {
                times["isha"] = fajr
            } else {
                times.remove("isha")
            }
        }
    }
    return times
}

/** The times of a local day before the Isha rules: minutes after local midnight, rounded and adjusted, in milliseconds. */
private fun uncapped(o: Options, day: Long): MutableMap<String, Double> {
    val place = placeOn(o, day)
    val v = place.settings
    val offset = utcOffsetHours(day, o.zone)
    // The sun is solved on a UT date. Zones more than 12 h from local mean time (Kiritimati, Tonga, Samoa) need the
    // neighbouring one for the results to fall on the requested local date.
    val solarDay = day - floor((12 - place.lng / 15 + offset) / 24).toLong()
    val ramadan = ("ishaRamadanMinutes" in v || "maghribRamadanMinutes" in v) && (o.ramadan ?: isRamadan(day))
    val calc = Calc(v, place.lat, place.lng, offset, o.asr, ramadan, stepsOn(o, v), o.elevation, o.height, o.imsakMinutes)

    val roundings = v.obj("roundings").orEmpty()
    val t = compute(calc, solarDay).mapValuesTo(LinkedHashMap<String, Double>()) { (name, x) ->
        val rounding = if (name == "suhoorEnd") "down" else (roundings.text(name) ?: v.text("rounding") ?: "nearest")
        roundMinutes(x, name, rounding)
    }
    // Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next.
    // Such a time means nothing.
    val asr = t["asr"]
    val evening = minOf(t["maghrib"] ?: Double.POSITIVE_INFINITY, t["sunset"] ?: Double.POSITIVE_INFINITY)
    if (asr != null && (asr <= t.getValue("dhuhr") || asr >= evening)) t.remove("asr")
    if ("sunrise" in t) {
        if ("fajr" in t && t.getValue("fajr") >= t.getValue("sunrise")) {
            t.remove("fajr")
            t.remove("suhoorEnd")
            t.remove("imsak")
        }
        if (t.getValue("dhuhr") <= t.getValue("sunrise") || t.getValue("dhuhr") >= t.getValue("sunset")) {
            t.remove("dhuhr")
        }
        val isha = t["isha"]
        if (isha != null && isha <= (t["maghrib"] ?: t.getValue("sunset"))) t.remove("isha")
    }

    val midnight = solarDay * MS_PER_DAY - offset * MS_PER_HOUR
    val out = LinkedHashMap<String, Double>()
    for ((name, x) in t) {
        out[name] = floor(midnight + (x + (o.adjustments[if (name == "imsak") "fajr" else name] ?: 0.0)) * 60_000 + 0.5)
    }
    // Imsak and suhoor end never fall after Fajr.
    for (name in listOf("imsak", "suhoorEnd")) {
        if (name in out) out[name] = minOf(out.getValue(name), out.getValue("fajr"))
    }
    return out
}

// --- The sun ----------------------------------------------------------------------------------------------------------

/** The sun's declination in degrees and equation of time in minutes, at an instant or a UT hour. */
private typealias SunFunction = (Double) -> Pair<Double, Double>

/** NOAA's formulas: declination in degrees and equation of time in minutes at a Julian Day. */
private fun standardSun(j: Double): Pair<Double, Double> {
    val t = (j - 2451545.0) / 36525.0
    val l0 = pyMod(280.46646 + t * (36000.76983 + t * 0.0003032), 360.0)
    val m = (357.52911 + t * (35999.05029 - 0.0001537 * t)) * D2R
    val e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
    val c = (sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t)) + sin(2 * m) * (0.019993 - 0.000101 * t)
        + sin(3 * m) * 0.000289)
    val omega = (125.04 - 1934.136 * t) * D2R
    val lam = (l0 + c - 0.00569 - 0.00478 * sin(omega)) * D2R
    val eps = (23.0 + (26.0 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60.0) / 60.0 +
        0.00256 * cos(omega)) * D2R
    val y = tan(eps / 2).pow(2)
    val l = l0 * D2R
    val eot = (4 / D2R) * (y * sin(2 * l) - 2 * e * sin(m) + 4 * e * y * sin(m) * cos(2 * l) - 0.5 * y * y * sin(4 * l) -
        1.25 * e * e * sin(2 * m))
    return Pair(asin(sin(eps) * sin(lam)) / D2R, eot)
}

/** Declination and equation of time from the sun's mean and apparent longitude, and the obliquity of the ecliptic. */
private fun fromLongitude(mean: Double, apparent: Double, obliquity: Double): Pair<Double, Double> {
    val l = apparent * D2R
    val e = obliquity * D2R
    val turn = (mean - atan2(cos(e) * sin(l), cos(l)) / D2R) / 360
    return Pair(asin(sin(e) * sin(l)) / D2R, (turn - floor(turn + 0.5)) * 1440)
}

/** The brief formula: a few terms of the sun's longitude. */
private fun briefSun(j: Double): Pair<Double, Double> {
    val d = j - 2451545
    val g = (357.529 + 0.98560028 * d) * D2R
    val q = 280.459 + 0.98564736 * d
    return fromLongitude(q, q + 1.915 * sin(g) + 0.02 * sin(2 * g), 23.439 - 0.00000036 * d)
}

/** The exact formula: the sun's longitude with the moon's pull and the nutation. */
private fun exactSun(j: Double): Pair<Double, Double> {
    val t = (j - 2415020) / 36525
    fun s(x: Double): Double = sin(x * D2R)
    fun c(x: Double): Double = cos(x * D2R)
    val m = 358.47583 + 35999.04975 * t - 0.00015 * t * t
    val l = 279.69668 + 36000.76892 * t + 0.0003025 * t * t + 0.00178 * s(231.19 + 20.2 * t)
    val center = ((1.91946 - 0.004789 * t - 0.000014 * t * t) * s(m) + (0.020094 - 0.0001 * t) * s(2 * m) +
        0.000293 * s(3 * m))
    val pull = (0.00134 * c(153.23 + 22518.7541 * t) + 0.00154 * c(216.57 + 45037.5082 * t) +
        0.002 * c(312.69 + 32964.3577 * t) + 0.00179 * s(350.74 + 445267.1142 * t - 0.00144 * t * t))
    val node = 259.18 - 1934.142 * t
    val moon = 270.4342 + 481267.8831 * t
    val nutation = (-17.2 * s(node) - 1.27 * s(2 * l) - 0.23 * s(2 * moon) + 0.21 * s(2 * node)) / 3600
    val obliquity = 23.452294 - 0.0130125 * t + (9.2 * c(node) + 0.55 * c(2 * l) + 0.1 * c(2 * moon)) / 3600
    return fromLongitude(l - 0.0057183 + nutation * c(obliquity), l + center + pull - 0.00569 + nutation, obliquity)
}

private fun formulaNamed(name: String): (Double) -> Pair<Double, Double> = when (name) {
    "standard" -> ::standardSun
    "brief" -> ::briefSun
    "exact" -> ::exactSun
    else -> throw IllegalArgumentException("unknown sun formula '$name'")
}

/** Fits a cubic through four values at j-0.5, j+1/6, j+5/6, j+1.5: the coefficients of a, b-a, ... in x. */
private fun cubicCoefficients(values: List<Double>): DoubleArray {
    val (a, b, c, d) = values
    return doubleArrayOf(a, b - a, (c - 2 * b + a) / 2, (d - 3 * c + 3 * b - a) / 6)
}

/** The sun through one UT day: a cubic through four hours of the formula, good to 1e-6 minutes. */
private fun buildSunOn(day: Long, formulaName: String): SunFunction {
    val formula = formulaNamed(formulaName)
    val j = day + JULIAN_DAY_AT_UNIX_EPOCH
    val points = listOf(formula(j - 0.5), formula(j + 1.0 / 6), formula(j + 5.0 / 6), formula(j + 1.5))
    val decl = cubicCoefficients(points.map { it.first })
    val eot = cubicCoefficients(points.map { it.second })
    return { ut ->
        val x = (ut + 12) / 16
        Pair(
            decl[0] + x * (decl[1] + (x - 1) * (decl[2] + (x - 2) * decl[3])),
            eot[0] + x * (eot[1] + (x - 1) * (eot[2] + (x - 2) * eot[3])),
        )
    }
}

/** The sun functions built most recently: at most 16, by day and formula. Shared by all threads, so guarded. */
private val sunCache = LinkedHashMap<Pair<Long, String>, SunFunction>()

private fun sunOn(day: Long, formulaName: String): SunFunction = synchronized(sunCache) {
    val key = day to formulaName
    sunCache[key] ?: buildSunOn(day, formulaName).also {
        if (sunCache.size >= 16) sunCache.clear()
        sunCache[key] = it
    }
}

/** The sun held fixed at 0h UT of the day, for methods that set the position once a day. */
private fun fixedSunOn(day: Long): SunFunction {
    val fixed = standardSun(day + JULIAN_DAY_AT_UNIX_EPOCH)
    return { _ -> fixed }
}

/** How high the sun must be: [Degrees] above the horizon, or an Asr shadow [Shadow] times the object's height. */
private sealed class Altitude {
    class Degrees(val degrees: Double) : Altitude()
    class Shadow(val factor: Double) : Altitude()
}

/** Minutes the wave adds on a day, from the sun's longitude to about a hundredth of a degree. */
private fun waveOn(day: Long, wave: Settings): Double {
    val n = day + JULIAN_DAY_AT_UNIX_EPOCH - 2451545 + 0.2
    val longitude = pyMod(280.46 + 0.9856474 * n + 1.915 * sin((357.528 + 0.9856003 * n) * D2R), 360.0)
    if (longitude < wave.num("from") || longitude >= wave.num("to")) return 0.0
    return wave.num("minutes") * cos(2 * (longitude - (wave.number("phase") ?: 0.0)) * D2R)
}

/** Solar transit, and the UT hours at which the sun reaches an altitude, for one day at one place. */
private class Solver(
    private val day: Long,
    private val lat: Double,
    private val lng: Double,
    private val atMidnight: Boolean,
    v: Settings,
) {
    private val sunAt = v.obj("sunAt").orEmpty()
    private val altitudes = v.obj("altitudes").orEmpty()
    private val latitudes = v.obj("latitudes").orEmpty()
    private val second = v.obj("second").orEmpty()
    private val asrShadow = "asrShadow" in v
    private val asrHours = (v["asrHours"] as List<*>?)?.map { (it as Number).toDouble() }
    private val waveAll = v.obj("noonWave")?.flag("all") == true

    /** Hours added to Dhuhr, or to every prayer. */
    val wave: Double = v.obj("noonWave")?.let { waveOn(day, it) / 60 } ?: 0.0
    private val daySun: SunFunction = if (atMidnight) fixedSunOn(day) else sunOn(day, "standard")
    private val noon = 12 - lng / 15

    /** Solar noon in UT hours: the Dhuhr hour when the method gives one, else found by iteration. */
    val transit: Double = run {
        val hour = hour("dhuhr")
        val sun = sunFor("dhuhr")
        if (hour != null) noon - sun(hour).second / 60 else (1..4).fold(noon) { t, _ -> noon - sun(t).second / 60 }
    }

    /** The UT hour the method sets for an event, or null. */
    private fun hour(event: String?): Double? {
        val s = sunAt.obj(event) ?: return null
        s.number("utc")?.let { return it }
        return s.number("local")?.let { it - lng / 15 }
    }

    /** The sun for an event: the formula the method names for it, else the day's sun. */
    private fun sunFor(event: String?): SunFunction {
        val formula = sunAt.obj(event)?.text("formula")
        return if (formula != null) sunOn(day, formula) else daySun
    }

    /** The hour angle, iterated: the UT hour at which the sun is at [altitude]. Null where it never is. */
    private fun iterate(altitude: Altitude, morning: Boolean, event: String?, lat: Double, tuned: Boolean): Double? {
        val hours3 = if (tuned && event == "asr") asrHours else null
        val hour = if (hours3 != null) hours3[1] else if (tuned) hour(event) else null
        val sun = if (tuned) sunFor(event) else daySun
        val added = (if (tuned) altitudes.number(event) ?: 0.0 else 0.0) * D2R
        var t = hour ?: transit
        val noonDeclination =
            if (hours3 != null) sun(hours3[0]).first else if (event == "asr" && asrShadow) sun(transit).first else null
        val noonEquation =
            if (hours3 != null) sun(hours3[2]).second
            else if (tuned && sunAt.obj(event)?.text("equation") == "noon") sun(transit).second
            else null
        var sinAltitude = if (altitude is Altitude.Degrees) sin(altitude.degrees * D2R + added) else 0.0
        repeat(if (atMidnight || hour != null) 1 else 4) {
            val (decl, eot) = sun(t)
            if (altitude is Altitude.Shadow) {
                val d = noonDeclination ?: decl
                // Below the horizon at noon only refraction shows the sun, and nothing casts a shadow.
                if (abs(lat - d) >= 90) return null
                sinAltitude = sin(atan(1.0 / (altitude.factor + tan(abs(lat - d) * D2R))) + added)
            }
            val x = (sinAltitude - sin(lat * D2R) * sin(decl * D2R)) / (cos(lat * D2R) * cos(decl * D2R))
            if (!(x >= -1 && x <= 1)) return null
            val hours = acos(x) / D2R / 15
            t = noon - (noonEquation ?: eot) / 60 + (if (morning) -hours else hours)
        }
        return t
    }

    /** One solution at [lat]. A tuned event's own hour and altitude are used only when they stay close to the plain one. */
    private fun at(altitude: Altitude, morning: Boolean, event: String?, lat: Double): Double? {
        val plain = iterate(altitude, morning, event, lat, tuned = false)
        val hasTuning = event != null && (event in sunAt || (altitudes.number(event) ?: 0.0) != 0.0 ||
            (event == "asr" && asrHours != null) || waveAll)
        if (plain == null || !hasTuning) return plain
        val fitted = iterate(altitude, morning, event, lat, tuned = true)?.let { if (waveAll) it + wave else it }
        // Far from the authority's own country a fitted setting can move a time by hours: then it is left out.
        return if (fitted != null && abs(fitted - plain) * 60 <= 5) fitted else plain
    }

    /** The UT hour of an event here. Where the method names a second latitude, the later or earlier of the two is kept. */
    fun solve(altitude: Altitude, morning: Boolean, event: String? = null): Double? {
        val first = at(altitude, morning, event, latitudes.number(event) ?: lat)
        val other = second.obj(event)
        if (other == null || first == null) return first
        val there = at(altitude, morning, event, other.num("latitude")) ?: return first
        val shifted = there + other.num("minutes") / 60
        return if (other.text("keep") == "later") maxOf(first, shifted) else minOf(first, shifted)
    }
}

// --- The Moonsighting Committee's seasonal twilight -------------------------------------------------------------------

private val MC_FAJR = listOf(75.0 to 28.65, 75.0 to 19.44, 75.0 to 32.74, 75.0 to 48.1)
private val MC_ISHA = mapOf(
    "general" to listOf(75.0 to 25.6, 75.0 to 2.05, 75.0 to -9.21, 75.0 to 6.14),
    "ahmer" to listOf(62.0 to 17.4, 62.0 to -7.16, 62.0 to 5.12, 62.0 to 19.44),
    "abyad" to listOf(75.0 to 25.6, 75.0 to 7.16, 75.0 to 36.84, 75.0 to 81.84),
)

/** One arc of the seasonal curve: from [from] at day [low] to [to] at day [low] + [span]. */
private class Segment(val low: Int, val span: Int, val from: Double, val to: Double)

/** The twilight in minutes by latitude and the day's place in the year: a curve of five arcs through the year. */
private fun seasonal(coefficients: List<Pair<Double, Double>>, lat: Double, day: Long): Double {
    val date = civilDate(day)
    val length = if (isLeapYear(date.year)) 366L else 365L
    val dayOfYear = day - daysFromCivil(date.year, 1, 1) + 1
    val n = (if (lat >= 0) dayOfYear + 10 else dayOfYear - (length - 193)).mod(length)
    val (a, b, c, e) = coefficients.map { (k, s) -> k + s / 55 * abs(lat) }
    val segments = listOf(
        Segment(0, 91, a, b),
        Segment(91, 46, b, c),
        Segment(137, 46, c, e),
        Segment(183, 46, e, c),
        Segment(229, 46, c, b),
    )
    for (s in segments) {
        if (n < s.low + s.span) return s.from + (s.to - s.from) / s.span * (n - s.low)
    }
    return b + (a - b) / 91 * (n - 275)
}

// --- The times of a day -----------------------------------------------------------------------------------------------

/** Unrounded minutes after local midnight of each time of a day that exists. Empty on a polar day or night. */
private fun compute(c: Calc, day: Long): Map<String, Double> {
    c.v.obj("monthly")?.let { return monthlyTimes(c, it, day) }
    val times = computeOn(c, day)
    val year = c.v.number("year") ?: return times
    if (times.isEmpty()) return times
    // The authority prints the table of one year every year. Another year's sun may only move a time a little; where it
    // moves it further, far north, it is not the table's.
    val date = civilDate(day)
    val tableDay = daysFromCivil(year.toInt(), date.month, 1) + date.day - 1
    val printed = computeOn(c, tableDay)
    return times.mapValues { (name, x) -> printed[name]?.takeIf { abs(it - x) <= 5 } ?: x }
}

/** The middle day of the lunar month a day is in, within a day of the calendar's. */
private fun monthMiddle(day: Long): Long {
    val month = floor((day - 7.9) / 29.530588861)
    return ceil(7.9 + month * 29.530588861).toLong() + 14
}

/**
 * The table of another town plus whole minutes, set once per lunar month: the difference between two latitudes on its
 * middle day. Those minutes were printed, so of the caller's options only Asr's shadow has a part in them.
 */
private fun monthlyTimes(c: Calc, monthly: Settings, day: Long): Map<String, Double> {
    fun at(v: Settings, lat: Double, lng: Double) =
        Calc(v, lat, lng, c.offset, c.asr, c.ramadan, c.steps, c.elevation, c.height, c.imsakMinutes)
    val lat = monthly.num("lat")
    val lng = monthly.num("lng")
    fun printed(v: Settings) = Calc(v, lat, lng, c.offset, c.asr, false, emptyList(), null, null, null)
    val latitudes = monthly.obj("latitudes").orEmpty()
    val minutes = monthly.obj("minutes").orEmpty()
    val times = LinkedHashMap(compute(at(c.v - "monthly", lat, lng), day))
    val plain = c.v.filterKeys { it in listOf("fajrAngle", "ishaAngle", "ishaMinutes") }
    val middle = monthMiddle(day)
    val there = computeOn(printed(plain), middle)
    val here = computeOn(printed(plain + ("latitudes" to latitudes)), middle)
    val ownDay = computeOn(at(plain, c.lat, c.lng), day)
    if (listOf(times, there, here, ownDay).any { it.isEmpty() }) return emptyMap()
    for ((name, x) in times.toList()) {
        val own = if (name == "imsak" || name == "suhoorEnd") "fajr" else name
        val a = here[own]
        val b = there[own]
        if (a == null || b == null) times.remove(name) else times[name] = x + floor(a - b + (minutes.number(own) ?: 0.0) + 0.5)
    }
    times["sunset"] = ownDay.getValue("sunset")
    return times
}

private fun computeOn(c: Calc, day: Long): Map<String, Double> {
    val v = c.v
    val atMidnight = v.text("sunPosition") == "daily_0h_ut"
    val solver = Solver(day, c.lat, c.lng, atMidnight, v)
    fun local(ut: Double?): Double? = ut?.let { (it + c.offset) * 60 }
    fun solve(altitude: Altitude, morning: Boolean, event: String? = null): Double? =
        local(solver.solve(altitude, morning, event))

    // From high up the sun is seen longer: whoever sees it has not reached sunset, whatever the ground below has.
    val ground = if (v.flag("elevationCorrection") == true) maxOf(0.0, c.elevation ?: 0.0) else 0.0
    val dip = 0.0347 * sqrt(ground + (c.height ?: 0.0))
    val horizon = (v.number("sunriseAltitude") ?: -0.833) - dip
    // A Maghrib set by an angle is lowered by the observer's part of it.
    val lower = dip - 0.0347 * sqrt(ground)
    val sunrise = solve(Altitude.Degrees(horizon), true, "sunrise")
    val sunset = solve(Altitude.Degrees(horizon), false, "sunset")
    if (sunrise == null || sunset == null) {
        // The sun sets for the ground below, but never for someone this high: Dhuhr and Asr are all they have.
        if (lower > 0 && solve(Altitude.Degrees(horizon + lower), true, "sunrise") != null &&
            solve(Altitude.Degrees(horizon + lower), false, "sunset") != null
        ) {
            val below = Calc(v, c.lat, c.lng, c.offset, c.asr, c.ramadan, c.steps, c.elevation, 0.0, c.imsakMinutes)
            return computeOn(below, day).filterKeys { it == "dhuhr" || it == "asr" }
        }
        // No day or no night to share out: the whole day is that of the nearest latitude, if the caller chose that rule.
        val near = c.steps.firstOrNull { it.text("kind") == "nearest_latitude" }
        if (near == null || "seasonalRule" in v) return emptyMap()
        val there = nearestLatitude(near, c.lat)
        return computeOn(
            Calc(v, there, c.lng, c.offset, c.asr, c.ramadan, emptyList(), c.elevation, c.height, c.imsakMinutes),
            day,
        )
    }

    val north = v.obj("north")
    val extra = if (north != null && c.lat >= north.num("latitude")) north.num("minutes") else 0.0
    val plain = if ("altitudes" in v || "latitudes" in v) solve(Altitude.Degrees(horizon), false) else null
    val r = LinkedHashMap<String, Double>()
    r["sunrise"] = sunrise + (v.number("sunriseSafetyMinutes") ?: 0.0) - extra
    r["sunset"] = plain ?: sunset
    r["dhuhr"] = (solver.transit + solver.wave + c.offset) * 60 + (v.number("dhuhrSafetyMinutes") ?: 0.0) + extra
    val shadow = Altitude.Shadow(if (c.asr == "hanafi") 2.0 else 1.0)
    val asr = solve(shadow, false, "asr")
    if (asr != null) r["asr"] = asr + (v.number("asrSafetyMinutes") ?: 0.0) + extra

    val maghribAngle = v.number("maghribAngle")
    val maghrib = if (maghribAngle != null) {
        solve(Altitude.Degrees(-maghribAngle - lower), false, "maghrib")
    } else {
        sunset + (v.number("maghribMinutes") ?: 0.0)
    }
    if (maghrib != null) {
        val ramadanMaghrib = if (c.ramadan) (v.number("maghribRamadanMinutes") ?: 0.0) else 0.0
        r["maghrib"] = maghrib + (v.number("maghribSafetyMinutes") ?: 0.0) + extra + ramadanMaghrib
    }

    val fajrAngle = v.number("fajrAngle")
    var fajr: Double? = if (fajrAngle != null) solve(Altitude.Degrees(-fajrAngle), true, "fajr") else null
    val ishaAngle = v.number("ishaAngle")
    val ishaMinutes = v.number("ishaMinutes")
    val ramadanIsha = v.number("ishaRamadanMinutes")
    var isha: Double? = when {
        ishaAngle != null -> solve(Altitude.Degrees(-ishaAngle), false, "isha")
        // A zero Ramadan value falls back to the ordinary one, as in the Python reference.
        ishaMinutes != null ->
            sunset + (if (c.ramadan && ramadanIsha != null && ramadanIsha != 0.0) ramadanIsha else ishaMinutes)
        else -> null
    }

    if ("seasonalRule" in v) {
        val fixed = "ishaMinutes" in v
        if (abs(c.lat) >= 55) {
            // A seventh of the night replaces the angle.
            val seventh = (sunrise + 1440 - sunset) / 7
            fajr = sunrise - seventh
            isha = if (fixed) isha else sunset + seventh
        }
        val fajrLimit = sunrise - seasonal(MC_FAJR, c.lat, day)
        fajr = fajr?.let { maxOf(it, fajrLimit) } ?: fajrLimit
        if (!fixed) {
            val ishaLimit = sunset + seasonal(MC_ISHA.getValue(checkNotNull(v.text("shafaq"))), c.lat, day)
            isha = isha?.let { minOf(it, ishaLimit) } ?: ishaLimit
        }
    }

    val steps = if ("seasonalRule" in v) emptyList() else c.steps
    for (step in steps) {
        val from = step.text("appliesFrom")
        val until = step.text("appliesUntil")
        if (!from.isNullOrEmpty() && !until.isNullOrEmpty()) {
            val today = isoDate(day).substring(5)
            val inside = if (from <= until) from <= today && today <= until else today >= from || today <= until
            if (!inside) continue
        }
        val prayers = step.text("prayers")
        val forFajr = prayers == "fajr" || prayers == "both"
        val forIsha = prayers == "isha" || prayers == "both"
        if (step.text("kind") == "fixed_minutes") {
            val minutes = step.num("minutes")
            val trigger = step.number("triggerAngle") ?: v.number("fajrAngle")
            // Fajr's night ends this morning, Isha's the next.
            val night = if (forIsha) Solver(day + 1, c.lat, c.lng, atMidnight, emptyMap()) else solver
            if (trigger != null && night.solve(Altitude.Degrees(-trigger), true) == null) {
                if (forFajr) {
                    fajr = sunrise + minutes
                } else {
                    isha = sunset + minutes
                }
            }
            continue
        }
        if (step.text("kind") == "nearest_latitude") {
            // Only a sign that never appears is replaced: by its share of the night where it does appear.
            val there = Solver(day, nearestLatitude(step, c.lat), c.lng, atMidnight, emptyMap())
            val rise = there.solve(Altitude.Degrees(horizon), true) ?: continue
            val set = there.solve(Altitude.Degrees(horizon), false) ?: continue
            val scale = (sunrise + 1440 - sunset) / (rise + 24 - set)
            if (fajr == null && fajrAngle != null) {
                fajr = there.solve(Altitude.Degrees(-fajrAngle), true)?.let { sunrise - (rise - it) * scale }
            }
            if (isha == null && ishaAngle != null) {
                isha = there.solve(Altitude.Degrees(-ishaAngle), false)?.let { sunset + (it - set) * scale }
            }
            // Where the sun is too low for a shadow, or Asr would fall together with Dhuhr, Asr takes its usual share of the
            // afternoon.
            if ((r["asr"] ?: Double.NEGATIVE_INFINITY) < r.getValue("dhuhr") + 1) {
                there.solve(shadow, false)?.let { usual ->
                    val noon = (solver.transit + c.offset) * 60
                    val share = (usual - there.transit) / (set - there.transit)
                    r["asr"] = noon + share * (sunset - noon) + (v.number("asrSafetyMinutes") ?: 0.0) + extra
                }
            }
            continue
        }
        // Twilight capped at a share of the night.
        val following = if (step.text("night") == "coming") {
            local(Solver(day + 1, c.lat, c.lng, atMidnight, v).solve(Altitude.Degrees(horizon), true, "sunrise"))
        } else {
            null
        }
        val nightLength = (following ?: sunrise) + 1440 - sunset
        val angleBased = step.text("kind") == "angle_based"
        fun share(angle: Double): Double = (if (angleBased) angle / 60 else step.num("fraction")) * nightLength
        if (forFajr && (!angleBased || "fajrAngle" in v)) {
            val part = share(v.number("fajrAngle") ?: 0.0)
            val current = fajr
            if (current == null || sunrise - current > part) fajr = sunrise - part
        }
        if (forIsha && "ishaAngle" in v) {
            val part = share(v.num("ishaAngle"))
            val current = isha
            if (current == null || current - sunset > part) isha = sunset + part
        }
    }

    if (fajr != null) {
        val margin = v.number("fajrSafetyMinutes") ?: 0.0
        val fajrTime = fajr + margin
        r["fajr"] = fajrTime
        if (c.imsakMinutes != null) r["imsak"] = fajrTime - c.imsakMinutes
        r["suhoorEnd"] = minOf(r["imsak"] ?: Double.POSITIVE_INFINITY, fajr + minOf(0.0, margin))
    }
    if (isha != null) r["isha"] = isha + (v.number("ishaSafetyMinutes") ?: 0.0)
    return r
}

/** The latitude a `nearest_latitude` step refers to, in the hemisphere of [lat]. */
private fun nearestLatitude(step: Settings, lat: Double): Double =
    if (lat > 0) step.num("latitude") else -step.num("latitude")

/** The result of one day, as dates. The date is the place's local date. */
private fun dayTimes(day: Long, times: Map<String, Double>): DayTimes {
    fun at(name: String): Date? = times[name]?.let { Date(it.toLong()) }
    return DayTimes(
        date = isoDate(day),
        imsak = at("imsak"),
        suhoorEnd = at("suhoorEnd"),
        fajr = at("fajr"),
        sunrise = at("sunrise"),
        dhuhr = at("dhuhr"),
        asr = at("asr"),
        sunset = at("sunset"),
        maghrib = at("maghrib"),
        isha = at("isha"),
    )
}

// BEGIN DATA (generated by scripts/build-drop-in.mjs; do not edit by hand)
private val DATA = arrayOf(
    "{\"version\":\"0.1.1\",\"townRadiusKm\":20,\"methods\":{\"afghanistan\":{\"name\":\"Ministry of Guidance, Hajj and Awqaf (Afghanistan)\",\"country\":\"AF\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":3,\"sunriseSafetyMinutes\":-2,\"dhuhrSafetyMinutes\":1,\"asrSafetyMinutes\":3,\"maghribSafetyMinutes\":5,\"ishaSafetyMinutes\":5,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1.27,\"sunriseSafetyMinutes\":-0.65,\"dhuhrSafetyMinutes\":0.97,\"asrSafetyMinutes\":-0.57,\"maghribSafetyMinutes\":3.76,\"ishaSafetyMinutes\":0.28,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"roundings\":{\"sunset\":\"safe\"},\"steps\":[]}}]},\"algeria\":{\"name\":\"Ministry of Religious Affairs and Wakfs (Algeria)\",\"country\":\"DZ\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":0,\"dhuhrSafetyMinutes\":1,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":4,\"ishaSafetyMinutes\":1,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.72,\"sunriseSafetyMinutes\":-0.1,\"dhuhrSafetyMinutes\":0.63,\"asrSafetyMinutes\":1.01,\"maghribSafetyMinutes\":4.61,\"ishaSafetyMinutes\":0.62,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"altitudes\":{\"sunrise\":0.12,\"sunset\":0.185,\"asr\":0.065,\"fajr\":-0.03,\"isha\":-0.02},\"roundings\":{},\"steps\":[],\"towns\":[{\"lat\":36.73225,\"lng\":3.08746,\"fajrSafetyMinutes\":-0.54,\"sunriseSafetyMinutes\":-0.46,\"asrSafetyMinutes\":0.99,\"maghribSafetyMinutes\":4.82,\"ishaSafetyMinutes\":1.83,\"altitudes\":{\"sunrise\":0.2,\"sunset\":0.222,\"asr\":0.06,\"fajr\":0.225,\"isha\":0.233},\"latitudes\":{\"sunrise\":36.777,\"sunset\":36.77,\"asr\":36.736,\"fajr\":36.847,\"isha\":36.843}}],\"atTown\":true}}]},\"awqaf-ae\":{\"name\":\"General Authority of Islamic Affairs, Endowments and Zakat (UAE)\",\"country\":\"AE\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-5,\"dhuhrSafetyMinutes\":3,\"asrSafetyMinutes\":2,\"maghribSafetyMinutes\":4,\"ishaSafetyMinutes\":2,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-0.94,\"sunriseSafetyMinutes\":-3.38,\"dhuhrSafetyMinutes\":2.25,\"asrSafetyMinutes\":0.62,\"maghribSafetyMinutes\":1.21,\"ishaSafetyMinutes\":0.29,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"sunAt\":{\"sunrise\":{\"formula\":\"exact\"},\"sunset\":{\"formula\":\"exact\"},\"dhuhr\":{\"formula\":\"exact\"},\"asr\":{\"formula\":\"exact\"},\"fajr\":{\"formula\":\"exact\"},\"isha\":{\"formula\":\"exact\"}},\"altitudes\":{\"sunset\":-0.365,\"asr\":0.025},\"asrShadow\":\"noon\",\"roundings\":{},\"steps\":[],\"towns\":[{\"lat\":24.45118,\"lng\":54.39696,\"fajrSafetyMinutes\":-1.01,\"sunriseSafetyMinutes\":-0.96,\"dhuhrSafetyMinutes\":2.38,\"asrSafetyMinutes\":0.29,\"maghribSafetyMinutes\":0.52,\"ishaSafetyMinutes\":0.28,\"altitudes\":{\"sunrise\":-0.549,\"sunset\":-0.514,\"asr\":-0.044,\"isha\":-0.026},\"latitudes\":{\"asr\":24.467}},{\"lat\":25.40177,\"lng\":55.47878,\"fajrSafetyMinutes\":-0.41,\"sunriseSafetyMinutes\":-0.59,\"dhuhrSafetyMinutes\":2.18,\"asrSafetyMinutes\":0.11,\"maghribSafetyMinutes\":0.12,\"ishaSafetyMinutes\":-0.02,\"altitudes\":{\"sunrise\":-0.549,\"sunset\":-0.559,\"asr\":-0.04,\"fajr\":-0.041,\"isha\":-0.045},\"latitudes\":{\"asr\":25.417}},{\"lat\":24.19167,\"lng\":55.76056,\"fajrSafetyMinutes\":-1.06,\"sunriseSafetyMinutes\":-2.23,\"dhuhrSafetyMinutes\":2.92,\"asrSafetyMinutes\":0.85,\"maghribSafetyMinutes\":1.12,\"ishaSafetyMinutes\":0.92,\"altitudes\":{\"sunrise\":-0.549,\"sunset\":-0.57,\"asr\":-0.04,\"fajr\":-0.041},\"latitudes\":{\"sunrise\":24.207,\"sunset\":24.207,\"asr\":24.215,\"fajr\":24.207,\"isha\":24.211}},{\"lat\":25.07725,\"lng\":55.30927,\"fajrSafetyMinutes\":-1.95,\"sunriseSafetyMinutes\":-0.92,\"dhuhrSafetyMinutes\":2.89,\"asrSafetyMinutes\":0.88,\"maghribSafetyMinutes\":2.87,\"ishaSafetyMinutes\":2.68,\"altitudes\":{\"sunrise\":-0.549,\"sunset\":-0.14,\"asr\":-0.031,\"isha\":0.361},\"latitudes\":{\"sunrise\":25.085,\"sunset\":25.13,\"asr\":25.1,\"fajr\":24.77,\"isha\":25.204},\"second\":{\"fajr\":{\"latitude\":25.19,\"minutes\":1,\"keep\":\"later\"}}},{\"lat\":25.11641,\"lng\":56.34141,\"fajrSafetyMinutes\":0.13,\"sunriseSafetyMinutes\":0.15,\"dhuhrSafetyMinutes\":2.13,\"asrSafetyMinutes\":0.05,\"maghribSafetyMinutes\":0.27,\"ishaSafetyMinutes\":0.13,\"altitudes\":{\"sunrise\":-0.549,\"sunset\":-0.514,\"asr\":-0.04},\"latitudes\":{\"sunrise\":25.494,\"sunset\":25.49,\"asr\":25.501,\"fajr\":25.501,\"isha\":25.501}},{\"lat\":25.78953,\"lng\":55.9432,\"fajrSafetyMinutes\":-0.62,\"sunriseSafetyMinutes\":-0.74,\"dhuhrSafetyMinutes\":2.23,\"asrSafetyMinutes\":0.16,\"maghribSafetyMinutes\":0.37,\"ishaSafetyMinutes\":0.3,\"altitudes\":{\"sunrise\":-0.549,\"sunset\":-0.514,\"asr\":-0.04,\"fajr\":-0.03,\"isha\":0.015},\"latitudes\":{\"sunrise\":25.735,\"sunset\":25.731,\"asr\":25.735,\"fajr\":25.735,\"isha\":25.743}},{\"lat\":25.3342,\"lng\":55.41221,\"sunriseSafetyMinutes\":-0.92,\"asrSafetyMinutes\":0.18,\"maghribSafetyMinutes\":0.39,\"ishaSafetyMinutes\":0.25,\"altitudes\":{\"sunrise\":-0.549,\"sunset\":-0.514,\"asr\":-0.04},\"latitudes\":{\"sunrise\":25.308,\"sunset\":25.308,\"asr\":25.316,\"fajr\":25.316,\"isha\":25.316}}],\"atTown\":true}}]},\"awqaf-quds\":{\"name\":\"Islamic Awqaf Department, Jerusalem\",\"country\":\"PS\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":17.9,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":-2,\"dhuhrSafetyMinutes\":0,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":3,\"ishaSafetyMinutes\":1,\"rounding\":\"up\",\"sunriseAltitude\":-1.6,\"elevationCorrection\":false,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":17.9,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-0.58,\"sunriseSafetyMinutes\":3.11,\"dhuhrSafetyMinutes\":-0.42,\"asrSafetyMinutes\":0.61,\"maghribSafetyMinutes\":6.06,\"ishaSafetyMinutes\":-0.01,\"rounding\":\"nearest\",\"sunriseAltitude\":-1.6,\"elevationCorrection\":false,\"year\":1972,\"sunAt\":{\"sunrise\":{\"utc\":21},\"sunset\":{\"utc\":21},\"dhuhr\":{\"utc\":0,\"formula\":\"exact\"},\"asr\":{\"utc\":21},\"fajr\":{\"utc\":21},\"isha\":{\"utc\":21}},\"altitudes\":{\"sunrise\":-0.425,\"sunset\":0.745,\"asr\":0.165,\"fajr\":0.02},\"roundings\":{\"sunset\":\"up\"},\"steps\":[],\"towns\":[{\"lat\":31.7761,\"lng\":35.2358,\"fajrSafetyMinutes\":-3.43,\"sunriseSafetyMinutes\":-1.04,\"asrSafetyMinutes\":0.78,\"maghribSafetyMinutes\":3.57,\"ishaSafetyMinutes\":3.29,\"altitudes\":{},\"latitudes\":{\"sunrise\":30.98,\"sunset\":31.19,\"asr\":31.29,\"fajr\":31.07,\"isha\":30.99},\"second\":{\"sunrise\":{\"latitude\":32.03,\"minutes\":1.88,\"keep\":\"later\"},\"sunset\":{\"latitude\":31.99,\"minutes\":-1,\"keep\":\"earlier\"},\"asr\":{\"latitude\":31.93,\"minutes\":-1,\"keep\":\"earlier\"},\"fajr\":{\"latitude\":32.02,\"minutes\":3,\"keep\":\"later\"},\"isha\":{\"latitude\":32.1,\"minutes\":-3,\"keep\":\"earlier\"}}}],\"atTown\":true}}]},\"bangladesh\":{\"name\":\"Islamic Foundation Bangladesh\",\"country\":\"BD\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":2,\"sunriseSafetyMinutes\":0,\"dhuhrSafetyMinutes\":0,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":2,\"ishaSafetyMinutes\":0,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":2.82,\"sunriseSafetyMinutes\":0,\"dhuhrSafetyMinutes\":0,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":4.34,\"ishaSafetyMinutes\":0,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunAt\":{\"sunset\":{\"utc\":21,\"formula\":\"brief\"},\"fajr\":{\"utc\":21,\"formula\":\"brief\"}},\"altitudes\":{\"sunset\":0.625},\"roundings\":{\"sunrise\":\"safe\",\"dhuhr\":\"safe\",\"asr\":\"safe\",\"sunset\":\"safe\",\"isha\":\"safe\"},\"steps\":[]}}]},\"bosnia\":{\"name\":\"Rijaset of the Islamic Community in Bosnia and Herzegovina\",\"country\":\"BA\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":16,\"maghribMinutes\":0,\"sunriseSafetyMinutes\":-7,\"dhuhrSafetyMinutes\":1,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":7,\"ishaSafetyMinutes\":1,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":16,\"maghribMinutes\":0,\"sunriseSafetyMinutes\":-4.1,\"dhuhrSafetyMinutes\":1.02,\"asrSafetyMinutes\":0.38,\"maghribSafetyMinutes\":7.19,\"ishaSafetyMinutes\":-0.11,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"year\":1954,\"sunAt\":{\"sunrise\":{\"formula\":\"brief\"},\"sunset\":{\"utc\":21,\"formula\":\"brief\"},\"dhuhr\":{\"local\":12},\"asr\":{\"utc\":21,\"formula\":\"brief\"},\"fajr\":{\"utc\":21,\"formula\":\"brief\"}},\"altitudes\":{\"sunrise\":-0.34,\"sunset\":0.185,\"asr\":0.06,\"fajr\":0.07,\"isha\":-0.025},\"fajrSafetyMinutes\":-0.29,\"roundings\":{\"sunset\":\"safe\"},\"steps\":[],\"towns\":[{\"lat\":43.86667,\"lng\":18.43333,\"sunriseSafetyMinutes\":-7.03,\"asrSafetyMinutes\":1.95,\"maghribSafetyMinutes\":7.84,\"ishaSafetyMinutes\":0,\"altitudes\":{\"sunrise\":0.164,\"sunset\":0.304,\"asr\":0.289,\"fajr\":-0.085,\"isha\":-0.007},\"fajrSafetyMinutes\":0.46,\"latitudes\":{\"sunrise\":43.994,\"sunset\":43.898,\"asr\":43.675,\"fajr\":43.775,\"isha\":43.875}}],\"atTown\":true}}]},\"brunei\":{\"name\":\"Ministry of Religious Affairs (Brunei)\",\"country\":\"BN\",\"versions\":[{\"cautious\":{\"fajrAngle\":20,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-1,\"dhuhrSafetyMinutes\":2,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":1,\"ishaSafetyMinutes\":1,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":20,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.02,\"sunriseSafetyMinutes\":0.02,\"dhuhrSafetyMinutes\":1.09,\"asrSafetyMinutes\":0.02,\"maghribSafetyMinutes\":0.02,\"ishaSafetyMinutes\":-0.09,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunAt\":{\"sunrise\":{\"utc\":0,\"formula\":\"brief\"},\"sunset\":{\"utc\":0,\"formula\":\"brief\"},\"dhuhr\":{\"utc\":0,\"formula\":\"brief\"},\"asr\":{\"utc\":0,\"formula\":\"brief\"},\"fajr\":{\"utc\":0,\"formula\":\"brief\"},\"isha\":{\"utc\":0,\"formula\":\"brief\"}},\"altitudes\":{\"isha\":-0.025},\"roundings\":{},\"steps\":[]}}]},\"diyanet\":{\"name\":\"Diyanet \\u0130\\u015fleri Ba\\u015fkanl\\u0131\\u011f\\u0131\",\"country\":\"TR\",\"versions\":[{\"until\":\"1983-01-01\",\"cautious\":{\"fajrAngle\":19,\"ishaAngle\":17,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":19,\"ishaAngle\":17,\"rounding\":\"nearest\",\"roundings\":{},\"steps\":[]}},{\"from\":\"1983-01-01\",\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":-7,\"dhuhrSafetyMinutes\":5,\"asrSafetyMinutes\":4,\"maghribSafetyMinutes\":7,\"ishaSafetyMinutes\":0,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"daily_0h_ut\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-0.18,\"sunriseSafetyMinutes\":-7.02,\"dhuhrSafetyMinutes\":5.07,\"asrSafetyMinutes\":4.02,\"maghribSafetyMinutes\":6.91,\"ishaSafetyMinutes\":-0.03,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"daily_0h_ut\",\"sunAt\":{\"sunrise\":{\"utc\":0,\"formula\":\"exact\"},\"sunset\":{\"utc\":0,\"formula\":\"exact\"},\"dhuhr\":{\"utc\":0,\"formula\":\"exact\"},\"asr\":{\"utc\":0,\"formula\":\"exact\"},\"fajr\":{\"utc\":0,\"formula\":\"exact\"},\"isha\":{\"utc\":0,\"formula\":\"exact\"}},\"altitudes\":{\"sunrise\":0.03,\"sunset\":-0.04,\"asr\":-0.02,\"fajr\":0.05,\"isha\":-0.02},\"roundings\":{\"sunset\":\"safe\"},\"steps\":[],\"towns\":[{\"lat\":39.91987,\"lng\":32.85427,\"fajrSafetyMinutes\":0.08,\"sunriseSafetyMinutes\":-7.01,\"dhuhrSafetyMinutes\":5.03,\"asrSafetyMinutes\":4.11,\"maghribSafetyMinutes\":7.04,\"ishaSafetyMinutes\":0.02,\"altitudes\":{\"sunrise\":0.011,\"asr\":0.007,\"fajr\":-0.007,\"isha\":-0.005},\"latitudes\":{\"sunrise\":39.939,\"sunset\":39.939,\"asr\":39.935,\"fajr\":39.935,\"isha\":39.935}},{\"lat\":36.90812,\"lng\":30.69556,\"fajrSafetyMinutes\":0.02,\"sunriseSafetyMinutes\":-6.79,\"dhuhrSafetyMinutes\":5.08,\"asrSafetyMinutes\":4.13,\"maghribSafetyMinutes\":7.09,\"ishaSafetyMinutes\":0.06,\"altitudes\":{\"sunrise\":-0.022,\"asr\":0.003,\"fajr\":0.015,\"isha\":-0.005},\"latitudes\":{\"sunrise\":36.878,\"sunset\":36.878,\"asr\":36.878,\"fajr\":36.886,\"isha\":36.878}},{\"lat\":41.005,\"lng\":39.72694,\"fajrSafetyMinutes\":0.08,\"sunriseSafetyMinutes\":-6.84,\"dhuhrSafetyMinutes\":5.15,\"asrSafetyMinutes\":4.15,\"maghribSafetyMinutes\":7.16,\"ishaSafetyMinutes\":0.17,\"altitudes\":{\"asr\":-0.008,\"fajr\":0.015,\"isha\":-0.001},\"latitudes\":{\"isha\":40.998}}],\"atTown\":true}}]},\"dum-rf\":{\"name\":\"Spiritual Administration of Muslims of the Russian Federation\",\"country\":\"RU\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":15,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-5,\"dhuhrSafetyMinutes\":6,\"maghribSafetyMinutes\":6,\"ishaSafetyMinutes\":0,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"asrSafetyMinutes\":1,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":15,\"maghribMinutes\":0,\"fajrSafetyMinutes\":2.06,\"sunriseSafetyMinutes\":-3.82,\"dhuhrSafetyMinutes\":4.99,\"maghribSafetyMinutes\":4.96,\"ishaSafetyMinutes\":-0.03,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"sunAt\":{\"sunrise\":{\"formula\":\"brief\"},\"sunset\":{\"utc\":21,\"formula\":\"exact\"},\"dhuhr\":{\"utc\":21,\"formula\":\"exact\"},\"asr\":{\"utc\":21,\"formula\":\"exact\"},\"fajr\":{\"local\":5,\"formula\":\"brief\"},\"isha\":{\"utc\":21,\"formula\":\"exact\"}},\"altitudes\":{\"sunrise\":-0.095,\"asr\":0.025,\"fajr\":-0.235},\"asrSafetyMinutes\":0.61,\"roundings\":{},\"steps\":[]}}]},\"egypt\":{\"name\":\"Egyptian General Survey Authority\",\"country\":\"EG\",\"versions\":[{\"cautious\":{\"fajrAngle\":19.5,\"ishaAngle\":17.5,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":0,\"dhuhrSafetyMinutes\":0,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":0,\"ishaSafetyMinutes\":0,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":19.5,\"ishaAngle\":17.5,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.21,\"sunriseSafetyMinutes\":0.34,\"dhuhrSafetyMinutes\":-0.08,\"asrSafetyMinutes\":-0.05,\"maghribSafetyMinutes\":0.3,\"ishaSafetyMinutes\":-0.06,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"sunAt\":{\"sunrise\":{\"formula\":\"exact\"},\"sunset\":{\"formula\":\"exact\"},\"dhuhr\":{\"formula\":\"exact\"},\"asr\":{\"formula\":\"exact\"},\"fajr\":{\"formula\":\"exact\"},\"isha\":{\"formula\":\"exact\"}},\"altitudes\":{\"sunrise\":-0.095,\"sunset\":0.065,\"asr\":0.01,\"fajr\":-0.06},\"asrShadow\":\"noon\",\"roundings\":{\"sunset\":\"safe\"},\"steps\":[],\"towns\":[{\"lat\":30.06263,\"lng\":31.24967,\"fajrSafetyMinutes\":-0.13,\"sunriseSafetyMinutes\":-0.32,\"dhuhrSafetyMinutes\":-0.1,\"asrSafetyMinutes\":-0.1,\"maghribSafetyMinutes\":-0.04,\"ishaSafetyMinutes\":-0.16,\"altitudes\":{\"sunrise\":0.034,\"fajr\":0.003,\"isha\":-0.015},\"latitudes\":{\"sunrise\":30.074,\"sunset\":30.074,\"asr\":30.074,\"fajr\":30.074,\"isha\":30.074}},{\"lat\":24.09082,\"lng\":32.89942,\"fajrSafetyMinutes\":-0.22,\"sunriseSafetyMinutes\":0.07,\"dhuhrSafetyMinutes\":-0.06,\"asrSafetyMinutes\":-0.06,\"maghribSafetyMinutes\":-0.02,\"ishaSafetyMinutes\":-0.01,\"altitudes\":{\"sunrise\":-0.041,\"fajr\":0.033,\"isha\":0.015},\"latitudes\":{\"sunrise\":23.933,\"sunset\":23.94,\"asr\":23.94,\"fajr\":23.94,\"isha\":23.94}},{\"lat\":31.20176,\"lng\":29.91582,\"fajrSafetyMinutes\":-0.23,\"sunriseSafetyMinutes\":-0.25,\"dhuhrSafetyMinutes\":-0.2,\"asrSafetyMinutes\":-0.2,\"maghribSafetyMinutes\":-0.15,\"ishaSafetyMinutes\":-0.29,\"altitudes\":{\"fajr\":0.003,\"isha\":-0.019},\"latitudes\":{\"sunrise\":31.228,\"sunset\":31.228,\"asr\":31.228,\"fajr\":31.228,\"isha\":31.228}},{\"lat\":22.22273,\"lng\":36.64679,\"fajrSafetyMinutes\":-0.25,\"sunriseSafetyMinutes\":-0.08,\"dhuhrSafetyMinutes\":-0.01,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":0.05,\"ishaSafetyMinutes\":-0.01,\"altitudes\":{\"fajr\":0.052}},{\"lat\":31.55371,\"lng\":25.15793,\"fajrSafetyMinutes\":-0.15,\"sunriseSafetyMinutes\":-0.09,\"dhuhrSafetyMinutes\":-0.03,\"asrSafetyMinutes\":-0.03,\"maghribSafetyMinutes\":-0.07,\"ishaSafetyMinutes\":-0.03,\"altitudes\":{\"sunset\":-0.019,\"fajr\":0.022},\"latitudes\":{\"sunrise\":31.524,\"sunset\":31.539,\"asr\":31.539,\"fajr\":31.539,\"isha\":31.539}}],\"atTown\":true}}]},\"grande-mosquee-paris\":{\"name\":\"Grande Mosqu\\u00e9e de Paris\",\"country\":\"FR\",\"versions\":[{\"cautious\":{\"ishaMinutes\":90,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":-1,\"dhuhrSafetyMinutes\":5,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":3,\"ishaSafetyMinutes\":0,\"rounding\":\"up\",\"seasonalRule\":\"moonsighting_committee\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"ishaMinutes\":90,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-0.01,\"sunriseSafetyMinutes\":0.01,\"dhuhrSafetyMinutes\":4.96,\"asrSafetyMinutes\":-1.94,\"maghribSafetyMinutes\":2.95,\"ishaSafetyMinutes\":-0.05,\"rounding\":\"nearest\",\"seasonalRule\":\"moonsighting_committee\",\"sunriseAltitude\":-0.833,\"sunAt\":{\"sunrise\":{\"formula\":\"exact\"},\"sunset\":{\"formula\":\"exact\"},\"dhuhr\":{\"formula\":\"exact\"},\"asr\":{\"utc\":24,\"formula\":\"exact\"},\"fajr\":{\"formula\":\"exact\"},\"isha\":{\"formula\":\"exact\"}},\"altitudes\":{\"asr\":-0.31},\"asrShadow\":\"noon\",\"roundings\":{\"sunset\":\"up\"},\"steps\":[]}}]},\"iraq\":{\"name\":\"Sunni Endowment Diwan (Iraq)\",\"country\":\"IQ\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":-1,\"dhuhrSafetyMinutes\":5,\"asrSafetyMinutes\":3,\"maghribSafetyMinutes\":3,\"ishaSafetyMinutes\":0,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.02,\"sunriseSafetyMinutes\":0.01,\"dhuhrSafetyMinutes\":5.03,\"asrSafetyMinutes\":3.11,\"maghribSafetyMinutes\":2.25,\"ishaSafetyMinutes\":0.11,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"year\":2021,\"sunAt\":{\"sunrise\":{\"formula\":\"brief\"},\"sunset\":{\"formula\":\"brief\"},\"dhuhr\":{\"formula\":\"brief\"},\"asr\":{\"formula\":\"brief\"},\"fajr\":{\"formula\":\"brief\"},\"isha\":{\"formula\":\"brief\"}},\"altitudes\":{\"sunrise\":-0.175,\"sunset\":-0.135,\"asr\":-0.02,\"isha\":0.015},\"asrShadow\":\"noon\",\"roundings\":{\"sunset\":\"safe\"},\"steps\":[]}}]},\"isna\":{\"name\":\"Islamic Society of North America (ISNA)\",\"country\":null,\"versions\":[{\"until\":\"2011-09-25\",\"cautious\":{\"fajrAngle\":15,\"ishaAngle\":15,\"maghribMinutes\":0,\"roundings\":{},\"steps\":[]}},{\"from\":\"2011-09-25\",\"until\":\"2017-10-27\",\"cautious\":{\"fajrAngle\":17.5,\"ishaAngle\":15,\"maghribMinutes\":0,\"roundings\":{},\"steps\":[]}},{\"from\":\"2017-10-27\",\"cautious\":{\"fajrAngle\":15,\"ishaAngle\":15,\"maghribMinutes\":0,\"roundings\":{},\"steps\":[]}}]},\"jakim\":{\"name\":\"JAKIM (Department of Islamic Development Malaysia)\",\"country\":\"MY\",\"versions\":[{\"until\":\"2020-04-24\",\"cautious\":{\"fajrAngle\":20,\"ishaAngle\":18,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":20,\"ishaAngle\":18,\"rounding\":\"nearest\",\"roundings\":{},\"steps\":[]}},{\"from\":\"2020-04-24\",\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"fajrSafetyMinutes\":5,\"sunriseSafetyMinutes\":-4,\"dhuhrSafetyMinutes\":5,\"asrSafetyMinutes\":5,\"maghribSafetyMinutes\":5,\"ishaSafetyMinutes\":5,\"rounding\":\"nearest\",\"roundings\":{},\"steps\":[],\"towns\":[{\"lat\":4.4155,\"lng\":101.3836,\"sunriseSafetyMinutes\":-7,\"maghribSafetyMinutes\":7}]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":18,\"fajrSafetyMinutes\":1.09,\"sunriseSafetyMinutes\":-0.46,\"dhuhrSafetyMinutes\":2.2,\"asrSafetyMinutes\":1.19,\"maghribSafetyMinutes\":1.3,\"ishaSafetyMinutes\":1.19,\"rounding\":\"nearest\",\"sunAt\":{\"sunrise\":{\"local\":6,\"formula\":\"exact\"},\"sunset\":{\"local\":18,\"formula\":\"exact\"},\"dhuhr\":{\"local\":12,\"formula\":\"exact\"},\"asr\":{\"local\":13,\"formula\":\"exact\"},\"fajr\":{\"local\":5,\"formula\":\"exact\"},\"isha\":{\"local\":18,\"formula\":\"exact\"}},\"roundings\":{},\"steps\":[],\"towns\":[{\"lat\":1.4655,\"lng\":103.7578,\"fajrSafetyMinutes\":1.59,\"sunriseSafetyMinutes\":0.19,\"dhuhrSafetyMinutes\":2.48,\"asrSafetyMinutes\":2.14,\"maghribSafetyMinutes\":1.61,\"ishaSafetyMinutes\":1.02,\"altitudes\":{\"sunrise\":0.052,\"sunset\":0.055,\"asr\":0.156,\"fajr\":-0.047,\"isha\":-0.086},\"latitudes\":{\"sunrise\":1.715,\"sunset\":1.715,\"asr\":1.715,\"fajr\":1.719,\"isha\":1.704}},{\"lat\":6.4414,\"lng\":100.19862,\"fajrSafetyMinutes\":2.71,\"sunriseSafetyMinutes\":-3.55,\"dhuhrSafetyMinutes\":1.88,\"asrSafetyMinutes\":0.81,\"maghribSafetyMinutes\":3.08,\"ishaSafetyMinutes\":2.37,\"altitudes\":{\"sunrise\":0.798,\"sunset\":0.54,\"fajr\":-0.511,\"isha\":0.37},\"latitudes\":{\"sunrise\":6.475,\"sunset\":6.449,\"asr\":6.457,\"fajr\":6.66,\"isha\":6.449}},{\"lat\":5.9749,\"lng\":116.0724,\"fajrSafetyMinutes\":-1.52,\"sunriseSafetyMinutes\":-1.68,\"dhuhrSafetyMinutes\":2.14,\"asrSafetyMinutes\":1.46,\"maghribSafetyMinutes\":2.45,\"ishaSafetyMinutes\":2.39,\"altitudes\":{\"sunrise\":0.415,\"sunset\":0.325,\"asr\":0.087,\"fajr\":0.616,\"isha\":0.314},\"latitudes\":{\"sunrise\":5.76,\"sunset\":5.738,\"asr\":5.692,\"fajr\":5.786,\"isha\":5.76}},{\"lat\":1.55,\"lng\":110.33333,\"fajrSafetyMinutes\":1.01,\"sunriseSafetyMinutes\":0.28,\"dhuhrSafetyMinutes\":3.8",
    "4,\"asrSafetyMinutes\":2.85,\"maghribSafetyMinutes\":4.33,\"ishaSafetyMinutes\":3.46,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.374,\"asr\":0.021,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":1.828,\"sunset\":1.828,\"asr\":1.798,\"fajr\":1.828,\"isha\":1.84}},{\"lat\":3.1412,\"lng\":101.68653,\"fajrSafetyMinutes\":-1.04,\"sunriseSafetyMinutes\":-2.3,\"dhuhrSafetyMinutes\":2.77,\"asrSafetyMinutes\":0.7,\"maghribSafetyMinutes\":1.03,\"ishaSafetyMinutes\":1.42,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.055,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":3.205,\"sunset\":2.69,\"asr\":2.58,\"fajr\":2.62,\"isha\":2.64},\"second\":{\"sunset\":{\"latitude\":3.67,\"minutes\":1,\"keep\":\"later\"},\"asr\":{\"latitude\":3.75,\"minutes\":1,\"keep\":\"later\"},\"fajr\":{\"latitude\":3.75,\"minutes\":1,\"keep\":\"later\"},\"isha\":{\"latitude\":3.74,\"minutes\":1,\"keep\":\"later\"}}},{\"lat\":2.03046,\"lng\":103.31689,\"fajrSafetyMinutes\":1.07,\"sunriseSafetyMinutes\":-0.17,\"dhuhrSafetyMinutes\":2.06,\"asrSafetyMinutes\":0.98,\"maghribSafetyMinutes\":1.21,\"ishaSafetyMinutes\":1.09,\"altitudes\":{\"sunrise\":0.035,\"sunset\":0.062,\"fajr\":-0.025,\"isha\":0.036},\"latitudes\":{\"sunrise\":1.653,\"sunset\":1.653,\"asr\":1.653,\"fajr\":1.653,\"isha\":1.653}},{\"lat\":2.0442,\"lng\":102.5689,\"fajrSafetyMinutes\":0.56,\"sunriseSafetyMinutes\":-0.33,\"dhuhrSafetyMinutes\":1.72,\"asrSafetyMinutes\":1.72,\"maghribSafetyMinutes\":0.62,\"ishaSafetyMinutes\":0.54,\"altitudes\":{\"sunrise\":-0.006,\"asr\":0.23,\"fajr\":0.019,\"isha\":-0.019},\"latitudes\":{\"sunrise\":2.267,\"sunset\":2.267,\"asr\":2.267,\"fajr\":2.267,\"isha\":2.267}},{\"lat\":6.12104,\"lng\":100.36014,\"fajrSafetyMinutes\":-1.96,\"sunriseSafetyMinutes\":-3.22,\"dhuhrSafetyMinutes\":2.29,\"asrSafetyMinutes\":-0.41,\"maghribSafetyMinutes\":1.36,\"ishaSafetyMinutes\":0.86,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.026,\"asr\":-0.362,\"fajr\":0.757,\"isha\":-0.079},\"latitudes\":{\"sunrise\":6.31,\"sunset\":6.195,\"asr\":6.21,\"fajr\":6.34,\"isha\":6.21}},{\"lat\":5.58822,\"lng\":100.37085,\"fajrSafetyMinutes\":-1.26,\"sunriseSafetyMinutes\":-3.11,\"dhuhrSafetyMinutes\":1.34,\"asrSafetyMinutes\":0.06,\"maghribSafetyMinutes\":0.65,\"ishaSafetyMinutes\":-1.14,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.055,\"asr\":-0.242,\"fajr\":0.419,\"isha\":-0.49},\"latitudes\":{\"sunrise\":5.56,\"sunset\":5.09,\"asr\":5.658,\"fajr\":5.35,\"isha\":5.807},\"second\":{\"sunrise\":{\"latitude\":6.35,\"minutes\":0,\"keep\":\"earlier\"},\"sunset\":{\"latitude\":6.19,\"minutes\":-0.12,\"keep\":\"later\"},\"fajr\":{\"latitude\":6.26,\"minutes\":-0.06,\"keep\":\"later\"}}},{\"lat\":5.83333,\"lng\":100.75,\"fajrSafetyMinutes\":-1.53,\"sunriseSafetyMinutes\":-3.65,\"dhuhrSafetyMinutes\":2.85,\"asrSafetyMinutes\":0.4,\"maghribSafetyMinutes\":2.04,\"ishaSafetyMinutes\":1.43,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.055,\"asr\":-0.311,\"fajr\":0.791,\"isha\":-0.068},\"latitudes\":{\"sunrise\":6.303,\"sunset\":6.192,\"asr\":6.233,\"fajr\":6.352,\"isha\":6.233}},{\"lat\":5.6,\"lng\":100.65,\"fajrSafetyMinutes\":-0.75,\"sunriseSafetyMinutes\":-5.66,\"dhuhrSafetyMinutes\":1.45,\"asrSafetyMinutes\":0.76,\"maghribSafetyMinutes\":2.2,\"ishaSafetyMinutes\":3.65,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.31,\"asr\":-0.06,\"fajr\":0.419,\"isha\":0.674},\"latitudes\":{\"sunrise\":4.8,\"sunset\":5.378,\"asr\":5.404,\"fajr\":5.593,\"isha\":5.578},\"second\":{\"sunrise\":{\"latitude\":6.32,\"minutes\":1.59,\"keep\":\"later\"}}},{\"lat\":5.36499,\"lng\":100.56177,\"fajrSafetyMinutes\":-0.66,\"sunriseSafetyMinutes\":-4.44,\"dhuhrSafetyMinutes\":2.1,\"asrSafetyMinutes\":2.01,\"maghribSafetyMinutes\":-1.36,\"ishaSafetyMinutes\":1.95,\"altitudes\":{\"sunrise\":0.36,\"sunset\":-0.62,\"asr\":0.193,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":4.56,\"sunset\":5.235,\"asr\":5.028,\"fajr\":5.27,\"isha\":5.127},\"second\":{\"sunrise\":{\"latitude\":5.82,\"minutes\":0.88,\"keep\":\"later\"},\"fajr\":{\"latitude\":6.16,\"minutes\":-0.94,\"keep\":\"later\"}}},{\"lat\":6.32649,\"lng\":99.8432,\"fajrSafetyMinutes\":-0.7,\"sunriseSafetyMinutes\":-2.35,\"dhuhrSafetyMinutes\":2.22,\"asrSafetyMinutes\":1.03,\"maghribSafetyMinutes\":1.09,\"ishaSafetyMinutes\":1.56,\"altitudes\":{\"sunrise\":0.377,\"sunset\":0.055,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":6.307,\"sunset\":5.94,\"asr\":5.73,\"fajr\":6.25,\"isha\":5.96},\"second\":{\"sunset\":{\"latitude\":7.02,\"minutes\":0,\"keep\":\"later\"},\"asr\":{\"latitude\":7.01,\"minutes\":0,\"keep\":\"later\"},\"fajr\":{\"latitude\":7.13,\"minutes\":0,\"keep\":\"later\"},\"isha\":{\"latitude\":6.92,\"minutes\":0,\"keep\":\"later\"}}},{\"lat\":6.12361,\"lng\":102.24333,\"fajrSafetyMinutes\":-0.22,\"sunriseSafetyMinutes\":-1.38,\"dhuhrSafetyMinutes\":2.61,\"asrSafetyMinutes\":1.53,\"maghribSafetyMinutes\":3.44,\"ishaSafetyMinutes\":-1.6,\"altitudes\":{\"sunrise\":0.46,\"sunset\":0.451,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":6.035,\"sunset\":6.035,\"asr\":6.009,\"fajr\":6.061,\"isha\":5.7},\"second\":{\"isha\":{\"latitude\":6.37,\"minutes\":0,\"keep\":\"earlier\"}}},{\"lat\":4.88441,\"lng\":101.96857,\"fajrSafetyMinutes\":0.5,\"sunriseSafetyMinutes\":-0.13,\"dhuhrSafetyMinutes\":3.44,\"asrSafetyMinutes\":2.38,\"maghribSafetyMinutes\":4.2,\"ishaSafetyMinutes\":-0.72,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.435,\"fajr\":0.449,\"isha\":0.166},\"latitudes\":{\"sunrise\":4.955,\"sunset\":4.974,\"asr\":4.94,\"fajr\":4.978,\"isha\":4.62},\"second\":{\"isha\":{\"latitude\":5.3,\"minutes\":0,\"keep\":\"earlier\"}}},{\"lat\":2.196,\"lng\":102.2405,\"fajrSafetyMinutes\":-0.18,\"sunriseSafetyMinutes\":-1.19,\"dhuhrSafetyMinutes\":2.65,\"asrSafetyMinutes\":1.89,\"maghribSafetyMinutes\":3.28,\"ishaSafetyMinutes\":3.4,\"altitudes\":{\"sunrise\":0.426,\"sunset\":0.41,\"asr\":0.07,\"fajr\":0.419,\"isha\":0.432},\"latitudes\":{\"sunrise\":2.407,\"sunset\":2.407,\"asr\":2.407,\"fajr\":2.407,\"isha\":2.407}},{\"lat\":2.7083,\"lng\":102.5047,\"fajrSafetyMinutes\":0.09,\"sunriseSafetyMinutes\":0.3,\"dhuhrSafetyMinutes\":2.76,\"asrSafetyMinutes\":-1.72,\"maghribSafetyMinutes\":1.89,\"ishaSafetyMinutes\":2.3,\"altitudes\":{\"sunrise\":-0.398,\"sunset\":0.055,\"asr\":-0.799,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":2.742,\"sunset\":2.45,\"fajr\":2.61,\"isha\":2.42},\"second\":{\"sunset\":{\"latitude\":3.02,\"minutes\":-0.12,\"keep\":\"later\"},\"fajr\":{\"latitude\":3.5,\"minutes\":-1,\"keep\":\"later\"},\"isha\":{\"latitude\":3.02,\"minutes\":-0.03,\"keep\":\"later\"}}},{\"lat\":2.5897,\"lng\":102.0913,\"fajrSafetyMinutes\":-1.5,\"sunriseSafetyMinutes\":-0.03,\"dhuhrSafetyMinutes\":2.23,\"asrSafetyMinutes\":-2.23,\"maghribSafetyMinutes\":-1.69,\"ishaSafetyMinutes\":-2.05,\"altitudes\":{\"sunrise\":-0.416,\"sunset\":-0.71,\"asr\":-0.799,\"fajr\":0.419,\"isha\":-0.798},\"latitudes\":{\"sunrise\":2.787,\"sunset\":2.943,\"asr\":2.843,\"fajr\":2.22,\"isha\":2.92},\"second\":{\"fajr\":{\"latitude\":3,\"minutes\":1,\"keep\":\"later\"}}},{\"lat\":2.7297,\"lng\":101.9381,\"fajrSafetyMinutes\":0.06,\"sunriseSafetyMinutes\":1.75,\"dhuhrSafetyMinutes\":2.5,\"asrSafetyMinutes\":-1.43,\"maghribSafetyMinutes\":-0.25,\"ishaSafetyMinutes\":-0.58,\"altitudes\":{\"sunrise\":-0.694,\"sunset\":-0.415,\"asr\":-0.668,\"fajr\":0.345,\"isha\":-0.498},\"latitudes\":{\"sunrise\":2.682,\"sunset\":2.656,\"asr\":2.581,\"fajr\":2.656,\"isha\":2.656}},{\"lat\":2.8147,\"lng\":104.1592,\"fajrSafetyMinutes\":0.55,\"sunriseSafetyMinutes\":-0.37,\"dhuhrSafetyMinutes\":1.61,\"asrSafetyMinutes\":-1.02,\"maghribSafetyMinutes\":0.49,\"ishaSafetyMinutes\":0.51,\"altitudes\":{\"sunrise\":-0.021,\"sunset\":-0.008,\"asr\":-0.344,\"fajr\":-0.004},\"latitudes\":{\"sunrise\":2.804,\"sunset\":2.804,\"asr\":2.857,\"fajr\":2.804,\"isha\":2.804}},{\"lat\":3.8077,\"lng\":103.326,\"fajrSafetyMinutes\":2.39,\"sunriseSafetyMinutes\":1.83,\"dhuhrSafetyMinutes\":3.75,\"asrSafetyMinutes\":1.44,\"maghribSafetyMinutes\":2.88,\"ishaSafetyMinutes\":2.39,\"altitudes\":{\"sunrise\":-0.036,\"sunset\":0.055,\"asr\":-0.256,\"fajr\":0.064,\"isha\":-0.06},\"latitudes\":{\"sunrise\":3.084,\"sunset\":3.08,\"asr\":3.084,\"fajr\":3.084,\"isha\":3.084}},{\"lat\":3.586,\"lng\":102.773,\"fajrSafetyMinutes\":2.33,\"sunriseSafetyMinutes\":2.09,\"dhuhrSafetyMinutes\":4.2,\"asrSafetyMinutes\":3.14,\"maghribSafetyMinutes\":3.33,\"ishaSafetyMinutes\":2.71,\"altitudes\":{\"sunrise\":0.009,\"sunset\":0.055,\"fajr\":0.189,\"isha\":-0.094},\"latitudes\":{\"sunrise\":3.472,\"sunset\":3.464,\"asr\":3.402,\"fajr\":3.464,\"isha\":3.464}},{\"lat\":3.52229,\"lng\":101.90866,\"fajrSafetyMinutes\":1.2,\"sunriseSafetyMinutes\":0.28,\"dhuhrSafetyMinutes\":2.27,\"asrSafetyMinutes\":0.97,\"maghribSafetyMinutes\":1.33,\"ishaSafetyMinutes\":0.94,\"altitudes\":{\"sunrise\":-0.018,\"sunset\":0.036,\"asr\":-0.067,\"isha\":-0.06},\"latitudes\":{\"sunrise\":3.981,\"sunset\":3.981,\"asr\":3.981,\"fajr\":3.981,\"isha\":3.974}},{\"lat\":4.4155,\"lng\":101.3836,\"fajrSafetyMinutes\":0.49,\"sunriseSafetyMinutes\":-7.45,\"dhuhrSafetyMinutes\":1.51,\"asrSafetyMinutes\":-0.73,\"maghribSafetyMinutes\":6.15,\"ishaSafetyMinutes\":0.18,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.055,\"asr\":-0.252,\"fajr\":-0.014,\"isha\":-0.056},\"latitudes\":{\"sunrise\":4.12,\"sunset\":4.21,\"asr\":4.501,\"fajr\":4.501,\"isha\":4.501},\"second\":{\"sunrise\":{\"latitude\":4.91,\"minutes\":0,\"keep\":\"earlier\"},\"sunset\":{\"latitude\":4.78,\"minutes\":0,\"keep\":\"later\"}}},{\"lat\":2.81667,\"lng\":103.48333,\"fajrSafetyMinutes\":1.57,\"sunriseSafetyMinutes\":0.31,\"dhuhrSafetyMinutes\":2.6,\"asrSafetyMinutes\":0.66,\"maghribSafetyMinutes\":1.4,\"ishaSafetyMinutes\":1.27,\"altitudes\":{\"sunrise\":0.052,\"sunset\":-0.026,\"asr\":-0.189,\"fajr\":-0.01,\"isha\":-0.056},\"latitudes\":{\"sunrise\":2.887,\"sunset\":2.887,\"asr\":2.887,\"fajr\":2.895,\"isha\":2.887}},{\"lat\":5.37278,\"lng\":100.27972,\"fajrSafetyMinutes\":-0.4,\"sunriseSafetyMinutes\":1.31,\"dhuhrSafetyMinutes\":1.97,\"asrSafetyMinutes\":-1.24,\"maghribSafetyMinutes\":-0.62,\"ishaSafetyMinutes\":-0.78,\"altitudes\":{\"sunrise\":-0.731,\"sunset\":-0.382,\"asr\":-0.53,\"fajr\":0.336,\"isha\":-0.423},\"latitudes\":{\"sunrise\":5.311,\"sunset\":5.362,\"asr\":5.258,\"fajr\":5.377,\"isha\":5.366}},{\"lat\":3.681,\"lng\":101.5198,\"fajrSafetyMinutes\":0.57,\"sunriseSafetyMinutes\":0.58,\"dhuhrSafetyMinutes\":3.34,\"asrSafetyMinutes\":-1.17,\"maghribSafetyMinutes\":2.31,\"ishaSafetyMinutes\":1.14,\"altitudes\":{\"sunrise\":-0.38,\"sunset\":0.009,\"asr\":-0.799,\"fajr\":0.419,\"isha\":-0.276},\"latitudes\":{\"sunrise\":3.84,\"sunset\":4.223,\"asr\":4.193,\"fajr\":4.193,\"isha\":4.193}},{\"lat\":4.5841,\"lng\":101.0829,\"fajrSafetyMinutes\":1.6,\"sunriseSafetyMinutes\":0.89,\"dhuhrSafetyMinutes\":3.04,\"asrSafetyMinutes\":-1.31,\"maghribSafetyMinutes\":0.75,\"ishaSafetyMinutes\":0.63,\"altitudes\":{\"sunrise\":-0.698,\"sunset\":-0.301,\"asr\":-0.78,\"fajr\":0.093,\"isha\":-0.326},\"latitudes\":{\"sunrise\":4.762,\"sunset\":4.543,\"asr\":4.543,\"fajr\":4.536,\"isha\":4.543}},{\"lat\":5.41667,\"lng\":101.13333,\"fajrSafetyMinutes\":-0.15,\"sunriseSafetyMinutes\":-1.44,\"dhuhrSafetyMinutes\":2.61,\"asrSafetyMinutes\":-1.65,\"maghribSafetyMinutes\":1.72,\"ishaSafetyMinutes\":2.13,\"altitudes\":{\"sunrise\":-0.084,\"sunset\":0.055,\"asr\":-0.773,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":5.018,\"sunset\":4.94,\"asr\":5.208,\"fajr\":5.05,\"isha\":4.9},\"second\":{\"sunset\":{\"latitude\":5.63,\"minutes\":-0.06,\"keep\":\"later\"},\"fajr\":{\"latitude\":5.5,\"minutes\":0,\"keep\":\"later\"},\"isha\":{\"latitude\":5.67,\"minutes\":0,\"keep\":\"later\"}}},{\"lat\":4.02219,\"lng\":101.02083,\"fajrSafetyMinutes\":1.37,\"sunriseSafetyMinutes\":1.03,\"dhuhrSafetyMinutes\":3.51,\"asrSafetyMinutes\":-0.95,\"maghribSafetyMinutes\":1.6,\"ishaSafetyMinutes\":1.36,\"altitudes\":{\"sunrise\":-0.637,\"sunset\":-0.204,\"asr\":-0.799,\"fajr\":0.27,\"isha\":-0.265},\"latitudes\":{\"sunrise\":3.8,\"sunset\":4.211,\"asr\":4.059,\"fajr\":4.211,\"isha\":4.238}},{\"lat\":4.85,\"lng\":100.73333,\"fajrSafetyMinutes\":1.55,\"sunriseSafetyMinutes\":-0.93,\"dhuhrSafetyMinutes\":3.01,\"asrSafetyMinutes\":-0.8,\"maghribSafetyMinutes\":2.17,\"ishaSafetyMinutes\":1.51,\"altitudes\":{\"sunrise\":-0.11,\"sunset\":0.055,\"asr\":-0.652,\"fajr\":0.096,\"isha\":-0.097},\"latitudes\":{\"sunrise\":5.203,\"sunset\":5.073,\"asr\":5.045,\"fajr\":5.073,\"isha\":5.073}},{\"lat\":5.8402,\"lng\":118.1179,\"fajrSafetyMinutes\":0.01,\"sunriseSafetyMinutes\":-1.17,\"dhuhrSafetyMinutes\":2.84,\"asrSafetyMinutes\":1.76,\"maghribSafetyMinutes\":3.91,\"ishaSafetyMinutes\":3.42,\"altitudes\":{\"sunrise\":0.464,\"sunset\":0.509,\"fajr\":0.419,\"isha\":0.392},\"latitudes\":{\"sunrise\":5.529,\"sunset\":5.514,\"asr\":5.529,\"fajr\":5.537,\"isha\":5.529}},{\"lat\":5.8956,\"lng\":117.5557,\"fajrSafetyMinutes\":1.56,\"sunriseSafetyMinutes\":0.95,\"dhuhrSafetyMinutes\":4.53,\"asrSafetyMinutes\":3.57,\"maghribSafetyMinutes\":5.58,\"ishaSafetyMinutes\":5.17,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.506,\"asr\":0.026,\"fajr\":0.453,\"isha\":0.407},\"latitudes\":{\"sunrise\":5.228,\"sunset\":5.228,\"asr\":5.247,\"fajr\":5.247,\"isha\":5.247}},{\"lat\":5.02298,\"lng\":118.32897,\"fajrSafetyMinutes\":-1.15,\"sunriseSafetyMinutes\":-1.9,\"dhuhrSafetyMinutes\":1.68,\"asrSafetyMinutes\":0.62,\"maghribSafetyMinutes\":2.69,\"ishaSafetyMinutes\":2.45,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.493,\"fajr\":0.419,\"isha\":0.438},\"latitudes\":{\"sunrise\":5.038,\"sunset\":5.038,\"asr\":5.038,\"fajr\":5.049,\"isha\":5.049}},{\"lat\":4.24482,\"lng\":117.89115,\"fajrSafetyMinutes\":0.01,\"sunriseSafetyMinutes\":-0.44,\"dhuhrSafetyMinutes\":3.13,\"asrSafetyMinutes\":2.06,\"maghribSafetyMinutes\":3.89,\"ishaSafetyMinutes\":3.41,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.437,\"fajr\":0.489,\"isha\":0.321},\"latitudes\":{\"sunrise\":4.438,\"sunset\":4.438,\"asr\":4.419,\"fajr\":4.453,\"isha\":4.438}},{\"lat\":6.88732,\"lng\":116.82364,\"fajrSafetyMinutes\":-1.59,\"sunriseSafetyMinutes\":-2.97,\"dhuhrSafetyMinutes\":1.54,\"asrSafetyMinutes\":0.48,\"maghribSafetyMinutes\":1.9,\"ishaSafetyMinutes\":1.2,\"altitudes\":{\"sunrise\":0.575,\"sunset\":0.34,\"fajr\":0.49,\"isha\":0.166},\"latitudes\":{\"sunrise\":6.902,\"sunset\":6.902,\"asr\":6.902,\"fajr\":6.928,\"isha\":6.902}},{\"lat\":5.3378,\"lng\":116.1602,\"fajrSafetyMinutes\":-1.86,\"sunriseSafetyMinutes\":-3.59,\"dhuhrSafetyMinutes\":1.57,\"asrSafetyMinutes\":0.49,\"maghribSafetyMinutes\":1.94,\"ishaSafetyMinutes\":1.69,\"altitudes\":{\"sunrise\":0.73,\"sunset\":0.344,\"fajr\":0.56,\"isha\":0.277}},{\"lat\":5.07903,\"lng\":115.54964,\"fajrSafetyMinutes\":-1.65,\"sunriseSafetyMinutes\":-2.3,\"dhuhrSafetyMinutes\":1.57,\"asrSafetyMinutes\":0.51,\"maghribSafetyMinutes\":2.07,\"ishaSafetyMinutes\":2.22,\"altitudes\":{\"sunrise\":0.43,\"sunset\":0.374,\"fajr\":0.511,\"isha\":0.403},\"latitudes\":{\"sunrise\":5.109,\"sunset\":5.102,\"asr\":5.124,\"fajr\":5.124,\"isha\":5.124}},{\"lat\":3.15,\"lng\":101.53333,\"fajrSafetyMinutes\":-1.68,\"sunriseSafetyMinutes\":-3.76,\"dhuhrSafetyMinutes\":2.16,\"asrSafetyMinutes\":0.08,\"maghribSafetyMinutes\":0.43,\"ishaSafetyMinutes\":0.82,\"altitudes\":{\"sunrise\":0.43,\"sunset\":0.055,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":2.961,\"sunset\":2.71,\"asr\":2.59,\"fajr\":2.61,\"isha\":2.65},\"second\":{\"sunset\":{\"latitude\":3.65,\"minutes\":1,\"keep\":\"later\"},\"asr\":{\"latitude\":3.74,\"minutes\":1,\"keep\":\"later\"},\"fajr\":{\"latitude\":3.78,\"minutes\":1,\"keep\":\"later\"},\"isha\":{\"latitude\":3.72,\"minutes\":1.03,\"keep\":\"later\"}}},{\"lat\":3.31667,\"lng\":101.4,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-2.53,\"dhuhrSafetyMinutes\":3.96,\"asrSafetyMinutes\":2.89,\"maghribSafetyMinutes\":4.94,\"ishaSafetyMinutes\":4.62,\"altitudes\":{\"sunrise\":0.405,\"sunset\":0.489,\"fajr\":0.453,\"isha\":0.411},\"latitudes\":{\"sunrise\":3.22,\"sunset\":3.843,\"asr\":3.843,\"fajr\":3.843,\"isha\":3.843}},{\"lat\":3.13333,\"lng\":101.38333,\"fajrSafetyMinutes\":-0.88,\"sunriseSafetyMinutes\":-3.48,\"dhuhrSafetyMinutes\":2.1,\"asrSafetyMinutes\":0.99,\"maghribSafetyMinutes\":1.38,\"ishaSafetyMinutes\":1.86,\"altitudes\":{\"sunrise\":0.457,\"sunset\":0.055,\"fajr\":0.419,\"isha\":0.166},\"latitudes\":{\"sunrise\":2.824,\"sunset\":3.13,\"asr\":2.96,\"fajr\":2.95,\"isha\":3.14},\"second\":{\"sunset\":{\"latitude\":3.34,\"minutes\":-0.06,\"keep\":\"later\"},\"asr\":{\"latitude\":3.4,\"minutes\":-0.03,\"keep\":\"later\"},\"fajr\":{\"latitude\":3.55,\"minutes\":-0.09,\"keep\":\"later\"},\"isha\":{\"latitude\":3.93,\"minutes\":-1,\"keep\":\"later\"}}},{\"lat\":4.75477,\"lng\":115.01011,\"fajrSafetyMinutes\":-0.57,\"sunriseSafetyMinutes\":-1.28,\"dhuhrSafetyMinutes\":2.27,\"asrSafetyMinutes\":1.44,\"maghribSafetyMinutes\":2.68,\"ishaSafetyMinutes\":2.85,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.355,\"asr\":0.053,\"fajr\":0.419,\"isha\":0.396},\"latitudes\":{\"sunrise\":4.796,\"sunset\":4.796,\"asr\":4.796,\"fajr\":4.826,\"isha\":4.796}},{\"lat\":4.39928,\"lng\":113.99163,\"fajrSafetyMinutes\":-0.16,\"sunriseSafetyMinutes\":-0.91,\"dhuhrSafetyMinutes\":2.68,\"asrSafetyMinutes\":1.6,\"maghribSafetyMinutes\":3.58,\"ishaSafetyMinutes\":2.72,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.474,\"fajr\":0.419,\"isha\":0.266},\"latitudes\":{\"sunrise\":3.895,\"sunset\":3.895,\"asr\":3.88,\"fajr\":3.903,\"isha\":3.91}},{\"lat\":3.16667,\"lng\":113.03333,\"fajrSafetyMinutes\":-0.6,\"sunriseSafetyMinutes\":-1.33,\"dhuhrSafetyMinutes\":2.23,\"asrSafetyMinutes\":1.17,\"maghribSafetyMinutes\":3.09,\"ishaSafetyMinutes\":2.81,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.459,\"fajr\":0.419,\"isha\":0.394},\"latitudes\":{\"sunrise\":2.897,\"sunset\":2.897,\"asr\":2.874,\"fajr\":2.908,\"isha\":2.919}},{\"lat\":2.3,\"lng\":111.81667,\"fajrSafetyMinutes\":-1.04,\"sunriseSafetyMinutes\":-1.84,\"dhuhrSafetyMinutes\":2.03,\"asrSafetyMinutes\":1.16,\"maghribSafetyMinutes\":3,\"ishaSafetyMinutes\":2.42,\"altitudes\":{\"sunrise\":0.435,\"sunset\":0.485,\"asr\":0.044,\"fajr\":0.485,\"isha\":0.347},\"latitudes\":{\"sunrise\":2.83,\"sunset\":2.845,\"asr\":2.845,\"fajr\":2.849,\"isha\":2.845}},{\"lat\":2.11667,\"lng\":111.51667,\"fajrSafetyMinutes\":-0.43,\"sunriseSafetyMinutes\":-1.07,\"dhuhrSafetyMinutes\":2.78,\"asrSafetyMinutes\":1.71,\"maghribSafetyMinutes\":3.24,\"ishaSafetyMinutes\":3.31,\"altitudes\":{\"sunrise\":0.426,\"sunset\":0.37,\"fajr\":0.507,\"isha\":0.381},\"latitudes\":{\"sunrise\":2.247,\"sunset\":2.247,\"asr\":2.232,\"fajr\":2.255,\"isha\":2.277}},{\"lat\":1.24722,\"lng\":111.45278,\"fajrSafetyMinutes\":-0.04,\"sunriseSafetyMinutes\":-1.46,\"dhuhrSafetyMinutes\":2.91,\"asrSafetyMinutes\":2.37,\"maghribSafetyMinutes\":3.8,\"ishaSafetyMinutes\":3.67,\"altitudes\":{\"sunrise\":0.556,\"sunset\":0.47,\"asr\":0.123,\"fajr\":0.451,\"isha\":0.434},\"latitudes\":{\"sunrise\":1.796,\"sunset\":1.796,\"asr\":1.796,\"fajr\":1.804,\"isha\":1.811}},{\"lat\":1.16667,\"lng\":110.56667,\"fajrSafetyMinutes\":-0.94,\"sunriseSafetyMinutes\":-2.22,\"dhuhrSafetyMinutes\":1.91,\"asrSafetyMinutes\":0.83,\"maghribSafetyMinutes\":2.63,\"ishaSafetyMinutes\":2.18,\"altitudes\":{\"sunrise\":0.494,\"sunset\":0.429,\"fajr\":0.419,\"isha\":0.321},\"latitudes\":{\"sunrise\":1.475,\"sunset\":1.482,\"asr\":1.482,\"fajr\":1.482,\"isha\":1.482}},{\"lat\":5.3302,\"lng\":103.1408,\"fajrSafetyMinutes\":-0.58,\"sunriseSafetyMinutes\":-1.64,\"dhuhrSafetyMinutes\":2.26,\"asrSafetyMinutes\":1.21,\"maghribSafetyMinutes\":2.39,\"ishaSafetyMinutes\":2.76,\"altitudes\":{\"sunrise\":0.437,\"sunset\":0.281,\"fajr\":0.423,\"isha\":0.374},\"latitudes\":{\"sunrise\":5.268,\"sunset\":5.268,\"asr\":5.268,\"fajr\":5.283,\"isha\":5.279}},{\"lat\":5.7336,\"lng\":102.4897,\"fajrSafetyMinutes\":-0.96,\"sunriseSafetyMinutes\":-1.71,\"dhuhrSafetyMinutes\":1.85,\"asrSafetyMinutes\":0.91,\"maghribSafetyMinutes\":2.51,\"ishaSafetyMinutes\":2.33,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.41,\"asr\":0.026,\"fajr\":0.419,\"isha\":0.366},\"latitudes\":{\"sunrise\":5.441,\"sunset\":5.441,\"asr\":5.441,\"fajr\":5.46,\"isha\":5.441}},{\"lat\":5.0829,\"lng\":103.0857,\"fajrSafetyMinutes\":0.95,\"sunriseSafetyMinutes\":0.2,\"dhuhrSafetyMinutes\":3.78,\"asrSafetyMinutes\":3.02,\"maghribSafetyMinutes\":4.47,\"ishaSafetyMinutes\":4.56,\"altitudes\":{\"sunrise\":0.36,\"sunset\":0.421,\"asr\":0.068,\"fajr\":0.419,\"isha\":0.441},\"latitudes\":{\"sunrise\":5.021,\"sunset\":5.021,\"asr\":5.021,\"fajr\":5.036,\"isha\":5.032}},{\"lat\":4.25,\"lng\":103.41667,\"fajrSafetyMinutes\":0.61,\"sunriseSafetyMinutes\":-0.22,\"dhuhrSafetyMinutes\":3.76,\"asrSafetyMinutes\":2.69,\"maghribSafetyMinutes\":4.52,\"ishaSafetyMinutes\":4.3,\"altitudes\":{\"sunrise\":0.456,\"sunset\":0.436,\"fajr\":0.498,\"isha\":0.381},\"latitudes\":{\"sunrise\":4.516,\"sunset\":4.516,\"asr\":4.516,\"fajr\":4.539,\"isha\":4.524}},{\"lat\":5.28028,\"lng\":115.2475,\"fajrSafetyMinutes\":-0.84,\"sunriseSafetyMinutes\":-2.73,\"dhuhrSafetyMinutes\":2,\"asrSafetyMinutes\":1.33,\"maghribSafetyMinutes\":2.79,\"ishaSafetyMinutes\":2.43,\"altitudes\":{\"sunrise\":0.439,\"sunset\":0.444,\"asr\":0.094,\"fajr\":0.419,\"isha\":0.355},\"latitudes\":{\"sunrise\":5.31,\"sunset\":5.269,\"asr\":5.209}}],\"atTown\":true}}]},\"jordan\":{\"name\":\"Ministry of Awqaf, Islamic Affairs and Holy Places (Jordan)\",\"country\":\"JO\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"sunriseSafetyMinutes\":-2,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":2,\"ishaSafetyMinutes\":1,\"rounding\":\"safe\",\"elevationCorrection\":true,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":18,\"sunriseSafetyMinutes\":-1.61,\"asrSafetyMinutes\":1.02,\"maghribSafetyMinutes\":1.77,\"ishaSafetyMinutes\":-0.6,\"rounding\":\"nearest\",\"elevationCorrection\":true,\"sunAt\":{\"sunrise\":{\"formula\":\"brief\"},\"sunset\":{\"formula\":\"brief\"},\"dhuhr\":{\"formula\":\"brief\"},\"asr\":{\"formula\":\"brief\"},\"fajr\":{\"formula\":\"brief\"},\"isha\":{\"formula\":\"brief\"}},\"dhuhrSafetyMinutes\":0.4,\"altitudes\":{\"asr\":0.08,\"fajr\":-0.155,\"isha\":-0.205},\"asrShadow\":\"noon\",\"fajrSafetyMinutes\":0.41,\"roundings\":{\"sunset\":\"safe\"},\"steps\":[],\"towns\":[{\"lat\":31.95,\"lng\":35.93,\"sunriseSafetyMinutes\":-0.28,\"asrSafetyMinutes\":0",
    ".31,\"maghribSafetyMinutes\":0.01,\"ishaSafetyMinutes\":0.39,\"altitudes\":{\"sunrise\":-0.281,\"sunset\":-0.36,\"asr\":-0.041},\"fajrSafetyMinutes\":-0.28,\"latitudes\":{\"sunrise\":32.02,\"sunset\":32.013,\"asr\":32.02,\"fajr\":32.02,\"isha\":32.02}}],\"atTown\":true}}]},\"karachi\":{\"name\":\"University of Islamic Sciences, Karachi\",\"country\":null,\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"roundings\":{},\"steps\":[]}}]},\"kazakhstan\":{\"name\":\"Spiritual Administration of Muslims of Kazakhstan\",\"country\":\"KZ\",\"highLatitude\":\"angle-based\",\"versions\":[{\"cautious\":{\"fajrAngle\":15,\"ishaAngle\":15,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":-5,\"dhuhrSafetyMinutes\":5,\"asrSafetyMinutes\":5,\"maghribSafetyMinutes\":5,\"ishaSafetyMinutes\":0,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[{\"kind\":\"angle_based\",\"prayers\":\"both\"}]},\"closest\":{\"fajrAngle\":15,\"ishaAngle\":15,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":-3,\"dhuhrSafetyMinutes\":3,\"asrSafetyMinutes\":3,\"maghribSafetyMinutes\":3,\"ishaSafetyMinutes\":0,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"north\":{\"latitude\":48,\"minutes\":2},\"sunAt\":{\"sunrise\":{\"local\":6,\"formula\":\"brief\"},\"sunset\":{\"local\":18,\"formula\":\"brief\"},\"dhuhr\":{\"local\":12,\"formula\":\"brief\"},\"asr\":{\"local\":13,\"formula\":\"brief\"},\"fajr\":{\"local\":5,\"formula\":\"brief\"},\"isha\":{\"local\":18,\"formula\":\"brief\"}},\"roundings\":{\"sunset\":\"safe\"},\"steps\":[{\"kind\":\"angle_based\",\"prayers\":\"both\"}]}}]},\"kemenag\":{\"name\":\"Kementerian Agama Republik Indonesia\",\"country\":\"ID\",\"versions\":[{\"cautious\":{\"fajrAngle\":20,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":3,\"sunriseSafetyMinutes\":-2,\"dhuhrSafetyMinutes\":4,\"asrSafetyMinutes\":3,\"maghribSafetyMinutes\":2,\"ishaSafetyMinutes\":3,\"rounding\":\"safe\",\"sunriseAltitude\":-1,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":20,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":2.54,\"sunriseSafetyMinutes\":-2.46,\"dhuhrSafetyMinutes\":3.45,\"asrSafetyMinutes\":2.4,\"maghribSafetyMinutes\":2.34,\"ishaSafetyMinutes\":2.37,\"rounding\":\"nearest\",\"sunriseAltitude\":-1,\"sunAt\":{\"sunrise\":{\"utc\":0},\"sunset\":{\"utc\":0},\"dhuhr\":{\"utc\":0},\"asr\":{\"utc\":0},\"fajr\":{\"utc\":0},\"isha\":{\"utc\":0}},\"roundings\":{\"sunset\":\"safe\"},\"steps\":[]}}]},\"kuwait\":{\"name\":\"Ministry of Awqaf and Islamic Affairs (Kuwait)\",\"country\":\"KW\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":17.5,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-1,\"maghribSafetyMinutes\":1,\"ishaSafetyMinutes\":1,\"rounding\":\"safe\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":17.5,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-0.9,\"sunriseSafetyMinutes\":-0.55,\"maghribSafetyMinutes\":-1.05,\"ishaSafetyMinutes\":-0.1,\"rounding\":\"nearest\",\"year\":2007,\"sunAt\":{\"sunrise\":{\"utc\":0},\"sunset\":{\"utc\":0},\"dhuhr\":{\"utc\":0},\"asr\":{\"utc\":0},\"fajr\":{\"utc\":0},\"isha\":{\"utc\":0}},\"altitudes\":{\"sunrise\":0.07,\"sunset\":-0.16,\"asr\":-0.23,\"fajr\":0.16},\"dhuhrSafetyMinutes\":-0.06,\"asrSafetyMinutes\":-1.35,\"roundings\":{\"sunset\":\"safe\"},\"steps\":[]}}]},\"libya-awqaf\":{\"name\":\"General Authority of Awqaf and Islamic Affairs (Libya)\",\"country\":\"LY\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":17.5,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-2,\"sunriseSafetyMinutes\":-2,\"dhuhrSafetyMinutes\":4,\"maghribSafetyMinutes\":5,\"ishaSafetyMinutes\":5,\"rounding\":\"nearest\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":17.5,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-3.24,\"sunriseSafetyMinutes\":0.89,\"dhuhrSafetyMinutes\":3.06,\"maghribSafetyMinutes\":6.01,\"ishaSafetyMinutes\":3.1,\"rounding\":\"nearest\",\"year\":1998,\"sunAt\":{\"sunrise\":{\"local\":6},\"sunset\":{\"local\":18},\"dhuhr\":{\"local\":12},\"asr\":{\"local\":13},\"fajr\":{\"local\":5},\"isha\":{\"local\":18}},\"altitudes\":{\"sunrise\":-0.335,\"sunset\":0.555,\"asr\":-0.16,\"fajr\":0.185,\"isha\":-0.07},\"asrSafetyMinutes\":-1.81,\"roundings\":{},\"steps\":[]}}]},\"mjc\":{\"name\":\"Muslim Judicial Council (Cape Town)\",\"country\":\"ZA\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":0,\"dhuhrSafetyMinutes\":0,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":0,\"ishaSafetyMinutes\":0,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"elevationCorrection\":false,\"sunPosition\":\"instant\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.02,\"sunriseSafetyMinutes\":0,\"dhuhrSafetyMinutes\":0.04,\"asrSafetyMinutes\":-0.49,\"maghribSafetyMinutes\":-0.04,\"ishaSafetyMinutes\":-0.12,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"elevationCorrection\":false,\"sunPosition\":\"instant\",\"roundings\":{},\"steps\":[]}}]},\"moonsighting-committee\":{\"name\":\"Moonsighting Committee Worldwide\",\"country\":null,\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"dhuhrSafetyMinutes\":5,\"maghribSafetyMinutes\":3,\"rounding\":\"safe\",\"seasonalRule\":\"moonsighting_committee\",\"shafaq\":\"general\",\"sunriseAltitude\":-0.833,\"elevationCorrection\":false,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"dhuhrSafetyMinutes\":4.98,\"maghribSafetyMinutes\":3,\"rounding\":\"nearest\",\"seasonalRule\":\"moonsighting_committee\",\"shafaq\":\"general\",\"sunriseAltitude\":-0.833,\"elevationCorrection\":false,\"sunAt\":{\"sunrise\":{\"local\":6,\"formula\":\"brief\"},\"sunset\":{\"local\":18,\"formula\":\"brief\"},\"dhuhr\":{\"local\":12,\"formula\":\"brief\"},\"asr\":{\"local\":13,\"formula\":\"brief\"},\"fajr\":{\"local\":5,\"formula\":\"brief\"},\"isha\":{\"local\":18,\"formula\":\"brief\"}},\"sunriseSafetyMinutes\":0,\"asrSafetyMinutes\":0,\"fajrSafetyMinutes\":0,\"ishaSafetyMinutes\":0,\"roundings\":{\"sunset\":\"safe\"},\"steps\":[]}}]},\"morocco\":{\"name\":\"Ministry of Habous and Islamic Affairs (Morocco)\",\"country\":\"MA\",\"versions\":[{\"cautious\":{\"fajrAngle\":19,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":-2,\"dhuhrSafetyMinutes\":6,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":3,\"ishaSafetyMinutes\":1,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"elevationCorrection\":true,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":19,\"ishaAngle\":17,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-0.24,\"sunriseSafetyMinutes\":0.19,\"dhuhrSafetyMinutes\":5.1,\"asrSafetyMinutes\":-0.03,\"maghribSafetyMinutes\":-0.46,\"ishaSafetyMinutes\":0.08,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"elevationCorrection\":true,\"sunAt\":{\"sunrise\":{\"formula\":\"brief\"},\"sunset\":{\"formula\":\"brief\"},\"dhuhr\":{\"formula\":\"brief\"},\"asr\":{\"formula\":\"brief\"},\"fajr\":{\"formula\":\"brief\"},\"isha\":{\"formula\":\"brief\"}},\"altitudes\":{\"sunrise\":-0.375,\"sunset\":-0.6,\"asr\":-0.035,\"fajr\":-0.03},\"roundings\":{},\"steps\":[],\"towns\":[{\"lat\":34.01325,\"lng\":-6.83255,\"fajrSafetyMinutes\":-0.22,\"sunriseSafetyMinutes\":-0.96,\"dhuhrSafetyMinutes\":5.08,\"asrSafetyMinutes\":-0.11,\"maghribSafetyMinutes\":1.91,\"ishaSafetyMinutes\":-0.03,\"altitudes\":{\"sunrise\":-0.151,\"sunset\":-0.175,\"asr\":-0.045,\"fajr\":-0.034,\"isha\":-0.019}},{\"lat\":31.63416,\"lng\":-7.99994,\"fajrSafetyMinutes\":-0.34,\"sunriseSafetyMinutes\":0.01,\"dhuhrSafetyMinutes\":5.14,\"asrSafetyMinutes\":-0.08,\"maghribSafetyMinutes\":1.88,\"ishaSafetyMinutes\":0.14,\"altitudes\":{\"sunrise\":-0.27,\"sunset\":-0.083,\"asr\":-0.045}},{\"lat\":23.68477,\"lng\":-15.95798,\"fajrSafetyMinutes\":-0.37,\"sunriseSafetyMinutes\":-1.29,\"asrSafetyMinutes\":-0.09,\"maghribSafetyMinutes\":1.27,\"ishaSafetyMinutes\":0.09,\"altitudes\":{\"sunrise\":0.396,\"sunset\":0.136,\"asr\":-0.045}},{\"lat\":27.1418,\"lng\":-13.18797,\"fajrSafetyMinutes\":-0.32,\"sunriseSafetyMinutes\":-0.08,\"dhuhrSafetyMinutes\":5.18,\"asrSafetyMinutes\":-0.43,\"maghribSafetyMinutes\":2.26,\"ishaSafetyMinutes\":0.18,\"altitudes\":{\"sunrise\":0.229,\"sunset\":0.406,\"asr\":-0.115}},{\"lat\":35.76727,\"lng\":-5.79975,\"fajrSafetyMinutes\":-0.42,\"sunriseSafetyMinutes\":-0.2,\"dhuhrSafetyMinutes\":5.06,\"asrSafetyMinutes\":-0.12,\"maghribSafetyMinutes\":1.89,\"ishaSafetyMinutes\":0.06,\"altitudes\":{\"sunset\":0.136,\"asr\":-0.045}}],\"atTown\":true}}]},\"muftiyat-kg\":{\"name\":\"Spiritual Administration of Muslims of Kyrgyzstan (Muftiyat)\",\"country\":\"KG\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":16,\"maghribMinutes\":7,\"sunriseSafetyMinutes\":-1,\"asrSafetyMinutes\":2,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]}}]},\"muhammadiyah\":{\"name\":\"Muhammadiyah\",\"country\":\"ID\",\"versions\":[{\"until\":\"2021-03-24\",\"cautious\":{\"fajrAngle\":20,\"ishaAngle\":18,\"roundings\":{},\"steps\":[]}},{\"from\":\"2021-03-24\",\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"roundings\":{},\"steps\":[]}}]},\"muis\":{\"name\":\"Majlis Ugama Islam Singapura (MUIS)\",\"country\":\"SG\",\"versions\":[{\"cautious\":{\"fajrAngle\":20,\"ishaAngle\":18,\"fajrSafetyMinutes\":1,\"dhuhrSafetyMinutes\":2,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":1,\"ishaSafetyMinutes\":1,\"rounding\":\"safe\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":20,\"ishaAngle\":18,\"fajrSafetyMinutes\":1.17,\"dhuhrSafetyMinutes\":1.7,\"asrSafetyMinutes\":0.64,\"maghribSafetyMinutes\":0.65,\"ishaSafetyMinutes\":0.64,\"rounding\":\"nearest\",\"maghribRamadanMinutes\":1,\"sunAt\":{\"sunrise\":{\"utc\":30,\"formula\":\"brief\"},\"sunset\":{\"utc\":30,\"formula\":\"brief\"},\"dhuhr\":{\"utc\":30,\"formula\":\"brief\"},\"asr\":{\"utc\":30,\"formula\":\"brief\"},\"fajr\":{\"utc\":30,\"formula\":\"brief\"},\"isha\":{\"utc\":30,\"formula\":\"brief\"}},\"altitudes\":{\"sunrise\":0.055,\"fajr\":-0.135},\"sunriseSafetyMinutes\":0.43,\"roundings\":{\"sunset\":\"safe\"},\"steps\":[],\"towns\":[{\"lat\":1.28967,\"lng\":103.85007,\"fajrSafetyMinutes\":0.63,\"maghribSafetyMinutes\":0.63,\"altitudes\":{\"sunrise\":-0.041},\"sunriseSafetyMinutes\":0.8,\"latitudes\":{\"sunrise\":1.264,\"sunset\":1.264,\"asr\":1.279,\"fajr\":1.264,\"isha\":1.275}}],\"atTown\":true}}]},\"mwl\":{\"name\":\"Muslim World League\",\"country\":null,\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":17,\"maghribMinutes\":0,\"roundings\":{},\"steps\":[]}}]},\"oman-mara\":{\"name\":\"Ministry of Endowments and Religious Affairs (Oman)\",\"country\":\"OM\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"dhuhrSafetyMinutes\":6,\"asrSafetyMinutes\":6,\"maghribSafetyMinutes\":6,\"ishaSafetyMinutes\":1,\"rounding\":\"nearest\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":18,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.43,\"dhuhrSafetyMinutes\":5.41,\"asrSafetyMinutes\":5.39,\"maghribSafetyMinutes\":5.4,\"ishaSafetyMinutes\":0.4,\"rounding\":\"nearest\",\"sunAt\":{\"sunrise\":{\"utc\":0,\"formula\":\"brief\"},\"sunset\":{\"utc\":0,\"formula\":\"brief\"},\"dhuhr\":{\"utc\":0,\"formula\":\"brief\"},\"asr\":{\"utc\":0,\"formula\":\"brief\"},\"fajr\":{\"utc\":0,\"formula\":\"brief\"},\"isha\":{\"utc\":0,\"formula\":\"brief\"}},\"sunriseSafetyMinutes\":0.41,\"roundings\":{},\"steps\":[]}}]},\"qatar\":{\"name\":\"Qatar Calendar House\",\"country\":\"QA\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaMinutes\":90,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-1,\"sunriseSafetyMinutes\":0,\"dhuhrSafetyMinutes\":1,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":2,\"ishaSafetyMinutes\":2,\"rounding\":\"safe\",\"sunPosition\":\"instant\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaMinutes\":90,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-1.14,\"sunriseSafetyMinutes\":-0.08,\"dhuhrSafetyMinutes\":0.96,\"asrSafetyMinutes\":0.24,\"maghribSafetyMinutes\":5.46,\"ishaSafetyMinutes\":5.46,\"rounding\":\"nearest\",\"sunPosition\":\"instant\",\"altitudes\":{\"sunset\":0.725,\"asr\":-0.145},\"roundings\":{\"sunset\":\"safe\"},\"steps\":[]}}]},\"qmi-azerbaijan\":{\"name\":\"Caucasus Muslims Board (Azerbaijan)\",\"country\":\"AZ\",\"versions\":[{\"cautious\":{\"fajrAngle\":16,\"ishaAngle\":15,\"maghribAngle\":3.5,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-1,\"dhuhrSafetyMinutes\":1,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":1,\"ishaSafetyMinutes\":2,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":16,\"ishaAngle\":15,\"maghribAngle\":3.5,\"fajrSafetyMinutes\":0.02,\"sunriseSafetyMinutes\":0.55,\"dhuhrSafetyMinutes\":0.12,\"asrSafetyMinutes\":0.92,\"maghribSafetyMinutes\":-1.54,\"ishaSafetyMinutes\":-0.74,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"year\":1956,\"sunAt\":{\"sunrise\":{\"utc\":21,\"formula\":\"brief\"},\"maghrib\":{\"utc\":30},\"dhuhr\":{\"utc\":21},\"asr\":{\"utc\":30},\"fajr\":{\"utc\":21,\"formula\":\"brief\"},\"isha\":{\"utc\":30}},\"altitudes\":{\"sunrise\":-0.09,\"maghrib\":-0.285,\"asr\":0.14,\"fajr\":-0.015,\"isha\":-0.135},\"roundings\":{},\"steps\":[],\"towns\":[{\"lat\":40.37767,\"lng\":49.89201,\"fajrSafetyMinutes\":0.01,\"sunriseSafetyMinutes\":0.32,\"asrSafetyMinutes\":-0.26,\"maghribSafetyMinutes\":-0.11,\"ishaSafetyMinutes\":-0.37,\"altitudes\":{\"sunrise\":-0.045,\"maghrib\":-0.028,\"asr\":-0.062,\"fajr\":-0.015,\"isha\":-0.066},\"latitudes\":{\"sunrise\":40.356,\"maghrib\":40.445,\"asr\":40.489,\"fajr\":40.374,\"isha\":40.408}}],\"atTown\":true}}]},\"tatarstan\":{\"name\":\"Spiritual Administration of Muslims of the Republic of Tatarstan\",\"country\":\"RU\",\"highLatitude\":\"tatarstan\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":15,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-1,\"dhuhrSafetyMinutes\":1,\"asrSafetyMinutes\":2,\"maghribSafetyMinutes\":1,\"ishaSafetyMinutes\":1,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"roundings\":{},\"steps\":[{\"kind\":\"fixed_minutes\",\"anchor\":\"sunrise\",\"minutes\":-120,\"prayers\":\"fajr\"},{\"kind\":\"fixed_minutes\",\"anchor\":\"sunset\",\"minutes\":90,\"triggerAngle\":18,\"prayers\":\"isha\"}]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":15,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-0.58,\"sunriseSafetyMinutes\":0.39,\"dhuhrSafetyMinutes\":0.5,\"asrSafetyMinutes\":0.14,\"maghribSafetyMinutes\":0.51,\"ishaSafetyMinutes\":0.49,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"sunAt\":{\"sunrise\":{\"formula\":\"exact\"},\"sunset\":{\"formula\":\"exact\"},\"dhuhr\":{\"formula\":\"exact\"},\"asr\":{\"formula\":\"exact\"},\"fajr\":{\"formula\":\"exact\"},\"isha\":{\"formula\":\"exact\"}},\"altitudes\":{\"sunset\":-0.01,\"asr\":-0.09,\"fajr\":0.01},\"asrShadow\":\"noon\",\"roundings\":{},\"steps\":[{\"kind\":\"fixed_minutes\",\"anchor\":\"sunrise\",\"minutes\":-120,\"prayers\":\"fajr\"},{\"kind\":\"fixed_minutes\",\"anchor\":\"sunset\",\"minutes\":90,\"triggerAngle\":17.9,\"prayers\":\"isha\"}],\"towns\":[{\"lat\":55.78874,\"lng\":49.12214,\"sunriseSafetyMinutes\":0.43,\"dhuhrSafetyMinutes\":0.48,\"asrSafetyMinutes\":0.2,\"maghribSafetyMinutes\":0.42,\"ishaSafetyMinutes\":0.43,\"altitudes\":{\"sunrise\":-0.011,\"sunset\":-0.026,\"asr\":-0.081,\"fajr\":0.011,\"isha\":-0.007},\"latitudes\":{\"sunrise\":55.778,\"sunset\":55.778,\"asr\":55.778,\"fajr\":55.786,\"isha\":55.778}},{\"lat\":54.85821,\"lng\":53.08006,\"fajrSafetyMinutes\":-0.49,\"sunriseSafetyMinutes\":0.51,\"ishaSafetyMinutes\":0.51,\"altitudes\":{\"sunrise\":-0.011,\"sunset\":-0.011,\"isha\":0.004},\"latitudes\":{\"sunset\":54.854,\"fajr\":54.862,\"isha\":54.869}},{\"lat\":54.5378,\"lng\":52.7985,\"fajrSafetyMinutes\":-0.43,\"sunriseSafetyMinutes\":0.56,\"dhuhrSafetyMinutes\":0.51,\"maghribSafetyMinutes\":0.45,\"ishaSafetyMinutes\":0.44,\"altitudes\":{\"sunrise\":-0.011,\"sunset\":-0.011,\"fajr\":-0.007,\"isha\":-0.007},\"latitudes\":{\"sunrise\":54.534,\"sunset\":54.53,\"fajr\":54.534,\"isha\":54.534}},{\"lat\":55.72792,\"lng\":53.1022,\"fajrSafetyMinutes\":-0.57,\"sunriseSafetyMinutes\":0.43,\"dhuhrSafetyMinutes\":0.47,\"ishaSafetyMinutes\":0.51,\"altitudes\":{\"sunrise\":-0.011,\"sunset\":-0.011,\"fajr\":0.008,\"isha\":0.008},\"latitudes\":{\"sunrise\":55.721,\"sunset\":55.721,\"fajr\":55.729,\"isha\":55.725}}],\"atTown\":true}}]},\"tunisia\":{\"name\":\"Institut National de la M\\u00e9t\\u00e9orologie (Tunisia)\",\"country\":\"TN\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":18,\"dhuhrSafetyMinutes\":8,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":5,\"ishaSafetyMinutes\":4,\"rounding\":\"nearest\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":18,\"dhuhrSafetyMinutes\":7,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":2.53,\"ishaSafetyMinutes\":0.21,\"rounding\":\"nearest\",\"altitudes\":{\"sunset\":-0.07,\"fajr\":-0.115,\"isha\":-0.13},\"sunAt\":{\"dhuhr\":{\"utc\":0},\"asr\":{\"utc\":0}},\"fajrSafetyMinutes\":-0.29,\"roundings\":{},\"steps\":[],\"towns\":[{\"lat\":36.8,\"lng\":10.183,\"maghribSafetyMinutes\":1.61,\"ishaSafetyMinutes\":-0.01,\"altitudes\":{\"sunset\":-0.164,\"fajr\":-0.097,\"isha\":-0.1},\"fajrSafetyMinutes\":0.03,\"latitudes\":{\"sunset\":36.796}},{\"lat\":33.924,\"lng\":8.131,\"maghribSafetyMinutes\":1.88,\"ishaSafetyMinutes\":0.03,\"altitudes\":{\"sunset\":-0.235,\"fajr\":-0.245,\"isha\":-0.211},\"fajrSafetyMinutes\":0.17},{\"lat\":37.276,\"lng\":9.873,\"maghribSafetyMinutes\":2.02,\"ishaSafetyMinutes\":0.01,\"altitudes\":{\"sunset\":-0.164,\"fajr\":-0.156,\"isha\":-0.166},\"fajrSafetyMinutes\":-0.05},{\"lat\":32.933,\"lng\":10.45,\"dhuhrSafetyMinutes\":7.01,\"maghribSafetyMinutes\":1.94,\"ishaSafetyMinutes\":0.06,\"altitudes\":{\"sunset\":-0.505,\"fajr\":-0.482,\"isha\":-0.485},\"fajrSafetyMinutes\":-0.06,\"latitudes\":{\"fajr\":32.941}}],\"atTown\":true}}]},\"umm-al-qura\":{\"name\":\"Umm al-Qura (Saudi Arabia)\",\"country\":\"SA\",\"versions\":[{\"until\":\"2008-12-29\",\"cautious\":{\"fajrAngle\":19,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":19,\"rounding\":\"nearest\",\"roundings\":{},\"steps\":[]}},{\"from\":\"2008-12-29\",\"cautious\":{\"fajrAngle\":18.5,\"ishaMinutes\":90,\"ishaRamadanMinutes\":120,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-1,\"dhuhrSafetyMinutes\":1,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":1,\"ishaSafetyMinutes\":1,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":18.5,\"ishaMinutes\":90,\"ishaRamadanMinutes\":120,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.79,\"sunriseSafetyMinutes\":-0.55,\"dhuhrSafetyMinutes\":0.51,\"asrSafetyMinutes\":0.97,\"maghribSafetyMinutes\":0.51,\"ishaSafetyMinutes\":0.51,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunPosition\":\"instant\",\"sunAt\":{\"sunrise\":{\"formula\":\"exact\"},\"sunset\":{\"formula\":\"exact\"},\"dhuhr\":{\"formula\":\"exact\"},\"asr\":{\"utc\":21,\"formula\":\"exact\"},\"fajr\":{\"utc\":21,\"formula\":\"exact\"},\"isha\":{\"formula\":\"exact\"}},\"altitudes\":{\"sunrise\":0.015,\"asr\":0.09,\"fajr\":-0.05},\"roundings\":{\"sunset\":\"safe\"},\"steps\":[],\"towns\":[{\"lat\":21.4225,\"lng\":39.8262,\"fajrSafetyMinutes\":2.72,\"sunriseSafetyMinutes\":-0.47,\"asrSafetyMinutes\":1.55,\"maghribSafetyMinutes\":0.65,\"ishaSafetyMinutes\":0.65,\"altitudes\":{\"sunset\":0.03,\"asr\":0.215,\"fajr\":-0.492},\"latitudes\":{\"fajr\":21.322}},{\"lat\":24.7136,\"lng\":46.6753,\"fajrSafetyMinutes\":3.2,\"sunriseSafetyMinutes\":-0.48,\"asrSafetyMinutes\":2.34,\"altitudes\":{\"asr\":0.36,\"fajr\":-0.589},\"latitudes\":{\"sunrise\":24.71,\"sunset\":24.71,\"asr\":24.621,\"fajr\":24.572}},{\"lat\":28.3835,\"lng\":36.5662,\"fajrSafetyMinutes\":2.48,\"sunriseSafetyMinutes\":-0.61,\"dhuhrSafetyMinutes\":0.5,\"asrSafetyMinutes\":2.44,\"maghribSafetyMinutes\":0.52,\"ishaSafetyMinutes\":0.52,\"altitudes\":{\"sunrise\":0.026,\"asr\":0.364,\"fajr\":-0.418},\"latitudes\":{\"asr\":28.254,\"fajr\":28.269}},{\"lat\":30.9753,\"lng\":41.0381,\"fajrSafetyMinutes\":2.63,\"sunriseSafetyMinutes\":-0.47,\"asrSafetyMinutes\":2.26,\"altitudes\":{\"asr\":0.32,\"fajr\":-0.444},\"latitudes\":{\"asr\":30.845,\"fajr\":30.835}},{\"lat\":16.8892,\"lng\":42.5511,\"fajrSafetyMinutes\":3.44,\"sunriseSafetyMinutes\":-0.48,\"dhuhrSafetyMinutes\":0.49,\"asrSafetyMinutes\":1.28,\"altitudes\":{\"asr\":0.173,\"fajr\":-0.671},\"latitudes\":{\"asr\":16.938,\"fajr\":16.774}}],\"atTown\":true}}]},\"uoif\":{\"name\":\"UOIF (Musulmans de France)\",\"country\":\"FR\",\"versions\":[{\"cautious\":{\"fajrAngle\":12,\"ishaAngle\":12,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-5,\"dhuhrSafetyMinutes\":5,\"maghribSafetyMinutes\":5,\"roundings\":{},\"steps\":[]}}]},\"uzbekistan\":{\"name\":\"Muslims Board of Uzbekistan\",\"country\":\"UZ\",\"versions\":[{\"until\":\"2025-06-26\",\"cautious\":{\"fajrAngle\":15.6,\"ishaAngle\":15.1,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-1,\"dhuhrSafetyMinutes\":5,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":3,\"ishaSafetyMinutes\":0,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":15.6,\"ishaAngle\":15.1,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.54,\"sunriseSafetyMinutes\":0.44,\"dhuhrSafetyMinutes\":4.92,\"asrSafetyMinutes\":-0.05,\"maghribSafetyMinutes\":2.39,\"ishaSafetyMinutes\":-0.56,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunAt\":{\"sunrise\":{\"local\":6},\"sunset\":{\"local\":18},\"dhuhr\":{\"local\":12},\"asr\":{\"local\":13},\"fajr\":{\"local\":5},\"isha\":{\"local\":18}},\"altitudes\":{\"sunrise\":-0.11,\"sunset\":-0.09,\"asr\":0.02,\"fajr\":0.04},\"roundings\":{},\"steps\":[]}},{\"from\":\"2025-06-26\",\"cautious\":{\"fajrAngle\":15.6,\"ishaAngle\":15.1,\"maghribMinutes\":0,\"fajrSafetyMinutes\":1,\"sunriseSafetyMinutes\":-1,\"dhuhrSafetyMinutes\":5,\"asrSafetyMinutes\":0,\"maghribSafetyMinutes\":4,\"ishaSafetyMinutes\":0,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.",
    "833,\"roundings\":{},\"steps\":[]},\"closest\":{\"fajrAngle\":15.6,\"ishaAngle\":15.1,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0.31,\"sunriseSafetyMinutes\":0.73,\"dhuhrSafetyMinutes\":4.9,\"asrSafetyMinutes\":-0.17,\"maghribSafetyMinutes\":3.79,\"ishaSafetyMinutes\":-0.43,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunAt\":{\"sunrise\":{\"local\":6},\"sunset\":{\"local\":18},\"dhuhr\":{\"local\":12},\"asr\":{\"local\":13},\"fajr\":{\"local\":5},\"isha\":{\"local\":18}},\"altitudes\":{\"sunrise\":-0.14,\"fajr\":0.075,\"isha\":0.03},\"roundings\":{},\"steps\":[]}}]},\"wifaq-ul-ulama\":{\"name\":\"Wifaq ul Ulama\",\"country\":\"GB\",\"highLatitude\":\"wifaq-ul-ulama\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":15,\"maghribMinutes\":0,\"fajrSafetyMinutes\":0,\"sunriseSafetyMinutes\":0,\"dhuhrSafetyMinutes\":4,\"asrSafetyMinutes\":1,\"maghribSafetyMinutes\":5,\"ishaSafetyMinutes\":0,\"rounding\":\"safe\",\"sunriseAltitude\":-0.833,\"roundings\":{},\"steps\":[{\"kind\":\"night_fraction\",\"fraction\":0.14285714285714285,\"prayers\":\"isha\"},{\"kind\":\"night_fraction\",\"fraction\":0.496,\"prayers\":\"fajr\"}]},\"closest\":{\"fajrAngle\":18,\"ishaAngle\":15,\"maghribMinutes\":0,\"fajrSafetyMinutes\":-0.07,\"sunriseSafetyMinutes\":-0.1,\"dhuhrSafetyMinutes\":3.9,\"asrSafetyMinutes\":-0.06,\"maghribSafetyMinutes\":4.9,\"ishaSafetyMinutes\":-0.09,\"rounding\":\"nearest\",\"sunriseAltitude\":-0.833,\"sunAt\":{\"sunrise\":{\"formula\":\"brief\"},\"sunset\":{\"formula\":\"brief\"},\"dhuhr\":{\"formula\":\"brief\"},\"asr\":{\"utc\":24,\"formula\":\"exact\"},\"fajr\":{\"formula\":\"brief\"},\"isha\":{\"formula\":\"brief\"}},\"roundings\":{\"sunset\":\"safe\"},\"steps\":[{\"kind\":\"night_fraction\",\"fraction\":0.14285714285714285,\"night\":\"coming\",\"prayers\":\"isha\"},{\"kind\":\"night_fraction\",\"fraction\":0.5,\"prayers\":\"fajr\"}],\"towns\":[{\"lat\":51.50853,\"lng\":-0.12574,\"asrSafetyMinutes\":0.7,\"ishaSafetyMinutes\":-0.1,\"altitudes\":{\"asr\":0.105,\"isha\":0.011},\"latitudes\":{\"asr\":51.442,\"isha\":51.468}}],\"atTown\":true}}]},\"yemen-awqaf\":{\"name\":\"General Authority for Awqaf and Guidance (Yemen)\",\"country\":\"YE\",\"versions\":[{\"cautious\":{\"fajrAngle\":18,\"ishaAngle\":16,\"maghribMinutes\":0,\"dhuhrSafetyMinutes\":10,\"maghribSafetyMinutes\":10,\"rounding\":\"nearest\",\"roundings\":{},\"steps\":[]}}]}},\"highLatitudeRules\":{\"angle-based\":[{\"kind\":\"angle_based\",\"prayers\":\"both\"}],\"one-seventh\":[{\"kind\":\"night_fraction\",\"fraction\":0.14285714285714285,\"prayers\":\"both\"}],\"middle-of-night\":[{\"kind\":\"night_fraction\",\"fraction\":0.5,\"prayers\":\"both\"}],\"one-seventh-isha-summer\":[{\"kind\":\"night_fraction\",\"fraction\":0.14285714285714285,\"prayers\":\"isha\",\"appliesFrom\":\"05-15\",\"appliesUntil\":\"07-31\"}],\"tatarstan\":[{\"kind\":\"fixed_minutes\",\"anchor\":\"sunrise\",\"minutes\":-120,\"prayers\":\"fajr\"},{\"kind\":\"fixed_minutes\",\"anchor\":\"sunset\",\"minutes\":90,\"triggerAngle\":18,\"prayers\":\"isha\"}],\"wifaq-ul-ulama\":[{\"kind\":\"night_fraction\",\"fraction\":0.14285714285714285,\"prayers\":\"isha\"},{\"kind\":\"night_fraction\",\"fraction\":0.496,\"prayers\":\"fajr\"}],\"nearest-latitude\":[{\"kind\":\"nearest_latitude\",\"latitude\":45,\"prayers\":\"both\"}]},\"ramadan\":[[-31590,30],[-31235,29],[-30881,30],[-30526,29],[-30172,30],[-29818,30],[-29464,30],[-29109,29],[-28755,30],[-28400,29],[-28046,30],[-27691,29],[-27337,30],[-26983,30],[-26629,30],[-26274,29],[-25920,30],[-25565,29],[-25211,30],[-24857,30],[-24503,30],[-24149,30],[-23794,29],[-23440,30],[-23085,29],[-22730,29],[-22376,29],[-22022,30],[-21668,30],[-21314,30],[-20959,29],[-20604,29],[-20250,30],[-19895,29],[-19541,30],[-19187,30],[-18833,30],[-18478,29],[-18124,30],[-17769,30],[-17414,29],[-17060,29],[-16706,29],[-16352,29],[-15998,30],[-15643,29],[-15288,29],[-14934,30],[-14580,30],[-14226,30],[-13872,30],[-13517,29],[-13162,29],[-12808,29],[-12453,29],[-12099,29],[-11745,29],[-11391,29],[-11037,30],[-10682,29],[-10327,29],[-9973,29],[-9619,30],[-9265,30],[-8911,30],[-8556,29],[-8202,30],[-7847,29],[-7493,30],[-7138,29],[-6784,29],[-6430,30],[-6076,30],[-5721,29],[-5366,29],[-5012,30],[-4657,29],[-4303,29],[-3949,29],[-3595,30],[-3240,29],[-2886,30],[-2531,29],[-2177,30],[-1823,30],[-1469,30],[-1114,29],[-760,30],[-405,29],[-50,29],[304,29],[658,30],[1012,30],[1366,30],[1721,29],[2075,30],[2430,29],[2785,29],[3139,29],[3493,29],[3847,29],[4201,29],[4556,29],[4910,30],[5265,29],[5619,30],[5973,30],[6327,30],[6682,29],[7036,30],[7391,29],[7746,29],[8100,30],[8454,30],[8808,30],[9162,30],[9517,29],[9871,30],[10226,29],[10580,30],[10934,30],[11288,30],[11642,30],[11997,29],[12351,30],[12706,30],[13060,30],[13415,29],[13769,30],[14123,30],[14478,29],[14832,30],[15187,29],[15541,30],[15895,30],[16249,30],[16604,29],[16958,30],[17313,29],[17667,30],[18022,29],[18376,30],[18730,30],[19084,30],[19439,29],[19793,30],[20148,29],[20502,30],[20857,29],[21211,29],[21565,29],[21919,30],[22274,29],[22629,29],[22983,30],[23337,30],[23691,30],[24045,30],[24400,29],[24754,30],[25109,29],[25463,30],[25818,29],[26172,30],[26526,30],[26880,30],[27235,29],[27590,29],[27944,30],[28299,29],[28653,30],[29007,30],[29361,30],[29716,29],[30070,30],[30425,29],[30779,30],[31134,29],[31488,29],[31842,29],[32196,30],[32551,29],[32906,29],[33260,30],[33614,30],[33968,30],[34322,30],[34677,29],[35031,30],[35386,29],[35741,29],[36095,29],[36449,29],[36803,29],[37157,29],[37512,29],[37866,30],[38221,29],[38575,30],[38929,30],[39283,30],[39637,30],[39992,29],[40347,29],[40701,30],[41056,29],[41410,30],[41764,30],[42118,30],[42473,29],[42828,29],[43182,30],[43537,29],[43891,29],[44245,29],[44599,30],[44953,30],[45308,29],[45663,29],[46017,30],[46371,30],[46725,30],[47080,29],[47434,29],[47789,29],[48143,30],[48498,29],[48852,30],[49206,30],[49560,30],[49915,29],[50269,30],[50624,29],[50978,30],[51333,29],[51687,29],[52041,29],[52395,29],[52750,29],[53104,30],[53459,29],[53813,30],[54167,30],[54521,30],[54876,29],[55230,30],[55585,29],[55939,30],[56294,29],[56648,30],[57002,30],[57356,30],[57710,30],[58065,30],[58420,29],[58774,30],[59128,30],[59482,30],[59836,30],[60191,30],[60546,29],[60901,29],[61255,30],[61609,30],[61963,30],[62317,30],[62672,29],[63027,29],[63381,30],[63736,29],[64090,30],[64444,30],[64798,30],[65152,30],[65507,29],[65862,29],[66216,30],[66570,30],[66924,30],[67279,29],[67633,29],[67987,30],[68342,30],[68697,29],[69051,30],[69405,30],[69759,30],[70113,30],[70468,29],[70822,30],[71177,29],[71531,30],[71885,30],[72239,30],[72593,30],[72948,29],[73303,29],[73657,30],[74012,29],[74366,30],[74720,30]]}"
)
// END DATA
