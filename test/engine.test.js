// The engine against our reference implementation in another language: 528 cases over every method version. All
// expected values are our own computations; no authority's timetable is included.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { NO_SUNRISE, compute, utcOffset } from '../dist/engine.js';
import { METHODS } from '../dist/rules.js';

const cases = JSON.parse(readFileSync(new URL('./grid.json', import.meta.url), 'utf8'));

test('matches the reference implementation within a thousandth of a second', () => {
	const seen = new Set();
	for (const c of cases) {
		const run = () => {
			const [id, index] = c.method;
			seen.add(`${id}:${index}`);
			return compute(METHODS[id][index], Date.parse(c.date) / 864e5, c.lat, c.lng, {
				...c,
				offset: c.utcOffset
			});
		};
		const where = JSON.stringify([c.method, c.date, c.lat, c.lng]);
		if (!c.expected) {
			// The reference refuses the whole day where the sun never reaches the Maghrib angle; the engine drops Maghrib.
			try {
				assert.equal(run().maghrib, undefined, where);
			} catch (e) {
				if (e.message !== NO_SUNRISE && !/cannot be combined/.test(e.message)) throw e;
			}
			continue;
		}
		const actual = run();
		assert.deepEqual(Object.keys(actual).sort(), Object.keys(c.expected).sort(), where);
		for (const [name, minutes] of Object.entries(c.expected))
			assert.ok(Math.abs(actual[name] - minutes) < 1e-3 / 60, `${where} ${name}`);
	}
	assert.equal(seen.size, Object.values(METHODS).flat().length);
});

test('clock changes are found on their own day, in whatever order days are asked for', () => {
	const day = (date) => Date.parse(date) / 864e5;
	const changes = [
		['Europe/London', '2026-03-28', 0, '2026-03-29', 1],
		['Europe/London', '2026-10-24', 1, '2026-10-25', 0],
		['Africa/Casablanca', '2026-02-14', 1, '2026-02-15', 0],
		['Pacific/Apia', '2011-12-29', -10, '2011-12-31', 14]
	];
	for (const [zone, before, was, after, is] of [...changes, ...changes].reverse()) {
		assert.equal(utcOffset(day(after), zone), is, `${zone} ${after}`);
		assert.equal(utcOffset(day(before), zone), was, `${zone} ${before}`);
	}
});
