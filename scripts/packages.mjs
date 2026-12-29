// Writes the PyPI, pub.dev, Packagist and Swift packages from drop-in/, ready to publish. Run `npm run drop-in` first.
// php/ and swift/ go to repositories of their own, because Swift's package manager cannot read this one (SHA-256 git objects).
// Usage: node scripts/packages.mjs <new folder outside this repository>   (pub leaves out what git ignores)
import { cpSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join, relative, resolve } from 'node:path';

const out = process.argv[2];
if (!out || !relative(process.cwd(), resolve(out)).startsWith('..'))
	throw new Error('usage: node scripts/packages.mjs <new folder outside this repository>');
const { version, homepage, keywords } = JSON.parse(readFileSync('package.json', 'utf8'));
const NAME = 'qurangallery_prayer_times';
const REPO = 'https://github.com/QuranGallery/prayer-times';

/** The one-file version with each text replaced; every one must be there, so a reworded header cannot slip through. */
function adapted(file, replacements) {
	let text = readFileSync(`drop-in/${file}`, 'utf8');
	if (!text.includes(`prayer times ${version} in one file`)) throw new Error(`${file} is not at ${version}: npm run drop-in`);
	for (const [from, to] of replacements) {
		if (!text.includes(from)) throw new Error(`${file}: "${from}" not found`);
		text = text.replaceAll(from, to);
	}
	return text;
}

const python = adapted('prayer_times.py', [
	[' in one file. Python 3.9 or later, no dependencies.', '. Python 3.9 or later.'],
	['Copy this file into your project:', 'Use:'],
	['from prayer_times import', `from ${NAME} import`],
	['python3 prayer_times.py', `python3 -m ${NAME}`]
]);
const dart = adapted('prayer_times.dart', [
	[' in one file. Dart', '. Dart'],
	['Copy this file into your project. Results', 'Results'],
	["import 'prayer_times.dart'", `import 'package:${NAME}/${NAME}.dart'`]
]);
mkdirSync(out); // refuses a folder that exists: pub would publish whatever an earlier run left there

function write(folder, files) {
	for (const [path, text] of Object.entries(files)) {
		mkdirSync(join(out, folder, path, '..'), { recursive: true });
		writeFileSync(join(out, folder, path), text);
	}
	for (const file of ['LICENSE', 'NOTICE']) cpSync(file, join(out, folder, file));
}

const about = (language) => `Islamic prayer times (salah, namaz, adhan) for ${language}: offline, no API, 37 calculation methods by country.`;
const rest = `## More

The [methods, options and accuracy](${REPO}#readme) are the same as in the JavaScript library, and so are the times, to the minute.
The times are calculated; they are not an authority's published timetable. Follow your mosque where it differs.

MIT License. The calculation is explained in [SPEC.md](${REPO}/blob/main/spec/SPEC.md).
`;

const generated = `This repository is generated from [prayer-times](${REPO}). Report problems and send changes there.

`;

const pythonExample = `from ${NAME} import prayer_times

t = prayer_times(lat=21.4225, lng=39.8262, time_zone='Asia/Riyadh', method='umm-al-qura')
print(t.fajr.strftime('%H:%M'))  # a datetime in the place's own zone, or None where the method gives no such time
`;
write('python', {
	[`src/${NAME}/__init__.py`]: python,
	[`src/${NAME}/__main__.py`]: `from runpy import run_module\n\nrun_module('${NAME}.__init__', run_name='__main__')\n`,
	[`src/${NAME}/py.typed`]: '',
	'pyproject.toml': `[build-system]
requires = ["hatchling>=1.27"]
build-backend = "hatchling.build"

[project]
name = "qurangallery-prayer-times"
version = "${version}"
description = "${about('Python')}"
readme = "README.md"
requires-python = ">=3.9"
license = "MIT"
license-files = ["LICENSE", "NOTICE"]
authors = [{ name = "Quran Gallery", email = "support@qurangallery.com" }]
keywords = ${JSON.stringify(keywords.filter((k) => !['typescript', 'web-component', 'widget'].includes(k)))}
classifiers = ["Programming Language :: Python :: 3", "Operating System :: OS Independent", "Typing :: Typed"]
dependencies = ["tzdata; sys_platform == 'win32'"]

[project.urls]
Homepage = "${homepage}"
Repository = "${REPO}"
Issues = "${REPO}/issues"

[tool.hatch.build.targets.wheel]
packages = ["src/${NAME}"]
`,
	'README.md': `# Prayer times for Python

${about('Python')}

\`\`\`sh
pip install qurangallery-prayer-times
\`\`\`

\`\`\`python
${pythonExample}\`\`\`

Python 3.9 or later. The options are written in snake_case: \`time_zone\`, \`high_latitude\`. On the command line: \`python3 -m ${NAME} 21.4225 39.8262 Asia/Riyadh umm-al-qura\`

${rest}`
});

