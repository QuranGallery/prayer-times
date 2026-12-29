# Prayer times in one file: website, JavaScript, Python, PHP, Flutter, Swift, Kotlin

Copy **one file** into your project. Each works on its own: no package to install, no server, no key, no internet.

| You are building | Take |
|---|---|
| A website: WordPress, Shopify, plain HTML | [`prayer-times-element-light.js`](prayer-times-element-light.js) |
| JavaScript with `import` (and types: [`prayer-times-light.d.mts`](prayer-times-light.d.mts)) | [`prayer-times-light.mjs`](prayer-times-light.mjs) |
| JavaScript with a script tag, or `require` in a project without `"type": "module"` | [`prayer-times-light.js`](prayer-times-light.js) |
| Python 3.9+ | [`prayer_times.py`](prayer_times.py), or `pip install qurangallery-prayer-times` |
| PHP 7.4+, Laravel, WordPress plugins | [`PrayerTimes.php`](PrayerTimes.php), or `composer require qurangallery/prayer-times` |
| Flutter and Dart 3 | [`prayer_times.dart`](prayer_times.dart), or `dart pub add qurangallery_prayer_times` |
| iOS, macOS, Swift 5.9+ | [`PrayerTimes.swift`](PrayerTimes.swift), or the Swift package `https://github.com/QuranGallery/prayer-times` |
| Android and the JVM, Kotlin 1.9+ | [`PrayerTimes.kt`](PrayerTimes.kt), or `implementation("com.qurangallery:prayer-times:0.1.4")` |
| Something else | Give [`../spec/SPEC.md`](../spec/SPEC.md) to your AI assistant |

The light files are about 60% of the size of the full ones and lack only [`match: 'closest'`](../README.md#accuracy). If you use that,
take [`prayer-times-element.js`](prayer-times-element.js), [`prayer-times.mjs`](prayer-times.mjs) with
[`prayer-times.d.mts`](prayer-times.d.mts), or [`prayer-times.js`](prayer-times.js).

All of them give the same times to the minute: each is checked against the same [cases](../spec/cases.json). How to use a file is
written at its top. The options are the same everywhere and are explained in the [main README](../README.md#options).

Two choices are always yours, and no file makes them silently: the **method** (which authority to follow) and the **time zone**
of the place. A zone is a name such as `Asia/Riyadh`, or an offset such as `+03:00` (in JavaScript, offsets need Node.js 22 or a
browser from 2024). Dart has no zone names of its own; its file shows what to use. A device that has not been updated for
years does not know names added since, and the file refuses them there: Android 8 knows `Europe/Kiev` but not `Europe/Kyiv`.

<a id="on-a-web-page"></a>

## Prayer times widget for a website or WordPress

Paste this where the times should appear:

```html
<script src="https://cdn.qurangallerystatic.com/prayer-times/0.1/prayer-times-element-light.js" async></script>
<prayer-times place="Makkah" lat="21.4225" lng="39.8262" time-zone="Asia/Riyadh" method="umm-al-qura"></prayer-times>
```

To serve the file yourself, put `prayer-times-element-light.js` on your site and write its address in `src`.

In WordPress, use a "Custom HTML" block. The timetable takes the font and colours of your page, turns from a list into a row where
there is room, and moves to the next prayer by itself.

| Attribute | Meaning |
|---|---|
| `lat`, `lng`, `time-zone`, `method` | Required |
| `locate` | Instead of `lat`, `lng` and `time-zone`: shows a button that asks for the visitor's location. It stays on their device |
| `place` | A heading |
| `lang` | Default: the page's language. Prayer names are built in for `en ar ur tr id ms fr` |
| `labels` | Your own names: `'{"asr": "Asr (first)"}'` |
| `clock` | `12` or `24`; default: as the language does |
| `asr`, `match`, `high-latitude`, `elevation` | As in the library (`match="closest"` needs the full file); `height`, `ishaRoom` and the parts of the night and the day are only in the code files |
| `adjustments` | Minutes to add: `'{"dhuhr": 2}'` |

Style it from your own CSS: `prayer-times { --prayer-times-accent: #0a7d4f }`, or by part:
`prayer-times::part(row)`, and likewise `current`, `header`, `place`, `date`, `next`, `list`, `button`.
It needs a browser from August 2022 or later; before mid-2023 some show the plain list with stronger lines. It works under a strict
Content-Security-Policy; Safari before 16.4 needs `style-src 'unsafe-inline'` for its look.

## Updates

Authorities change their rules, so take the new file from time to time. Every file states its version at the top.

- **Copied file:** replace it. Your code does not change. The files of each release are on the
  [releases page](https://github.com/QuranGallery/prayer-times/releases).
- **From the CDN:** `https://cdn.qurangallerystatic.com/prayer-times/0.1/` follows the 0.1 releases by itself, within about a day.
  `/prayer-times/0.1.4/` never changes. It has the six `.js` and `.mjs` files above, and
  [`index.json`](https://cdn.qurangallerystatic.com/index.json) lists them with their hashes. This trusts a server that is not yours. To load only
  the exact file you checked, give its version and hash (`crossorigin` is required with `integrity`), or copy the file:

  ```html
  <script src="https://cdn.qurangallerystatic.com/prayer-times/0.1.4/prayer-times-element-light.js" integrity="sha384-wgLvdMhU9Uv46UoMKgkOfJMZ9myrceFrxhkZFQwdIDgDzu2jnoiKJMjpqhVyE3ur" crossorigin="anonymous" async></script>
  ```
