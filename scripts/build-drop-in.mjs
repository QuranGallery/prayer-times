// Builds everything in drop-in/ and the shared data and cases in spec/ from src/. Usage: npm run drop-in
//
// The engine in src/ is the only place where calculations are written. The files for other languages are edited by
// hand except for the region between "BEGIN DATA" and "END DATA", which this script fills.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { makeCases } from './make-cases.mjs';

const root = new URL('..', import.meta.url).pathname;
const pkg = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8'));
/** Each file travels alone, so it carries its own instructions and both licences. */
const banner = (usage) => `/*!
Islamic prayer times ${pkg.version}. Copy this file into your project.

${usage}

Methods, options and accuracy: https://github.com/QuranGallery/prayer-times
MIT License, Copyright (c) 2026 Quran Gallery.
The coefficients of the seasonal Fajr and Isha curves come from adhan-js, MIT License, Copyright (c) 2016 Batoul Apps.
Both licences: permission is granted, free of charge, to any person obtaining a copy of this software to deal in it
without restriction, provided that these copyright notices and this permission notice are included in all copies or
substantial portions of the software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.
*/`;
const calls = (from) => `  ${from}

  const place = { lat: 21.4225, lng: 39.8262, timeZone: 'Asia/Riyadh', method: 'umm-al-qura' };
  const t = prayerTimes(place);   // or { ...place, date: '2026-12-29' }
  t.fajr?.toLocaleTimeString('en', { timeZone: place.timeZone, timeStyle: 'short' });   // null where there is no such time
  prayerAt(place);                // { current, next, nextAt } now
  nightParts(place);              // { firstThird, midnight, lastThird, lastSixth } of the coming night
  dayParts(place);                // { quarter, middle } of the day from Fajr to sunset
  qibla(place.lat, place.lng);    // degrees from true north
  Object.keys(methods);           // every method id; methods[id] has its name and country`;

// --- JavaScript ---------------------------------------------------------------------------------------------------

const common = { absWorkingDir: root, bundle: true, minify: true, target: 'es2020', charset: 'ascii', legalComments: 'none' };
await build({ ...common, entryPoints: ['src/index.ts'], format: 'esm', outfile: 'drop-in/prayer-times.mjs', banner: { js: banner(calls("import { prayerTimes, prayerAt, nightParts, dayParts, qibla, methods } from './prayer-times.mjs';")) } });
await build({
	...common,
	entryPoints: ['src/index.ts'],
	format: 'iife',
	globalName: 'PrayerTimes',
	banner: { js: banner(calls("const { prayerTimes, prayerAt, nightParts, dayParts, qibla, methods } = PrayerTimes;   // or: = require('./prayer-times.js')")) },
	footer: { js: 'if(typeof module==="object"&&module.exports)module.exports=PrayerTimes;' },
	outfile: 'drop-in/prayer-times.js'
});
await build({ ...common, entryPoints: ['src/element.ts'], format: 'iife', outfile: 'drop-in/prayer-times-element.js', banner: { js: banner(`  Load it on the page with a script tag (src="/prayer-times-element.js" async), or paste it into one. Then write:

  <prayer-times place="Makkah" lat="21.4225" lng="39.8262" time-zone="Asia/Riyadh" method="umm-al-qura"></prayer-times>

  Other attributes: locate, lang, labels, clock, asr, match, high-latitude, elevation, adjustments.
  Accent colour, from your CSS: prayer-times { --prayer-times-accent: #0a7d4f }`) } });

// The files may also be pasted into a page, where these would end the script.
for (const file of ['prayer-times.js', 'prayer-times.mjs', 'prayer-times-element.js'])
	if (/<\/script|<!--/i.test(readFileSync(join(root, 'drop-in', file), 'utf8'))) throw new Error(`${file} cannot be pasted into a page`);

// --- Data for the other languages ---------------------------------------------------------------------------------

// The engine's own functions resolve each version, so the merging rules are written once. They are private to
// src/index.ts, hence the added export.
const PRIVATE = 'versionOn, roundingOf, stepsFor, ruleMargins, OWN_RULE, TOWN_RADIUS_KM, WIDER';
const inner = join(tmpdir(), `prayer-times-${process.pid}.mjs`);
await build({
	absWorkingDir: root,
	stdin: {
		contents: `${readFileSync(join(root, 'src/index.ts'), 'utf8')}
			export { ${PRIVATE} }; export { METHODS } from './rules.js'; export { HIGH_LATITUDE_RULES } from './rules.js';
			export { CLOSEST } from './closest.js'; export { RAMADAN_STARTS, RAMADAN_LENGTHS } from './ramadan.js';`,
		resolveDir: join(root, 'src'),
		loader: 'ts'
	},
	bundle: true,
	format: 'esm',
	outfile: inner
});
const engine = await import(pathToFileURL(inner));

