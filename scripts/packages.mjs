// Writes the PyPI, pub.dev and Maven Central packages from drop-in/, ready to build and publish. Run `npm run drop-in` first.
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
const kotlin = adapted('PrayerTimes.kt', [
	[' in one file. Kotlin', '. Kotlin'],
	['Copy this file into your project, package com.qurangallery.prayertimes:', 'Use:']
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
// A file of its own, because pub.dev looks for it in the repository. Before publishing, run in dart/:
// dart pub get && dart format . && dart fix --apply && dart format . && dart pub publish
const pubspec = readFileSync('scripts/pubspec.yaml', 'utf8');
write('dart', {
	'analysis_options.yaml': 'linter:\n  rules: [curly_braces_in_flow_control_structures]\n', // what pub.dev checks; `dart fix` needs it named
	[`lib/${NAME}.dart`]: dart,
	'example/main.dart': dartExample,
	'pubspec.yaml': pubspec,
	'CHANGELOG.md': `## ${pubspec.match(/^version: (.+)$/m)[1]}\n\nWhat changed: ${REPO}/releases\n`,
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

const plugin = (group, name, version, rest) => `      <plugin>
        <groupId>${group}</groupId>
        <artifactId>${name}</artifactId>
        <version>${version}</version>
${rest}
      </plugin>`;
write('kotlin', {
	'src/main/kotlin/com/qurangallery/prayertimes/PrayerTimes.kt': kotlin,
	'README.md': `# Prayer times for Kotlin

${about('Android, Kotlin and the JVM')}

\`\`\`kotlin
implementation("com.qurangallery:prayer-times:${version}")
\`\`\`

\`\`\`kotlin
import com.qurangallery.prayertimes.*

val times = PrayerCalculator.prayerTimes(
    PrayerOptions(lat = 21.4225, lng = 39.8262, timeZone = "Asia/Riyadh", method = "umm-al-qura"),
)
times.fajr // a java.util.Date, or null where the method gives no such time
\`\`\`

Kotlin 1.9 or later, JVM 8 or later, Android.

${rest}`,
	// Kotlin 1.9 code and library, so that projects on 1.9 can use it. Maven Central asks for a javadoc file; it holds the README.
	// In kotlin/, with Java 17: mvn deploy -DaltDeploymentRepository=central::file:bundle && (cd bundle && zip -r ../bundle.zip com -x '*maven-metadata*')
	// signs it (GNUPGHOME and MAVEN_GPG_PASSPHRASE say with which key) and makes the file to upload at central.sonatype.com/publishing.
	'pom.xml': `<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://maven.apache.org/POM/4.0.0 https://maven.apache.org/xsd/maven-4.0.0.xsd">
  <modelVersion>4.0.0</modelVersion>
  <groupId>com.qurangallery</groupId>
  <artifactId>prayer-times</artifactId>
  <version>${version}</version>
  <name>Prayer times</name>
  <description>${about('Android, Kotlin and the JVM')}</description>
  <url>${homepage}</url>
  <licenses><license><name>MIT License</name><url>${REPO}/blob/main/LICENSE</url></license></licenses>
  <developers><developer><name>Quran Gallery</name><email>support@qurangallery.com</email><url>https://qurangallery.com</url></developer></developers>
  <scm><url>${REPO}</url><connection>scm:git:${REPO}.git</connection><developerConnection>scm:git:ssh://git@github.com/QuranGallery/prayer-times.git</developerConnection><tag>v${version}</tag></scm>
  <issueManagement><url>${REPO}/issues</url></issueManagement>
  <properties><project.build.sourceEncoding>UTF-8</project.build.sourceEncoding></properties>
  <dependencies>
    <dependency><groupId>org.jetbrains.kotlin</groupId><artifactId>kotlin-stdlib</artifactId><version>1.9.25</version></dependency>
  </dependencies>
  <build>
    <sourceDirectory>src/main/kotlin</sourceDirectory>
    <resources><resource><directory>.</directory><includes><include>LICENSE</include><include>NOTICE</include></includes><targetPath>META-INF</targetPath></resource></resources>
    <plugins>
${[
	plugin('org.jetbrains.kotlin', 'kotlin-maven-plugin', '2.0.21', `        <executions><execution><id>compile</id><goals><goal>compile</goal></goals></execution></executions>
        <configuration><moduleName>com.qurangallery.prayer-times</moduleName><jvmTarget>1.8</jvmTarget><languageVersion>1.9</languageVersion><apiVersion>1.9</apiVersion></configuration>`),
	plugin('org.apache.maven.plugins', 'maven-source-plugin', '3.3.1', '        <executions><execution><goals><goal>jar-no-fork</goal></goals></execution></executions>'),
	plugin('org.apache.maven.plugins', 'maven-jar-plugin', '3.4.2', `        <configuration><archive><manifestEntries><Automatic-Module-Name>com.qurangallery.prayertimes</Automatic-Module-Name></manifestEntries></archive></configuration>
        <executions><execution><id>javadoc</id><phase>package</phase><goals><goal>jar</goal></goals><configuration><classifier>javadoc</classifier><classesDirectory>.</classesDirectory><includes><include>README.md</include></includes></configuration></execution></executions>`),
	plugin('org.apache.maven.plugins', 'maven-gpg-plugin', '3.2.7', '        <executions><execution><phase>verify</phase><goals><goal>sign</goal></goals></execution></executions>')
].join('\n')}
    </plugins>
  </build>
</project>
`
});
