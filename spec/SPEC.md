# How Islamic prayer times are calculated

For people and AI agents writing prayer times in another language, or checking one. A ready file may already exist in
[`drop-in/`](../drop-in); use that first.

- [`data.json`](data.json): every method's settings, with all merging already done. Generated from `src/`; never edit it.
- [`cases.json`](cases.json): inputs with the results every implementation must give. Generated from the TypeScript engine.
- [`../drop-in/prayer_times.py`](../drop-in/prayer_times.py): the reference port. It uses the standard library only and follows the
  order of this page. **Where this page is unclear, the Python file decides; where Python and `cases.json` disagree, the
  cases do.**

Where each rule comes from: [`grounding/`](../grounding/README.md).

An implementation is correct when every case passes. Do not loosen the comparison and do not special-case an input.

## Rules for a port

1. One file, no dependencies beyond the standard library, no network. It embeds `data.json`.
2. 64-bit floating point everywhere. Keep the order of operations in the formulas.
3. Never invent a time: where a method gives none, return null.
4. Never choose silently for the user: `method` and `timeZone` are required, Asr is standard unless asked, and a time zone is
   never taken from the device unless the caller says so.
5. A wrong option is an error that names the option.
6. `floor` rounds toward minus infinity and `mod` takes the sign of the divisor. Many languages do neither by default.
   "Round half up" is `floor(x + 0.5)`.

## Options

`lat`, `lng`, `timeZone`, `method` are required. `date` (a local date, or an instant converted to the local date; default now),
`asr` (`standard`, `hanafi`), `highLatitude` (`none` or a key of `highLatitudeRules`), `match` (`cautious` default, `closest`),
`elevation`, `height`, `imsakMinutes`, `ishaRoom`, `ramadan`, `adjustments` (`fajr sunrise dhuhr asr maghrib isha`) are optional.

`timeZone` is an IANA name (write it exactly: some platforms refuse `asia/riyadh`; refuse abbreviations such as `AST`, which some platforms
read as another zone), or an offset `±HH:MM` (beyond ±18:00 a
platform may refuse it; no place needs it). In a language without a time zone database, accept the offset, and a function that gives
the offset at an instant. Before about 1900 platforms differ on a place's own offset, so times for a zone name can differ there; with
a `±HH:MM` offset they do not.

Ranges: years 1 to 9999 (Python cannot represent the neighbours of the first day and the last two, and refuses them); lat ±90; lng ±180; elevation -1000 to 100000; height 0 to 100000; imsakMinutes 0 to 120; ishaRoom 0 to 120; adjustments ±1440.

`method` is an id, or the caller's own parameters: `fajrAngle ishaAngle maghribAngle` (0 to 90), `sunriseAltitude` (±90),
`ishaMinutes ishaRamadanMinutes maghribMinutes` (0 to 1440), `{fajr,sunrise,dhuhr,asr,maghrib,isha}SafetyMinutes` (±1440),
`rounding` (`nearest up down safe none`), `seasonalRule` (`moonsighting_committee`), `shafaq` (`general ahmer abyad`),
`elevationCorrection` (true or false), `sunPosition` (`instant daily_0h_ut`). An unknown name is an error. A `seasonalRule` needs
a `shafaq` or `ishaMinutes`; a `shafaq` needs a `seasonalRule`; otherwise `fajrAngle` and one of `ishaAngle`, `ishaMinutes` are
required.

## Results

`date`, and instants or null: `imsak suhoorEnd fajr sunrise dhuhr asr sunset maghrib isha`. In `cases.json` a time is minutes
after 00:00 UTC on `date`; it can be negative or above 1440.

## Steps for one day

1. **Settings.** In `methods[id].versions` take the last with `from <= date < until` (an absent bound is open). Take its
   `closest` if asked for and present, else its `cautious`. If `towns` has one less than `townRadiusKm` away, lay the
   nearest town's keys over the settings. With `atTown: true`, also calculate for the town's `lat` and `lng`.
   The caller's own parameters are used as they are.
