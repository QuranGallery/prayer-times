# prayer-times

Islamic prayer times for JavaScript and TypeScript, by [Quran Gallery](https://qurangallery.com/prayer).

- **37 calculation methods, 44 dated versions.** When an authority changed its rule, a past date uses the rule in force then.
- **Every version says where it comes from** and how well it is established. Nothing is presented as official when it is not.
- **Margins and rounding per authority**, not only angles.
- **No invented times.** Where a method gives no Fajr or Isha, you get `null` until you choose a rule.
- **Fast.** About 2 microseconds for a day of times; a year for one place takes a few milliseconds.
- **No dependencies.** Runs in browsers and Node.js 20 or later.

## Install

The package is not on npm yet. Install it from this repository:

```sh
npm install github:QuranGallery/prayer-times
```

## Use

```ts
import { prayerTimes, prayerAt, qibla } from '@qurangallery/prayer-times';

const makkah = { lat: 21.4225, lng: 39.8262, timeZone: 'Asia/Riyadh', method: 'umm-al-qura' } as const;

const times = prayerTimes({ ...makkah, date: '2026-12-29' });
times.fajr; // a Date, or null

times.fajr?.toLocaleTimeString('en', { timeZone: 'Asia/Riyadh', timeStyle: 'short' });

prayerAt(makkah); // { current, next, nextAt } right now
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
| `highLatitude` | `'none'`, `'one-seventh'`, `'one-seventh-isha-summer'`, `'middle-of-night'`, `'angle-based'`, `'tatarstan'`, `'wifaq-ul-ulama'` |
| `match` | `'cautious'` (default) or `'closest'`; see [Accuracy](#accuracy) |
| `elevation` | Metres; used only by `morocco` and `jordan`, whose tables correct for it |
| `imsakMinutes` | Imsak as minutes before Fajr; without it `imsak` is `null` |
| `ramadan` | Override Ramadan detection (Umm al-Qura calendar); changes only `umm-al-qura` |
| `adjustments` | Minutes to add per time, for example `{ dhuhr: 2 }` |

Wrong input throws a `RangeError` that names the option.

The result has `date`, `imsak`, `suhoorEnd`, `fajr`, `sunrise`, `dhuhr`, `asr`, `sunset`, `maghrib` and `isha`.

### High latitudes

In summer, far from the equator, the sky may never get dark enough for a method's Fajr or Isha angle. Scholars differ
on what to do, so the library does not choose silently: the time is `null` unless you pass `highLatitude`.
`kazakhstan`, `tatarstan` and `wifaq-ul-ulama` apply their own authority's rule by default. The two methods built on the
Moonsighting Committee's seasonal curves (`moonsighting-committee`, `grande-mosquee-paris`) carry their own rule and
ignore the option.

Where the sun does not rise or set at all, every time is `null`. So is a time that would fall out of order on the shortest
days and nights near the polar circles.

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

The exported `methods` object gives each version's dates, document, issuer and confidence.

**What confidence means.** Many authorities publish timetables but not the rule behind them. For those, the margins, and
sometimes the angles, were worked out from the published times. It is our own judgement: `high` where the rule
and the published times agree well, `medium` where the sample is small or a detail is unexplained, `low` where we found
only secondary sources or could not confirm the rule.
`mwl` and `karachi` are widely used conventions for which we found no document from the body they are named after.

## Accuracy

Against a high-precision ephemeris from 2000 to 2060, solar noon is within 4 seconds and the sun's declination within
0.004 degrees. What decides the last minute is
each authority's margins and rounding, and there you choose:

| `match` | Same minute as published | Within one minute | Prayer shown early | Largest difference |
|---|---|---|---|---|
| `'cautious'` (default) | 45% | 93% | never | 6 minutes |
| `'closest'` | 89% | 98% | 5%, mostly by one minute | 4 minutes |

Measured on 8,272 times of the five prayers and sunrise published by 32 of the authorities. The margins of `'closest'`
were fitted to these same times. On dates left out of the fit it still gave the exact minute 84% of the time, and on
places left out 77%.

`isna`, `karachi`, `muhammadiyah`, `mwl` and `uoif` publish no timetable we could compare, so `match` changes nothing
for them. The timetables belong to their publishers and are not included here.

**Follow your local mosque or authority where its times differ.**

## Develop

```sh
npm install
npm test
```

The tests compare the engine with a second implementation of the same rules on 528 cases covering every method version.
To report a wrong time, open an issue with the place, date, method and the published time you expected.

## Versions

Releases are `0.1.x`: only the last number changes, for fixes, new methods and updated rules.

## Licence

MIT. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
