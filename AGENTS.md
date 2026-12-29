# For AI agents

**Using this library in a project?** Read [`skills/prayer-times/SKILL.md`](skills/prayer-times/SKILL.md) and stop here.

## Working on this repository

- `src/` is the only place where calculations are written. `src/rules.ts`, `src/sources.ts` and `src/closest.ts` are generated.
  `src/packed.ts` is their short form, which the build writes from them and ships.
- What only `match: 'closest'` needs stands behind the constant `FITTED`. The light build (`scripts/light.mjs`) turns it off.
- `drop-in/` holds one complete file per language. The JavaScript files are built. The others are edited by hand, except
  between `BEGIN DATA` and `END DATA`.
- `scripts/packages.mjs` writes the PyPI, pub.dev and Maven Central packages from `drop-in/` into a folder
  outside the repository. Nothing in them is edited by hand. `scripts/pubspec.yaml` describes the Dart package; the build sets its
  version. Push it before publishing, because pub.dev reads it from GitHub.
- `composer.json` and `Package.swift` publish `drop-in/PrayerTimes.php` and `drop-in/PrayerTimes.swift` from this repository: the
  pushed tag `vX.Y.Z` is the release. Keep the repository in git's SHA-1 format; Swift's package manager cannot read SHA-256.
- `cdn.qurangallerystatic.com/prayer-times/` serves the browser files of each release from v0.1.4. It is a repository of its own,
  `../qurangallerystatic/cfp-cdn`: after pushing a tag, build, commit and deploy there.
- `spec/data.json` and `spec/cases.json` are generated. `spec/SPEC.md` explains the calculation.

- `grounding/claims.json` ties each rule to the books, and `grounding/cases.json` lists the situations the books describe.
  `npm run grounding` writes `grounding/README.md`, `grounding/CASES.md` and `grounding/METHODS.md` from them and from the methods'
  settings, so run it after `npm run drop-in`. A new
  setting, angle or high-latitude rule needs an entry. Quote only a page you have read; if there is no book, say `none`.

`README.ar.md` is the Arabic README. It covers `README.md` and the main parts of `drop-in/README.md`: change it together with
them. The tests compare options, methods, links and numbers with `README.md`, not the wording.

The figures of "Compared with adhan" come from `scripts/compare-adhan.mjs`, and those for
weeks left out from `scripts/fit-closest.mjs`. Compare only what was measured, and name the version.

After any change in `src/`:

```sh
npm test                # the engine
npm run test:drop-in    # rebuild everything, then check every language against the engine
```

A change of numbers needs only the rebuild. A change of the calculation itself makes other languages fail their cases: correct
`drop-in/prayer_times.py` first, then the rest, then `spec/SPEC.md`. Never loosen a tolerance, skip a case or edit an expected value.

Never add an authority's published timetable to the repository. Never present a time or a source as official when it is not.
