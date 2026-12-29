# prayer-times

English | [العربية](README.ar.md)

Islamic prayer times for every platform, by [Quran Gallery](https://qurangallery.com/prayer): JavaScript, Python, PHP,
Flutter, Swift, Kotlin, and an HTML tag for any website. One file each, no server, works offline.

- **37 calculation methods, 44 dated versions.** When an authority changed its rule, a past date uses the rule in force then.
- **Every version says how well it is established** and names its document where we found one. Nothing is presented as official when it is not.
- **Checked against the books.** The rules stand next to the words of al-Shāfiʿī, al-Bīrūnī, al-Nawawī and others, with the page. Where a
  book disagrees, or we found none, [it says so](grounding/README.md).
- **Margins and rounding per authority**, not only angles.
- **No invented times.** Where a method gives no Fajr or Isha, you get `null` until you choose a rule.
- **Small and fast.** The light build adds 8 KB to a compressed page, or 12 KB with the timetable. A day of times takes a few microseconds; the
  first year of a new place takes about 10 milliseconds.
- **No dependencies.** Runs in browsers and Node.js 20 or later.

## Install

**Copy one file.** Take the one for your language from [`drop-in/`](drop-in) and put it in your project. That is all.

**Website.** One file and one tag; see [the ready files](drop-in/README.md#on-a-web-page):

```html
<script src="/prayer-times-element-light.js" async></script>
<prayer-times lat="21.4225" lng="39.8262" time-zone="Asia/Riyadh" method="umm-al-qura"></prayer-times>
```

**With an AI assistant.** Tell it: "Add prayer times to this project using github.com/QuranGallery/prayer-times". It will find
[its instructions](AGENTS.md).

**With the shadcn tool,** in any JavaScript project:
`npx shadcn@latest add https://raw.githubusercontent.com/QuranGallery/prayer-times/main/registry/prayer-times.json`.

**JavaScript package.** It is not on npm yet. Install it from this repository:

```sh
npm install github:QuranGallery/prayer-times
```

From npm 12, add `--allow-git=all`: it refuses packages from a repository otherwise.

### The light build

If you do not use [`match: 'closest'`](#accuracy), take the light build. It gives the same times without the settings that only `'closest'` needs.
Import from `@qurangallery/prayer-times/light` or `/light/element`, or copy the file whose name ends in `-light`.

| Added to your page (minified, then gzip) | Light | Full |
|---|---|---|
| `prayerTimes` | 8.4 KB | 16.8 KB |
| `<prayer-times>`, the timetable | 12.2 KB | 20.8 KB |

## Use

```ts
import { prayerTimes, prayerAt, nightParts, dayParts, qibla } from '@qurangallery/prayer-times';

const makkah = { lat: 21.4225, lng: 39.8262, timeZone: 'Asia/Riyadh', method: 'umm-al-qura' } as const;

const times = prayerTimes({ ...makkah, date: '2026-12-29' });
times.fajr; // a Date, or null

times.fajr?.toLocaleTimeString('en', { timeZone: 'Asia/Riyadh', timeStyle: 'short' });

prayerAt(makkah); // { current, next, nextAt } right now
nightParts(makkah); // { firstThird, midnight, lastThird, lastSixth } of the night that begins today, from sunset to the next Fajr
dayParts(makkah); // { quarter, middle } of the day from Fajr to sunset
qibla(51.5074, -0.1278); // 118.99, degrees clockwise from true north
```

Results are `Date` instants. Always format them in the place's own `timeZone`.

### Options

| Option | Meaning |
|---|---|
| `lat`, `lng` | Degrees; north and east are positive |
| `timeZone` | IANA zone of the place |
| `method` | A method id from the table below, or your own parameters: `{ fajrAngle: 18, ishaAngle: 17 }` |
| `date` | Local date `'YYYY-MM-DD'` or a `Date`; default now |
| `asr` | `'standard'` (default) or `'hanafi'`. The method never decides this for you |
| `highLatitude` | `'none'`, `'one-seventh'`, `'one-seventh-isha-summer'`, `'middle-of-night'`, `'angle-based'`, `'nearest-latitude'`, `'nearest-latitude-minutes'`, `'tatarstan'`, `'wifaq-ul-ulama'` |
| `ishaRoom` | Minutes you need to pray Isha before the next Fajr, 0 to 120. With a `nearest-latitude` rule, an Isha found by its angle that leaves no more than this is taken from latitude 45° as well. An Isha of fixed minutes stays |
| `match` | `'cautious'` (default) or `'closest'`; see [Accuracy](#accuracy) |
| `elevation` | Metres; used only by `morocco` and `jordan`, whose tables correct for it |
| `height` | Metres above the surrounding horizon, for someone up a tower or a mountain or in an aircraft, who sees the sun longer. Moves sunrise, sunset, Maghrib and `suhoorEnd`, and what a method counts from them, with every method. A Fajr found by its angle stays the dawn on the ground. Where a high-latitude rule has set Fajr, `suhoorEnd` follows that Fajr instead. Where the sun sets below but never for that person, only Dhuhr and Asr are given |
| `imsakMinutes` | Imsak as minutes before Fajr. Most methods round it down, so it can be up to a minute earlier; it moves with a Fajr you adjust. Without it `imsak` is `null` |
| `ramadan` | Override Ramadan detection (Umm al-Qura calendar, 1883 to 2174; needed outside those years); changes only `umm-al-qura` and, with `match: 'closest'`, Maghrib of `muis` |
| `adjustments` | Minutes to add per time, for example `{ dhuhr: 2 }` |

A wrong value throws a `RangeError` that names it. So does an option in other letters, such as `timezone`, and `madhab` for `asr`.
Other unknown fields are ignored in JavaScript, so a stored place can have a name; TypeScript reports them. A date the place skipped has only `null` times: Samoa
had no 30 December 2011.

The result has `date`, `imsak`, `suhoorEnd`, `fajr`, `sunrise`, `dhuhr`, `asr`, `sunset`, `maghrib` and `isha`.

`nightParts` takes the same options. `firstThird` is where the preferred time of Isha ends, by one view in all four schools; `midnight` is
where it ends by another; `lastThird` and `lastSixth` are when those parts begin. Scholars differ on whether the night ends at Fajr
or at sunrise; it uses Fajr, which gives the earlier `midnight`. [Sources](grounding/README.md#night-parts).

`dayParts` divides the day of fasting. `quarter` is when Duha is at its best. `middle` is the Hanafi limit for intending a fast of
Ramadan, which must be done before it. [Sources](grounding/README.md#day-parts).

Where Fajr is only estimated by a high-latitude rule, so are these.

### High latitudes

In summer, far from the equator, the sky may never get dark enough for a method's Fajr or Isha angle. Scholars differ
on what to do, so the library does not choose silently: the time is `null` unless you pass `highLatitude`.
`kazakhstan`, `tatarstan` and `wifaq-ul-ulama` apply their own authority's rule by default. The two methods built on the
Moonsighting Committee's seasonal curves (`moonsighting-committee`, `grande-mosquee-paris`) carry their own rule and
ignore the option.

`'nearest-latitude'` has the best support in the books: it follows the Islamic Fiqh Council's decision of 1406 AH (1986) and al-Nawawī's
rule of the nearest place. A Fajr or Isha that never comes takes the share of the night it has at latitude 45° on that date. One that
does come is kept, however late, so the time can jump by an hour or more on the day twilight stops ending.
`ishaRoom` makes it borrow a late Isha too: one that leaves no more than that many minutes before Fajr. What is borrowed can still leave less. `'nearest-latitude-minutes'` borrows the length of twilight in minutes, as al-Ramlī has it, and
the share only where Isha and Fajr would then meet.
[Sources](grounding/README.md#nearest-latitude).

`umm-al-qura` has no Isha before 29 December 2008: we found no record of the rule used then, and `highLatitude` does not fill it.

Where the sun does not rise or set at all, every time is `null`; with either `nearest-latitude` rule the whole day, sunrise and sunset
included, is that of latitude 45°. On the shortest days, when the sun is too low to cast a shadow, Asr is `null` too; with
either it takes its usual share of the afternoon. The Council uses latitude 45° above 66° without that condition; this library keeps a real sunrise
and sunset wherever there is one. A time is also `null` where it would fall out of order on the shortest
days and nights near the polar circles. With `'middle-of-night'`, Isha is never later than the next day's Fajr, but the
two can coincide.

## Methods

The confidence shown is that of the current version; older versions are often less certain.

| Id | Authority | Country | Confidence |
|---|---|---|---|
| `afghanistan` | Ministry of Guidance, Hajj and Awqaf (Afghanistan) | AF | medium |
| `algeria` | Ministry of Religious Affairs and Wakfs (Algeria) | DZ | high |
| `awqaf-ae` | General Authority of Islamic Affairs, Endowments and Zakat (UAE) | AE | medium |
| `awqaf-quds` | Islamic Awqaf Department, Jerusalem | PS | medium |
| `bangladesh` | Islamic Foundation Bangladesh | BD | medium |
| `bosnia` | Rijaset of the Islamic Community in Bosnia and Herzegovina | BA | medium |
| `brunei` | Ministry of Religious Affairs (Brunei) | BN | high |
| `diyanet` | Diyanet İşleri Başkanlığı | TR | high |
| `dum-rf` | Spiritual Administration of Muslims of the Russian Federation | RU | low |
| `egypt` | Egyptian General Survey Authority | EG | high |
| `grande-mosquee-paris` | Grande Mosquée de Paris | FR | medium |
| `iraq` | Sunni Endowment Diwan (Iraq) | IQ | medium |
| `isna` | Islamic Society of North America (ISNA) |  | low |
| `jakim` | JAKIM (Department of Islamic Development Malaysia) | MY | low |
| `jordan` | Ministry of Awqaf, Islamic Affairs and Holy Places (Jordan) | JO | medium |
| `karachi` | University of Islamic Sciences, Karachi |  | low |
| `kazakhstan` | Spiritual Administration of Muslims of Kazakhstan | KZ | medium |
| `kemenag` | Kementerian Agama Republik Indonesia | ID | medium |
| `kuwait` | Ministry of Awqaf and Islamic Affairs (Kuwait) | KW | low |
| `libya-awqaf` | General Authority of Awqaf and Islamic Affairs (Libya) | LY | medium |
| `mjc` | Muslim Judicial Council (Cape Town) | ZA | medium |
| `moonsighting-committee` | Moonsighting Committee Worldwide |  | medium |
| `morocco` | Ministry of Habous and Islamic Affairs (Morocco) | MA | medium |
| `muftiyat-kg` | Spiritual Administration of Muslims of Kyrgyzstan (Muftiyat) | KG | medium |
| `muhammadiyah` | Muhammadiyah | ID | medium |
| `muis` | Majlis Ugama Islam Singapura (MUIS) | SG | low |
| `mwl` | Muslim World League |  | low |
| `oman-mara` | Ministry of Endowments and Religious Affairs (Oman) | OM | medium |
| `qatar` | Qatar Calendar House | QA | medium |
| `qmi-azerbaijan` | Caucasus Muslims Board (Azerbaijan) | AZ | medium |
| `tatarstan` | Spiritual Administration of Muslims of the Republic of Tatarstan | RU | medium |
| `tunisia` | Institut National de la Météorologie (Tunisia) | TN | low |
| `umm-al-qura` | Umm al-Qura (Saudi Arabia) | SA | high |
| `uoif` | UOIF (Musulmans de France) | FR | low |
| `uzbekistan` | Muslims Board of Uzbekistan | UZ | medium |
| `wifaq-ul-ulama` | Wifaq ul Ulama | GB | low |
| `yemen-awqaf` | General Authority for Awqaf and Guidance (Yemen) | YE | low |

In JavaScript, the exported `methods` object gives each version's dates, document, issuer and confidence. The other languages
give each method's name and country.

**What confidence means.** Many authorities publish timetables but not the rule behind them. For those, the margins, and
sometimes the angles, were worked out from the published times. It is our own judgement: `high` where the rule
and the published times agree well, `medium` where the sample is small or a detail is unexplained, `low` where we found
only secondary sources or could not confirm the rule.
[One record per authority](grounding/METHODS.md) lists each method’s angles, margins, rounding, rule for high latitudes, document and certainty.
`mwl` and `karachi` are widely used conventions for which we found no document from the body they are named after.

## Accuracy

Against a high-precision ephemeris from 2000 to 2060, solar noon is within 4 seconds and the sun's declination within
0.004 degrees. What decides the last minute is each authority's margins and rounding, and there you choose:

| `match` | Same minute as published | Within one minute | Prayer shown early | Largest difference, but for those days |
|---|---|---|---|---|
| `'cautious'` (default) | 8% | 25% | never, but for the days below | 9 minutes |
| `'closest'` | 97.9% | 99.9% | 1.0%, nearly always by one minute | 5 minutes |

Measured on 434,275 published times of the five prayers and sunrise, from 133 towns of 32 authorities, most of them whole
years. Three in four are Malaysia's, for 2025 to 2027. Its zones differ so much that the default margins are wide there;
without Malaysia, `'closest'` gives the same minute for 98.9%.
For `kazakhstan` and `tatarstan`, which changed their practice, only times since 2026 count. On at most two nights a year,
when the sun only just reaches the twilight angle, `tatarstan` and its authority can disagree on whether it does, and Fajr or
Isha then differs by one to two hours. One Malaysian zone (at Sipitang) prints times up to 17 minutes off its own table on
four days of March 2026. Jerusalem's printed sunrise is 19 minutes off on one day, 4 January 2024.

`'closest'` also reproduces how an authority's own software works: which formula it uses for the sun and at which hour,
the exact twilight, horizon and shadow it stops at, and which reference point it takes for a town. It repeats a table that
is printed unchanged every year (`iraq`, `bosnia`, `kuwait`, `libya-awqaf`, `awqaf-quds`, `qmi-azerbaijan`), and adds the minute that `muis`
puts on Maghrib in Ramadan. Within 20 km of a town whose table we could study, and that differs from its authority's
general rule, you get that town's own times. A `highLatitude` rule you choose yourself always comes first. The
fitted settings move the sun's part of a time by 5 minutes at most, however far from the authority's country.

It was fitted to these times, so the fairer figures are those for times left out of the fit:

| Left out of the fit | Same minute |
|---|---|
| One week in five, in the towns studied | 97.6% (98.4% without Malaysia) |
| Whole towns, so only the method's general rule applies (methods with several towns) | 50% (88% without Malaysia) |
| The whole of 2024, in the 46 Malaysian zones whose tables were not changed since | 96.1% |

It depends on the authority. The same minute, for all its times and for the weeks left out:

| Method | All | Left out | | Method | All | Left out |
|---|---|---|---|---|---|---|
| `kazakhstan` | 100.0% | 100.0% | | `umm-al-qura` | 98.9% | 98.8% |
| `moonsighting-committee` | 100.0% | 100.0% | | `awqaf-ae` | 98.9% | 98.4% |
| `grande-mosquee-paris` * | 100.0% | 99.5% | | `mjc` * | 98.9% | 96.1% |
| `oman-mara` * | 100.0% | 95.7% | | `qatar` | 98.6% | 96.6% |
| `morocco` | 99.8% | 98.4% | | `uzbekistan` * | 98.5% | 93.0% |
| `egypt` | 99.6% | 99.3% | | `wifaq-ul-ulama` | 98.1% | 96.9% |
| `jordan` | 99.6% | 98.5% | | `bangladesh` * | 97.8% | 93.3% |
| `diyanet` | 99.4% | 98.8% | | `jakim` | 97.6% | 97.3% |
| `tatarstan` | 99.4% | 98.7% | | `kemenag` * | 96.6% | 92.5% |
| `brunei` | 99.3% | 99.2% | | `qmi-azerbaijan` | 95.5% | 94.5% |
| `algeria` | 99.3% | 99.1% | | `libya-awqaf` * | 94.0% | 82.1% |
| `muis` | 99.3% | 98.9% | | `kuwait` * | 86.8% | 79.2% |
| `dum-rf` * | 99.3% | 97.5% | | `awqaf-quds` | 85.4% | 78.1% |
| `iraq` | 99.2% | 99.0% | | `bosnia` | 84.0% | 79.9% |
| `tunisia` | 99.1% | 98.6% | | `afghanistan` * | 76.7% | 46.7% |

\* Fewer than 100 days of times, so the figures are rough. `afghanistan` prints the same time for up to 13 days, and
`bosnia`'s table seems to be adjusted by hand; no formula gives those. `jakim` covers 53 of Malaysia's zones, each from one
town. In towns left out, `awqaf-ae`, `tunisia`, `morocco` and `wifaq-ul-ulama` fall to about 65% and `jakim` to 39%, as they
calculate at points they do not publish.

`match` changes nothing for `isna`, `karachi`, `muhammadiyah`, `mwl` and `uoif`, which have no timetable we could
compare, or for `muftiyat-kg` and `yemen-awqaf`, where we have too few times to fit. For `bangladesh` it changes only
Fajr and Maghrib. The timetables belong to their publishers and are not included here.

**Follow your local mosque or authority where its times differ.**

## What the books say

[`grounding/`](grounding/README.md) goes through each rule of the engine with the pages it can be checked against: ḥadīth and fiqh for what
begins a prayer, astronomers from al-Battānī (d. 317 AH) to Meeus for how to calculate it. The engine reproduces the results printed in
al-Marrākushī's, al-Bīrūnī's and two modern authors' worked examples. The same page lists what has no book behind it: some twilight
angles, most of the other rules for short nights, and every setting fitted to a timetable.

## Develop

```sh
npm install
npm test
```

`npm run test:drop-in` rebuilds `drop-in/` and `spec/` from `src/`, then checks every language against the same cases. It needs
the tools of each language. To write a port, or to understand the calculation, read [`spec/SPEC.md`](spec/SPEC.md).

The tests compare the engine with a second implementation of the same rules on 528 cases covering every method version.
`npm run grounding -- --check` looks up the books' quotes on their pages.
To report a wrong time, open an issue with the place, date, method and the published time you expected.

## Versions

Releases are `0.1.x`: only the last number changes, for fixes, new methods and updated rules.

## Licence

MIT. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
