import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import * as full from '../dist/index.js';
import * as light from '../dist/light.js';
import * as engine from '../dist/engine.js';
import * as lightEngine from '@qurangallery/prayer-times/light/engine';
import { METHODS, HIGH_LATITUDE_RULES } from '../dist/rules.js';
import { CLOSEST } from '../dist/closest.js';
import { closestOf, ruleIds, stepsOf, versionsOf } from '../dist/unpack.js';

test('the packed settings are the readable ones', () => {
	for (const [id, versions] of Object.entries(METHODS)) {
		assert.deepEqual(versionsOf(id), versions);
		assert.deepEqual(closestOf(id), CLOSEST[id]);
	}
	assert.deepEqual(ruleIds(), Object.keys(HIGH_LATITUDE_RULES));
	for (const [id, steps] of Object.entries(HIGH_LATITUDE_RULES)) assert.deepEqual(stepsOf(id), steps);
	assert.equal(versionsOf('toString'), undefined);
});

test("the light build gives the same times, and refuses 'closest'", () => {
	assert.deepEqual(Object.keys(light), Object.keys(full));
	assert.deepEqual(light.methods, full.methods);
	const places = [[21.4225, 39.8262, 'Asia/Riyadh'], [59.9139, 10.7522, 'Europe/Oslo'], [3.139, 101.6869, 'Asia/Kuala_Lumpur'], [-33.92, 18.42, 'Africa/Johannesburg']];
	for (const method of Object.keys(METHODS))
		for (const [lat, lng, timeZone] of places)
			for (const date of ['2010-12-21', '2026-03-05', '2026-06-21', '2026-09-23'])
				for (const highLatitude of [undefined, 'one-seventh']) {
					const o = { lat, lng, timeZone, method, date, highLatitude };
					assert.deepEqual(light.prayerTimes(o), full.prayerTimes(o));
				}
	assert.throws(() => light.prayerTimes({ lat: 1, lng: 1, timeZone: 'UTC', method: 'mwl', match: 'closest' }), RangeError);
	const size = (file) => readFileSync(new URL(`../drop-in/${file}`, import.meta.url)).length;
	assert.ok(size('prayer-times-element-light.js') < 0.65 * size('prayer-times-element.js'));
});

test('the engine on its own gives the same minutes', () => {
	assert.deepEqual(Object.keys(lightEngine).sort(), ['ENDS', 'NO_SUNRISE', 'STARTS', 'compute', 'roundMin', 'sun', 'utcOffset']);
	const outcome = (compute, ...args) => {
		try {
			return compute(...args);
		} catch (e) {
			return e.message;
		}
	};
	for (const versions of Object.values(METHODS))
		for (const version of versions)
			for (const lat of [-33.9, 0, 51.5, 59.9, 66.3, 69.7])
				for (let day = 20_800; day < 21_166; day += 13)
					for (const highLatitude of [[], HIGH_LATITUDE_RULES['one-seventh']]) {
						const args = [version, day, lat, 18.4, { offset: 1, ramadan: true, elevation: 300, imsakMinutes: 10, highLatitude }];
						assert.deepEqual(outcome(lightEngine.compute, ...args), outcome(engine.compute, ...args));
					}
});