const NAMES = ['imsak', 'fajr', 'sunrise', 'dhuhr', 'asr', 'sunset', 'maghrib', 'isha'];
/** No town is near here. */
const NOWHERE = { lat: -60, lng: -140 };
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

function resolve(id, match, date, place) {
	const options = { ...place, method: id, match, timeZone: 'UTC' };
	const { version } = engine.versionOn(options, id, date);
	const { from: _from, until: _until, nightRule: _night, ...settings } = version;
	const roundings = {};
	for (const name of NAMES) {
		const rule = engine.roundingOf(version, name) ?? 'nearest';
		if (rule !== (settings.rounding ?? 'nearest')) roundings[name] = rule;
	}
	const ruleMargins = engine.ruleMargins({ ...options, highLatitude: 'a rule the caller chose' }, version);
	return { ...settings, roundings, steps: engine.stepsFor(options, version), ...(ruleMargins && { ruleMargins }) };
}

function variant(id, index, match) {
	const version = engine.METHODS[id][index];
	const last = index === engine.METHODS[id].length - 1;
	const date = version.from ?? '1900-01-01';
	const general = resolve(id, match, date, NOWHERE);
	const known = match === 'closest' ? engine.CLOSEST[id]?.[index]?.towns : last && !version.until ? engine.WIDER[id]?.towns : undefined;
	const towns = (known ?? []).map(({ lat, lng }) => {
		const own = resolve(id, match, date, { lat, lng });
		for (const key of Object.keys(general)) if (!(key in own)) throw new Error(`${id}: a town drops ${key}`);
		return { lat, lng, ...Object.fromEntries(Object.entries(own).filter(([k, v]) => !same(v, general[k]))) };
	});
	const { town } = towns.length ? engine.versionOn({ ...towns[0], match }, id, date) : {};
	return { ...general, ...(towns.length && { towns }), ...(town && { atTown: true }) };
}

const methods = {};
for (const id of Object.keys(engine.METHODS)) {
	methods[id] = {
		name: engine.methods[id].name,
		country: engine.methods[id].country,
		...(engine.OWN_RULE[id] && { highLatitude: engine.OWN_RULE[id] }),
		versions: engine.METHODS[id].map(({ from, until }, i) => {
			const cautious = variant(id, i, 'cautious');
			const closest = variant(id, i, 'closest');
			return { from, until, cautious, ...(!same(cautious, closest) && { closest }) };
		})
	};
}

/** [first day, number of days] of each Ramadan, days since 1970-01-01. */
const ramadan = engine.RAMADAN_STARTS.map((first, i) => [first, engine.RAMADAN_LENGTHS[i] === '0' ? 30 : 29]);

// A setting the other languages do not know would be passed over in silence, and their times would be wrong.
const KNOWN = {
	settings: `altitudes asrHours asrSafetyMinutes asrShadow atTown dhuhrSafetyMinutes elevationCorrection fajrAngle fajrSafetyMinutes
		ishaAngle ishaMinutes ishaRamadanMinutes ishaSafetyMinutes lat latitudes lng maghribAngle maghribMinutes
		maghribRamadanMinutes maghribSafetyMinutes monthly noonWave north rounding roundings ruleMargins seasonalRule second shafaq steps sunAt sunPosition
		sunriseAltitude sunriseSafetyMinutes towns year`,
	sunAt: 'utc local formula equation',
	second: 'latitude minutes keep',
	north: 'latitude minutes',
	noonWave: 'minutes from to phase all',
	monthly: 'lat lng latitudes minutes',
	ruleMargins: 'fajr isha',
	steps: 'kind fraction anchor minutes night triggerAngle latitude take prayers appliesFrom appliesUntil'
};
const checkKeys = (kind, object) => {
	const known = KNOWN[kind].split(/\s+/);
	for (const key of Object.keys(object))
		if (!known.includes(key))
			throw new Error(`new key '${key}' in ${kind}: add it to every file in drop-in/, to spec/SPEC.md and to KNOWN here`);
};
const checkSettings = (settings) => {
	checkKeys('settings', settings);
	for (const kind of ['sunAt', 'second']) for (const x of Object.values(settings[kind] ?? {})) checkKeys(kind, x);
	for (const kind of ['north', 'noonWave', 'monthly', 'ruleMargins']) if (settings[kind]) checkKeys(kind, settings[kind]);
	for (const step of settings.steps ?? []) checkKeys('steps', step);
	for (const town of settings.towns ?? []) checkSettings(town);
};
for (const { versions } of Object.values(methods))
	for (const { cautious, closest } of versions) [cautious, closest].filter(Boolean).forEach(checkSettings);
for (const steps of Object.values(engine.HIGH_LATITUDE_RULES)) for (const step of steps) checkKeys('steps', step);