2. **High-latitude steps.** No `highLatitude` given, or the method's own: the settings' `steps`. `none` or a seasonal method: no
   steps. Else `highLatitudeRules[name]`.
3. **UTC offset** at 12:00 local time, with the clock-change rule in `_utc_offset`.
4. **Solar day** = day - floor((12 - lng/15 + offset) / 24).
5. **Calculate** (`_compute`): sunrise and sunset, then Dhuhr, Asr, Maghrib, Fajr, Isha, the seasonal rule, the high-latitude
   steps, the margins. No sunrise or no sunset: every time is null, unless the steps have a `nearest_latitude`; then calculate
   the whole day at that latitude (negative unless `lat` is above 0) with the same longitude and offset, and no steps.
6. **Round** each time by `roundings[name]`, else `rounding`, else nearest. `suhoorEnd` always rounds down.
7. **Hold sunset** at Maghrib if only the rounding put it later. Then **drop** times that fall out of order (`_uncapped`).
8. **Convert** to an instant with the caller's adjustment; imsak takes Fajr's. Imsak and suhoorEnd are never after Fajr.
9. **Cap Isha** at the next day's Fajr (`_times_on`). First, if that Fajr is `ishaRoom` minutes (default 0) or less after Isha,
   calculate the day again with Isha borrowed: a `nearest_latitude` step then sets an Isha that has an angle even where it is not
   null. Only Isha is taken from this second calculation.

Only when a local date is asked for: if the offset of the next day is 24 hours or more ahead of this day's, the place skipped the
date, and every time is null. For the current and next prayer, if the day before
was skipped, take the day before that in its place.

A `nearest_latitude` step fills only a Fajr or Isha that has an angle and is null: solve sunrise, sunset and the angle at `latitude`
without any fitted settings, and give the twilight the same share of the place's own night. With `take: "minutes"` it lasts as many
minutes as there instead, unless that does not fit into the place's night: then the share. It fits if the evening, the morning and, when Isha is borrowed
(step 9), `ishaRoom` add up to less than the night. A sign that is already set, and not being replaced, counts with its own length.
Where the sun does not rise or set there either, it changes nothing.
The same step gives Asr, where it is null or less than a minute after Dhuhr (both with their margins), the share of the time from noon
to sunset that it has at `latitude`, then adds Asr's margin.

The hour of an event (`_iterate`) is found in 4 steps, each with the sun of the hour before it, starting from noon. If a step finds no
hour, or the last one still moves by 1e-6 hours or more, it is one of the first or last days of the event: then halve the time between
noon and 12 hours before or after it 30 times. The event is null only if the sun is below the altitude at that noon or above it at
that midnight. An event with an hour of its own (`sunAt`, `asrHours`), and `sunPosition: "daily_0h_ut"`, take one step and no more.

Asr is null where the sun is 90° or more from the zenith at noon (`|lat - declination| >= 90`): nothing casts a shadow.

`height` lowers the horizon of every method by 0.0347° × √metres. With `elevationCorrection`, an `elevation` above 0 is added to it
under the same root. A Maghrib set by `maghribAngle` is lowered by the same amount, less the part that `elevation` alone would give.
Where the sun would set without `height` but never does with it, only Dhuhr and Asr are given, both as without `height`.
`suhoorEnd` is the dawn seen from there, the sun at -`fajrAngle` less the amount that `height` adds, with Fajr's margin; that
Fajr does not move. If the sun does not get that low, take 12 hours before
noon, when it is lowest. Where a rule and not the angle has set Fajr, `suhoorEnd` goes by Fajr as always.

`ramadan` lists `[first day, number of days]` in days since 1970-01-01, by the Umm al-Qura calendar. It is needed only when the
settings have `ishaRamadanMinutes` or `maghribRamadanMinutes` and the caller has not passed `ramadan`.

