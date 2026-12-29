import assert from 'node:assert/strict';
import { test } from 'node:test';
import { prayerTimes } from '../dist/index.js';
import { RAMADAN_LENGTHS, RAMADAN_STARTS } from '../dist/ramadan.js';

test("the Ramadan table is the runtime's Umm al-Qura calendar, day by day", () => {
	const format = new Intl.DateTimeFormat('en-US-u-ca-islamic-umalqura-nu-latn', { month: 'numeric', timeZone: 'UTC' });
	assert.equal(format.resolvedOptions().calendar, 'islamic-umalqura');
	const days = new Set(RAMADAN_STARTS.flatMap((d, i) => Array.from({ length: RAMADAN_LENGTHS[i] === '0' ? 30 : 29 }, (_, n) => d + n)));
	for (let day = Date.UTC(1882, 10, 12) / 864e5; day < Date.UTC(2174, 7, 1) / 864e5; day++) {
		const month = format.formatToParts(day * 864e5).find((p) => p.type === 'month').value;
		assert.equal(days.has(day), month === '9', new Date(day * 864e5).toISOString());
	}
});

test('a year without a known Ramadan asks for the option, only where it matters', () => {
	const place = { lat: 21.4225, lng: 39.8262, timeZone: 'UTC', date: '2300-01-01' };
	assert.throws(() => prayerTimes({ ...place, method: 'umm-al-qura' }), /ramadan/);
	assert.ok(prayerTimes({ ...place, method: 'umm-al-qura', ramadan: false }).isha);
	assert.ok(prayerTimes({ ...place, method: 'mwl' }).isha);
});