const data = {
	version: pkg.version,
	townRadiusKm: engine.TOWN_RADIUS_KM,
	methods,
	highLatitudeRules: engine.HIGH_LATITUDE_RULES,
	ramadan
};
mkdirSync(join(root, 'spec'), { recursive: true });
const json = JSON.stringify(data);
writeFileSync(join(root, 'spec/data.json'), json + '\n');
writeFileSync(join(root, 'spec/cases.json'), makeCases(engine, data));

// --- Types for the single JavaScript file ---------------------------------------------------------------------------

const types = mkdtempSync(join(tmpdir(), 'prayer-times-types-'));
execFileSync(join(root, 'node_modules/.bin/tsc'), ['--emitDeclarationOnly', '--outDir', types], { cwd: root });
const declared = (file) => readFileSync(join(types, file), 'utf8');
const union = (object) => Object.keys(object).map((k) => `'${k}'`).join(' | ');
const taken = (pattern) => {
	const found = pattern.exec(declared('engine.d.ts'));
	if (!found) throw new Error(`engine.d.ts no longer has ${pattern}`);
	return found[0];
};
const declarations = [
	`/** Types for prayer-times.mjs, ${pkg.version}. MIT License, Copyright (c) 2026 Quran Gallery. */`,
	declared('index.d.ts')
		.replace(/^(?:import|export)\b[^;]*\bfrom '[^']+';\n/gm, '')
		.replace('keyof typeof METHODS', union(engine.METHODS))
		.replace('keyof typeof HIGH_LATITUDE_RULES', union(engine.HIGH_LATITUDE_RULES)),
	taken(/export type Rounding = [^;]+;/),
	taken(/\/\*\*(?:(?!\*\/)[\s\S])*\*\/\s*export interface MethodParameters \{[\s\S]*?\n\}/),
	'/** Who issues each method, and the document each version was taken from. */',
	'export declare const methods: Record<MethodId, MethodInfo>;',
	''
].join('\n');
writeFileSync(join(root, 'drop-in/prayer-times.d.mts'), declarations);

// For the shadcn tool, which cannot read registry.json from a repository with SHA-256 commit ids.
const item = JSON.parse(readFileSync(join(root, 'registry.json'), 'utf8')).items[0];
for (const file of item.files) file.content = readFileSync(join(root, file.path), 'utf8');
mkdirSync(join(root, 'registry'), { recursive: true });
writeFileSync(join(root, 'registry/prayer-times.json'), JSON.stringify({ $schema: 'https://ui.shadcn.com/schema/registry-item.json', ...item }) + '\n');

// --- Data regions -------------------------------------------------------------------------------------------------

const ascii = json.replace(/[\u007f-\uffff]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, '0')}`);
/** Lines of at most `size` characters that never end inside an escape. */
const lines = (size) => ascii.match(new RegExp(`(?:\\\\u[0-9a-f]{4}|\\\\.|[^\\\\]){1,${size}}`, 'g'));
if (/['$#]/.test(ascii)) throw new Error('the data has a character some language treats specially');

const LANGUAGES = {
	'prayer_times.py': () => `_DATA = (\n${lines(110).map((l) => `    r'${l}'`).join('\n')}\n)`,
	'PrayerTimes.php': () => `    private const DATA = ''\n${lines(110).map((l) => `        . '${l.replaceAll('\\', '\\\\')}'`).join('\n')};`,
	'prayer_times.dart': () => `const String _data =\n${lines(110).map((l) => `    r'${l}'`).join('\n')};`,
	'PrayerTimes.swift': () => `extension PrayerCalculator { fileprivate static let embeddedData = #"""\n${lines(110).join('\\#\n')}\n"""# }`,
	// A constant in a class file holds at most 65,535 bytes.
	'PrayerTimes.kt': () => `private val DATA = arrayOf(\n${lines(20000).map((l) => `    "${l.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"`).join(',\n')}\n)`
};
for (const [file, region] of Object.entries(LANGUAGES)) {
	const path = join(root, 'drop-in', file);
	if (!existsSync(path)) continue;
	const source = readFileSync(path, 'utf8');
	const parts = /^([\s\S]*BEGIN DATA[^\n]*\n)[\s\S]*?(\n[^\n]*END DATA[\s\S]*)$/.exec(source);
	if (!parts) {
		// The other languages are still filled.
		console.error(`${file} has no BEGIN DATA / END DATA region`);
		process.exitCode = 1;
		continue;
	}
	const head = parts[1].replace(/Islamic prayer times (?:\d\S* )?in one file/, `Islamic prayer times ${pkg.version} in one file`);
	if (!head.includes(`Islamic prayer times ${pkg.version} in one file`)) throw new Error(`${file} does not begin with its version`);
	const filled = head + region() + parts[2];
	if (filled !== source) writeFileSync(path, filled);
}
