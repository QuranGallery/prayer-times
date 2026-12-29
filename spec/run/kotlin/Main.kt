// Checks drop-in/PrayerTimes.kt against spec/cases.json, as spec/run/python.py does for the Python port.
// Usage: java -jar <jar with the library> <path to spec/cases.json>   (spec/run/kotlin.sh does both steps)
package com.qurangallery.prayertimes.spec

import com.qurangallery.prayertimes.MethodParameters
import com.qurangallery.prayertimes.PrayerCalculator
import com.qurangallery.prayertimes.PrayerOptions
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Date
import kotlin.math.abs
import kotlin.system.exitProcess

private const val TIME_TOLERANCE = 1e-4 // minutes
private const val QIBLA_TOLERANCE = 1e-5 // degrees
private const val MS_PER_MINUTE = 60_000.0
private const val MAX_PRINTED_FAILURES = 20

fun main(args: Array<String>) {
    if (args.size != 1) {
        System.err.println("usage: MainKt <path to spec/cases.json>")
        exitProcess(2)
    }
    val cases = readObject(File(args[0]).readText(Charsets.UTF_8))
    val failures = ArrayList<String>()
    checkTimes(cases.rows("times"), failures)
    checkNow(cases.rows("now"), failures)
    checkParts("night", cases.rows("night"), failures) { options ->
        PrayerCalculator.nightParts(options).let { listOf(it.firstThird, it.midnight, it.lastThird, it.lastSixth) }
    }
    checkParts("day", cases.rows("day"), failures) { options ->
        PrayerCalculator.dayParts(options).let { listOf(it.quarter, it.middle) }
    }
    checkQibla(cases.rows("qibla"), failures)
    checkInvalid(cases, failures)
    failures.take(MAX_PRINTED_FAILURES).forEach(::println)
    val total = listOf("times", "now", "night", "day", "qibla", "invalid").sumOf { cases.rows(it).size }
    println("kotlin: $total cases, ${failures.size} failures")
    exitProcess(if (failures.isEmpty()) 0 else 1)
}

/** Reads a JSON object with the library's own reader, which is private: reached by reflection to keep it so. */
private fun readObject(json: String): Map<String, Any?> {
    val parse = Class.forName("com.qurangallery.prayertimes.PrayerTimesKt")
        .getDeclaredMethod("parseSettings", String::class.java)
    parse.isAccessible = true
    return asObject(parse.invoke(null, json))
}

/** Each time must match the expected minutes after 00:00 UTC of the day, or be null where expected is null. */
private fun checkTimes(rows: List<Any?>, failures: MutableList<String>) {
    for (row in rows) {
        val (optionsJson, expected) = row as List<*>
        val label = optionsJson.toString()
        try {
            val times = PrayerCalculator.prayerTimes(options(asObject(optionsJson)))
            val midnight = LocalDate.parse(times.date).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
            val got = mapOf(
                "imsak" to times.imsak,
                "suhoorEnd" to times.suhoorEnd,
                "fajr" to times.fajr,
                "sunrise" to times.sunrise,
                "dhuhr" to times.dhuhr,
                "asr" to times.asr,
                "sunset" to times.sunset,
                "maghrib" to times.maghrib,
                "isha" to times.isha,
            )
            for ((name, minutes) in asObject(expected)) {
                val minutesGot = got.getValue(name)?.let { (it.time - midnight) / MS_PER_MINUTE }
                val minutesWanted = (minutes as Number?)?.toDouble()
                if (!sameMinutes(minutesGot, minutesWanted)) {
                    failures.add("$label $name: expected $minutes, got $minutesGot")
                }
            }
        } catch (e: Exception) {
            failures.add("$label: $e")
        }
    }
}

/** The current prayer, the next one and its time at each instant. */
private fun checkNow(rows: List<Any?>, failures: MutableList<String>) {
    for (row in rows) {
        val (optionsJson, instant, current, following, at) = row as List<*>
        val label = "$optionsJson at $instant"
        try {
            val now = PrayerCalculator.prayerAt(
                options(asObject(optionsJson)),
                Date(Instant.parse(instant as String).toEpochMilli()),
            )
            val got = Triple(now.current?.key, now.next?.key, now.nextAt?.time)
            val wanted = Triple(
                current as String?,
                following as String?,
                (at as String?)?.let { Instant.parse(it).toEpochMilli() },
            )
            if (got != wanted) failures.add("$label: expected $wanted, got $got")
        } catch (e: Exception) {
            failures.add("$label: $e")
        }
    }
}

