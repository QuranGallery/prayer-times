// The engine against an independent implementation of the same rules: 528 cases over every method version,
// computed by us. No authority's timetable is included.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { compute } from '../dist/engine.js';
import { METHODS } from '../dist/rules.js';

const cases = JSON.parse(readFileSync(new URL('./grid.json', import.meta.url), 'utf8'));

test('matches the reference implementation within 1e-6 minutes', () => {
	const seen = new Set();
	for (const c of cases) {
		const run = () => {
			const [id, index] = c.method;
			seen.add(`${id}:${index}`);
			return compute(METHODS[id][index], c.date, c.lat, c.lng, c.timeZone, {
				...c,
				offset: c.utcOffset
			});
		};
		const where = JSON.stringify([c.method, c.date, c.lat, c.lng]);
		if (!c.expected) {
			assert.throws(run, undefined, where);
			continue;
		}
		const actual = run();
		assert.deepEqual(Object.keys(actual).sort(), Object.keys(c.expected).sort(), where);
		for (const [name, minutes] of Object.entries(c.expected))
			assert.ok(Math.abs(actual[name] - minutes) < 1e-6, `${where} ${name}`);
	}
	assert.equal(seen.size, Object.values(METHODS).flat().length);
});