const dartExample = `import 'package:${NAME}/${NAME}.dart';

void main() {
  final zone = PlaceZone.offset('+03:00');
  final times = prayerTimes(
    PrayerOptions(
      lat: 21.4225,
      lng: 39.8262,
      timeZone: zone,
      method: 'umm-al-qura',
    ),
  );
  final fajr = times.fajr; // a UTC instant, or null
  if (fajr != null) {
    final local = zone.inZone(fajr); // the place's wall clock
    print('\${local.hour}:\${local.minute.toString().padLeft(2, '0')}');
  }
}
`;
write('dart', {
	[`lib/${NAME}.dart`]: dart,
	'example/main.dart': dartExample,
	'pubspec.yaml': `name: ${NAME}
description: "${about('Flutter and Dart')}"
version: ${version}
homepage: ${homepage}
repository: ${REPO}
issue_tracker: ${REPO}/issues
topics: [prayer-times, salah, adhan, qibla, islam]
environment:
  sdk: ^3.0.0
`,
	'CHANGELOG.md': `## ${version}\n\nWhat changed: ${REPO}/releases\n`,
	'README.md': `# Prayer times for Flutter and Dart

${about('Flutter and Dart')}

\`\`\`sh
dart pub add ${NAME}
\`\`\`

\`\`\`dart
${dartExample}\`\`\`

Dart 3.0 or later, on every platform. Dart has no time zone names of its own, so \`PlaceZone\` takes a fixed offset, the device's
zone, or your own function, for example with \`package:timezone\`.

${rest}`
});

const php = adapted('PrayerTimes.php', [
	[' in one file. PHP 7.4 or later, no dependencies beyond the always-enabled extensions and json.', '. PHP 7.4 or later.'],
	['Copy this file into your project and load it with require_once:', 'Use:'],
	[" *     require_once __DIR__ . '/PrayerTimes.php';\n *\n", '']
]);
const phpExample = `use QuranGallery\\PrayerTimes;

$t = PrayerTimes::times([
    'lat' => 21.4225, 'lng' => 39.8262, 'timeZone' => 'Asia/Riyadh', 'method' => 'umm-al-qura',
]);
// A DateTimeImmutable in the place's own zone, or null where the method gives no such time.
echo $t['fajr'] === null ? '-' : $t['fajr']->format('H:i');
`;
write('php', {
	'src/PrayerTimes.php': php,
	'composer.json': JSON.stringify({
		name: 'qurangallery/prayer-times',
		description: about('PHP'),
		type: 'library',
		keywords: ['prayer-times', 'salah', 'salat', 'namaz', 'adhan', 'azan', 'qibla', 'ramadan', 'islam', 'laravel', 'wordpress'],
		homepage,
		license: 'MIT',
		authors: [{ name: 'Quran Gallery', email: 'support@qurangallery.com' }],
		support: { issues: `${REPO}/issues`, docs: `${REPO}#readme` },
		require: { php: '>=7.4', 'ext-json': '*' },
		autoload: { 'psr-4': { 'QuranGallery\\': 'src/' } }
	}, null, 4) + '\n',
	'README.md': `# Prayer times for PHP

${about('PHP')}

\`\`\`sh
composer require qurangallery/prayer-times
\`\`\`

\`\`\`php
${phpExample}\`\`\`

PHP 7.4 or later, with Laravel or WordPress too.

${generated}${rest}`
});

const swift = adapted('PrayerTimes.swift', [
	[' in one file. Swift 5.9 or later, Foundation only.', '. Swift 5.9 or later, Foundation only.'],
	['// Copy this file into your project:\n//\n//     import Foundation\n', '// Use:\n//\n//     import Foundation\n//     import QuranGalleryPrayerTimes\n']
]);
write('swift', {
	'Sources/QuranGalleryPrayerTimes/PrayerTimes.swift': swift,
	'Package.swift': `// swift-tools-version:5.9
import PackageDescription

let package = Package(
  name: "prayer-times-swift",
  products: [.library(name: "QuranGalleryPrayerTimes", targets: ["QuranGalleryPrayerTimes"])],
  targets: [.target(name: "QuranGalleryPrayerTimes")]
)
`,
	'.gitignore': '.build/\n.swiftpm/\nDerivedData/\n',
	'README.md': `# Prayer times for Swift

${about('iOS, macOS and Swift')}

In Xcode: File > Add Package Dependencies, then \`${REPO}-swift\`. In \`Package.swift\`:

\`\`\`swift
dependencies: [.package(url: "${REPO}-swift", from: "${version}")],
targets: [.target(name: "App", dependencies: [.product(name: "QuranGalleryPrayerTimes", package: "prayer-times-swift")])]
\`\`\`

\`\`\`swift
import Foundation
import QuranGalleryPrayerTimes

let zone = try TimeZone.prayerZone("Asia/Riyadh")
let options = PrayerOptions(lat: 21.4225, lng: 39.8262, timeZone: zone, method: "umm-al-qura")
let today = try PrayerCalculator.prayerTimes(options)
today.fajr // a Date, or nil where the method gives no such time
\`\`\`

Swift 5.9 or later.

${generated}${rest}`
});
