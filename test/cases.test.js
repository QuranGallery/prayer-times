// spec/cases.json is what every other language is checked against, so it must say what this engine says today.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { prayerTimes } from '../dist/index.js';

test('drop-in/ and spec/ are up to date with src/ (else: npm run drop-in)', () => {
	const { times } = JSON.parse(readFileSync(new URL('../spec/cases.json', import.meta.url), 'utf8'));
	for (const [options, expected] of times) {
		const t = prayerTimes(options);
		for (const [name, minutes] of Object.entries(expected)) {
			const now = t[name] && (+t[name] - Date.parse(t.date)) / 6e4;
			assert.ok(now === minutes || Math.abs(now - minutes) < 1e-4, `${JSON.stringify(options)} ${name}`);
		}
	}
});
