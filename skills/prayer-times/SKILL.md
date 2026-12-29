---
name: prayer-times
description: Add Islamic prayer times (Fajr, Dhuhr, Asr, Maghrib, Isha), the current and next prayer, or the qibla direction to a project in any language, offline and without an API. Use when an app, website, bot or script needs salah, namaz or adhan times.
---

# Prayer times

The files are in `drop-in/` of https://github.com/QuranGallery/prayer-times. Each is complete by itself.

1. **Pick one file** by the project's language:
   website `prayer-times-element-light.js`; JS/TS `prayer-times-light.mjs` with `prayer-times-light.d.mts`; script tag or CommonJS
   `prayer-times-light.js` (drop `-light` from the name only if you need `match: 'closest'`); Python `prayer_times.py`; PHP `PrayerTimes.php`; Dart/Flutter `prayer_times.dart`; Swift `PrayerTimes.swift`;
   Kotlin/Android `PrayerTimes.kt`.
2. **Copy it unchanged** from `https://raw.githubusercontent.com/QuranGallery/prayer-times/main/drop-in/<file>` into the project.
   Download it; never retype it or write your own calculation. A web page can load the `.js` and `.mjs` files from
   `https://cdn.qurangallerystatic.com/prayer-times/0.1/<file>` instead.
3. **Read the top of the file** for the exact calls.
4. **Ask the user which authority to follow** if it is not known. Do not guess it silently. The file lists the ids with their country
   (`methods`). Common ones: `umm-al-qura` Saudi Arabia, `diyanet` Türkiye, `egypt`, `karachi` Pakistan, `kemenag` Indonesia,
   `jakim` Malaysia, `muis` Singapore, `isna` North America, `mwl` Muslim World League.

## Easy to get wrong

- Give the **place's** time zone, not the server's or the user's, and format every time in it.
- Any time can be null: far from the equator in summer some methods give no Fajr or Isha. Show a dash. Offer `highLatitude` as the
  user's choice; do not fill in a time.
- Asr is `standard` unless asked. Many Hanafi users want `hanafi`: make it a setting.
- `match: 'cautious'` (default) is never earlier than the authority's published time, so it is often a minute later. `'closest'` is
  nearest to the published timetable.
- For the first third, the middle, the last third or the last sixth of the night use `nightParts` (`night_parts` in Python), and for
  the middle of the day of fasting `dayParts` (`day_parts`); do not divide them yourself. That middle is not Dhuhr.
- `height` is for a person up a tower or in an aircraft, not the altitude of a town.
- Between sunrise and Dhuhr there is no current prayer.
- After Isha the next prayer is tomorrow's Fajr. Say so when you show it; a bare time reads as today's.
- Compute on the device each day. There is nothing to fetch or cache.
- Tell the user to follow their local mosque where its times differ.

## Another language

Read `spec/SPEC.md` and port `drop-in/prayer_times.py`. Load `spec/cases.json` in a test: the port is finished when every case
passes, with none skipped and the tolerance unchanged.
