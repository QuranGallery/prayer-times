import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { HIGH_LATITUDE_RULES } from '../dist/rules.js';
import { EXAMPLES } from '../grounding/examples.mjs';
import { render, renderCases, renderMethods, RESULTS, VERDICTS, angles } from '../scripts/grounding.mjs';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const { sources, claims } = JSON.parse(read('grounding/claims.json'));
const { topics, read: pagesRead } = JSON.parse(read('grounding/cases.json'));
const cases = topics.flatMap((t) => t.cases);

test("the engine gives the results printed in the books' worked examples", () => {
	for (const { book, what, printed, engine, corrected = printed, within } of EXAMPLES)
		assert.ok(Math.abs(engine - corrected) <= within, `${book}, ${what}: printed ${printed}, engine ${engine}`);
});

test('every rule and setting of the engine has an entry, even if only to say that no book was found', () => {
	const code = read('src/engine.ts') + read('src/index.ts');
	const settings = ['MethodParameters', 'Tuning', 'HighLatitudeStep', 'ComputeOptions', 'PrayerTimesOptions'].flatMap((name) => {
		const body = code.match(new RegExp(`export interface ${name} .*?\\{\\n(.*?)\\n\\}`, 's'))[1];
		return [...body.matchAll(/^\t(\w+)\??:/gm)].map((m) => m[1]);
	});
	assert.ok(settings.length > 45);
	const covered = new Set(claims.flatMap((c) => c.covers));
	const missing = [...settings, ...Object.keys(HIGH_LATITUDE_RULES), ...Object.values(HIGH_LATITUDE_RULES).flat().map((step) => step.kind), 'qibla'].filter((name) => !covered.has(name));
	assert.deepEqual(missing, []);
});

test('every angle in use is listed once, with a book or without', () => {
	const code = ['rules', 'closest', 'index'].map((name) => read(`src/${name}.ts`)).join('\n');
	for (const [name, setting] of [['fajr', 'fajrAngle'], ['isha', 'ishaAngle'], ['maghrib', 'maghribAngle'], ['horizon', 'sunriseAltitude']]) {
		const used = [...code.matchAll(new RegExp(`\\b${setting}"?: (-?[\\d.]+)`, 'g'))].map((m) => +m[1]);
		assert.ok(used.length, name);
		const listed = claims.flatMap((c) => [...(c.angles?.[name] ?? []), ...(c.angles_without_book?.[name] ?? [])]);
		assert.equal(new Set(listed).size, listed.length, name);
		assert.deepEqual([...new Set(used)].filter((a) => !listed.includes(a)), [], name);
	}
});

test('a claim of support has a quote, and every quote has a source and a place', () => {
	for (const { id, verdict, quotes } of claims) {
		assert.ok(VERDICTS[verdict], id);
		assert.equal(quotes.length > 0, verdict !== 'none', id);
		for (const q of quotes) {
			const source = sources[q.source];
			assert.ok(source && q.text && q.at, id);
			assert.ok(source.shamela ? q.page : source.archive ? q.leaf : q.readFromScan, `${id}: ${q.source}`);
		}
	}
});

test('every case says what the books and the engine do, with quotes whose source and page are known', () => {
	for (const { id, result, books, engine, quotes } of cases) {
		assert.ok(RESULTS[result] && books && engine && quotes.length, id);
		for (const q of quotes) assert.ok(sources[q.source]?.shamela && q.page && q.at && q.text && q.means, `${id}: ${q.source}`);
	}
	const ids = [...claims, ...cases].map((c) => c.id);
	assert.deepEqual(ids.filter((id, i) => ids.indexOf(id) !== i), []);
	for (const r of pagesRead) assert.ok(sources[r.source] && r.what, r.source);
});

test('the grounding pages are up to date (npm run grounding), and links to them lead somewhere', () => {
	assert.equal(read('grounding/README.md'), render(EXAMPLES));
	assert.equal(read('grounding/CASES.md'), renderCases());
	assert.equal(read('grounding/METHODS.md'), renderMethods());
	const anchors = (path) => [...read(path).matchAll(/<a id="([^"]+)">/g)].map((m) => m[1]);
	const targets = { 'README.md': anchors('grounding/README.md'), 'CASES.md': anchors('grounding/CASES.md') };
	for (const page of ['README.md', 'README.ar.md', 'grounding/README.md', 'grounding/CASES.md'])
		for (const [, file, id] of read(page).matchAll(/\]\((?:grounding\/)?(README\.md|CASES\.md)?#([\w-]+)\)/g)) {
			if (page.startsWith('README') && !file) continue;
			assert.ok(targets[file ?? page.split('/')[1]].includes(id), `${page}: ${file ?? ''}#${id}`);
		}
});

test('the Arabic README has the options, methods, figures and links of the English one', () => {
	const [english, arabic] = [read('README.md'), read('README.ar.md')];
	const prose = (page) => page.replace(/```.*?```/gs, '');
	const all = (page, pattern) => [...prose(page).matchAll(pattern)].map((m) => m[1]);
	const missing = (pattern) => all(english, pattern).filter((x) => !arabic.includes(x));
	assert.deepEqual(missing(/`([^`\n]+)`/g), []);
	assert.deepEqual(missing(/\]\(((?!#|README)[^)]+)\)/g), []);
	// The Arabic page also covers drop-in/README.md, so it may have more numbers and tables, but never fewer.
	const number = /(\d+(?:[.,]\d+)*%?)/g;
	const left = all(arabic, number);
	assert.deepEqual(all(english, number).filter((n) => !left.includes(n) || !left.splice(left.indexOf(n), 1)), []);
	assert.deepEqual(left.filter((n) => n.endsWith('%')), []);
	const table = (page, from, to) => [...page.slice(page.indexOf(from), page.indexOf(to)).matchAll(/^\| (.*?) \|/gm)].flatMap((m) => [...m[1].matchAll(/`([^`]+)`/g)].map((c) => c[1]));
	assert.deepEqual(table(arabic, '### الخيارات', '### العروض العالية'), table(english, '### Options', '### High latitudes'));
	assert.deepEqual(table(arabic, '\n## طرق حساب', '\n## الدقة'), table(english, '\n## Prayer time calculation methods', '\n## Accuracy'));
	assert.deepEqual(table(arabic, '\n## الدقة', '\n## ما تقوله الكتب'), table(english, '\n## Accuracy', '\n## What the books say'));
	const settings = JSON.parse(read('spec/data.json')).methods;
	const confidence = { high: 'عالية', medium: 'متوسطة', low: 'منخفضة' };
	const rows = [...english.matchAll(/^\| `([\w-]+)` \|.*\| (high|medium|low) \|$/gm)];
	assert.equal(rows.length, Object.keys(settings).length);
	for (const [row, id] of rows) {
		const { fajr, isha } = angles(settings[id].versions.at(-1).cautious);
		assert.ok(row.includes(`| ${fajr} | ${isha} |`), row);
	}
	for (const [, id, level] of rows) assert.match(arabic, new RegExp(`^\\| \`${id}\` \\|.*\\| ${confidence[level]} \\|$`, 'm'));
	assert.ok(arabic.includes(`${cases.length} حالة`));
	for (const [, id] of arabic.matchAll(/\]\(#([\w-]+)\)/g)) assert.ok(arabic.includes(`<a id="${id}">`), id);
	for (const [, path] of arabic.matchAll(/\]\((?!http|#)([^)#]+)/g)) assert.ok(read(path === 'drop-in' ? 'drop-in/README.md' : path), path);
});