/** The parts of each night or day, in minutes after 00:00 UTC of its date. */
private fun checkParts(kind: String, rows: List<Any?>, failures: MutableList<String>, parts: (PrayerOptions) -> List<Date?>) {
    for (row in rows) {
        val optionsJson = (row as List<*>).first()
        val expected = row.drop(1)
        try {
            val o = options(asObject(optionsJson))
            val midnight = LocalDate.parse(o.date as String).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
            val got = parts(o).map { at -> at?.let { (it.time - midnight) / MS_PER_MINUTE } }
            if (got != expected) failures.add("$kind $optionsJson: expected $expected, got $got")
        } catch (e: Exception) {
            failures.add("$kind $optionsJson: $e")
        }
    }
}

private fun checkQibla(rows: List<Any?>, failures: MutableList<String>) {
    for (row in rows) {
        val (lat, lng, degrees) = row as List<*>
        val label = "qibla $lat $lng"
        try {
            val got = PrayerCalculator.qibla((lat as Number).toDouble(), (lng as Number).toDouble())
            val wanted = (degrees as Number).toDouble()
            if (abs(got - wanted) > QIBLA_TOLERANCE) failures.add("$label: expected $wanted, got $got")
        } catch (e: Exception) {
            failures.add("$label: $e")
        }
    }
}

/** Each invalid option, merged over the valid base, must be refused with an IllegalArgumentException that says why. */
private fun checkInvalid(cases: Map<String, Any?>, failures: MutableList<String>) {
    val valid = asObject(cases.getValue("valid"))
    for (bad in cases.rows("invalid")) {
        val overrides = asObject(bad)
        try {
            PrayerCalculator.prayerTimes(options(valid + overrides))
            failures.add("accepted $overrides")
        } catch (e: IllegalArgumentException) {
            if (e.message.isNullOrBlank()) failures.add("refused $overrides without a message")
        } catch (e: Exception) {
            failures.add("$overrides: refused with $e, not an IllegalArgumentException")
        }
    }
}

/** Reads one case's options; keys are camelCase, as in spec/cases.json. */
private fun options(json: Map<String, Any?>): PrayerOptions = PrayerOptions(
    lat = (json.getValue("lat") as Number).toDouble(),
    lng = (json.getValue("lng") as Number).toDouble(),
    timeZone = json.getValue("timeZone") as String,
    method = methodOf(json.getValue("method")),
    date = json["date"],
    asr = json["asr"] as String? ?: "standard",
    highLatitude = json["highLatitude"] as String?,
    match = json["match"] as String? ?: "cautious",
    elevation = (json["elevation"] as Number?)?.toDouble(),
    height = (json["height"] as Number?)?.toDouble(),
    imsakMinutes = (json["imsakMinutes"] as Number?)?.toDouble(),
    ramadan = json["ramadan"] as Boolean?,
    adjustments = adjustments(json),
    ishaRoom = (json["ishaRoom"] as Number?)?.toDouble(),
)

private fun methodOf(value: Any?): Any = when (value) {
    is Map<*, *> -> MethodParameters.fromMap(asObject(value))
    else -> value as String
}

@Suppress("UNCHECKED_CAST")
private fun adjustments(json: Map<String, Any?>): Map<String, Double> =
    (json["adjustments"] as Map<String, Any?>?)?.mapValues { (it.value as Number).toDouble() } ?: emptyMap()

private fun sameMinutes(got: Double?, wanted: Double?): Boolean =
    if (got == null || wanted == null) got == wanted else abs(got - wanted) <= TIME_TOLERANCE

@Suppress("UNCHECKED_CAST")
private fun asObject(value: Any?): Map<String, Any?> = value as Map<String, Any?>

@Suppress("UNCHECKED_CAST")
private fun Map<String, Any?>.rows(key: String): List<Any?> = getValue(key) as List<Any?>