## Keys of the settings

The parameters above, and these, worked out from published timetables:

| Key | Meaning |
|---|---|
| `sunAt[event]` | Take the sun once at `utc` hours, or `local` mean time, and/or by `formula` (`brief`, `exact`). With `equation: "noon"`, use the equation of time of solar noon |
| `altitudes[event]` | Degrees added to the event's altitude |
| `latitudes[event]` | Latitude to solve the event for |
| `second[event]` | Also solve at `latitude`, add `minutes`, keep the `later` or `earlier` |
| `year` | Use this year's sun for the same month and day. It moves a time by 5 minutes at most |
| `asrShadow: "noon"` | Asr's shadow uses the sun's declination at noon |
| `asrHours` | `[a, b, c]`, hours UT: Asr's shadow uses the declination at `a`, its hour angle the declination at `b`, its equation of time the one at `c` |
| `noonWave` | Add `minutes` × cos 2(L − `phase`) to Dhuhr, or to every prayer and sunrise with `all`, while the sun's longitude L is from `from` up to `to` (`_wave_on`) |
| `monthly` | Calculate the town at `lat`, `lng` instead, then add whole minutes set once per lunar month: on its middle day (`_month_middle`), the time at `latitudes[event]` less the time at the town, plus `minutes[event]`, rounded. Both by the plain angles, and with no other option than `asr`. Sunset is the place's own (`_monthly_times`) |
| `north` | From `latitude` northwards: `minutes` off sunrise, onto Dhuhr, Asr and Maghrib |
| `maghribRamadanMinutes` | Added to Maghrib in Ramadan |
| `ruleMargins` | With a `highLatitude` the caller chose that is not the method's own, the margins of a Fajr or Isha that a step has set or changed, in place of `fajrSafetyMinutes` and `ishaSafetyMinutes`. Left out: 0 |

`sunAt`, `altitudes`, `asrHours` and a `noonWave` with `all` together move a time by 5 minutes at most: beyond that it
is held at 5 minutes. If the sun never gets to the fitted altitude, the time is held at
5 minutes as well: earlier for a morning event more than 6 hours from noon and an evening event less than 6 hours from it, later for
the other two (`_at`).
The wave on Dhuhr has no such limit.

Maghrib is not left well before sunset (`_keep_sunset`, applied before the seasonal rule, after `year` and after `monthly`): if it is
more than 0.7 minutes before and the settings have `altitudes`, `latitudes` or `year`, it becomes sunset less 0.7. Without those
settings it stays, as a caller's own margin may do that. In every other case a sunset after Maghrib becomes Maghrib.

## Prayer now

Collect the five prayers and sunrise of yesterday, today and tomorrow. A day with a Dhuhr but no sunrise begins 12 hours before Dhuhr;
one with neither, at 3 - lng/15 hours UTC of that date. Drop an Isha equal to a Fajr. The current prayer is
the last event at or before the instant; when that event is sunrise there is none. The next prayer is the first after it.

## Parts of the night

The night of a date runs from its sunset to the next day's Fajr, both as shown, a Fajr given by a high-latitude rule
included (if the next day was skipped, the day after). `firstThird` and
`midnight` are a third and half of the night after sunset, rounded down to the minute; `lastThird` and `lastSixth` are a third and a
sixth of it before Fajr, rounded up. All are null when the date was skipped, either end is null, or Fajr is not after sunset. In
`cases.json`, `night` has the options and the four in minutes.

## Parts of the day

The day runs from a date's Fajr to its sunset, both as shown. `quarter` is a quarter of it after Fajr, rounded up; `middle` is
halfway, rounded down. Both are null when Fajr or sunset is, or sunset is not after Fajr. In `cases.json`, `day` has the options and
the two in minutes.

## Check

`spec/run/` has a runner per language. Compare times within 0.0001 minute and the qibla within 0.00001 degree. The entries of
`invalid` each replace options of `valid` and must be refused.
