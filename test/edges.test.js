import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { methods, prayerAt, prayerTimes } from '../dist/index.js';

const makkah = { lat: 21.4225, lng: 39.8262, timeZone: 'Asia/Riyadh', method: 'mwl', date: '2026-06-01' };
const apia = { lat: -13.8333, lng: -171.7667, timeZone: 'Pacific/Apia', method: 'mwl' };

test('imsak moves with Fajr, is never late and at most a minute early', () => {
	for (const method of Object.keys(methods))
		for (const match of ['cautious', 'closest'])
			for (const fajr of [30, 0, -30]) {
				const t = prayerTimes({ ...makkah, method, match, imsakMinutes: 10, adjustments: { fajr } });
				const gap = (t.fajr - t.imsak) / 60_000;
				assert.ok(gap >= 10 && gap <= 11, `${method} ${match}: ${gap}`);
				assert.ok(t.suhoorEnd <= t.fajr);
			}
});

test('a date the place skipped has no times, and the days around it do', () => {
	const { date, ...times } = prayerTimes({ ...apia, date: '2011-12-30' });
	assert.equal(date, '2011-12-30');
	assert.deepEqual(new Set(Object.values(times)), new Set([null]));
	for (const day of ['2011-12-29', '2011-12-31']) assert.ok(prayerTimes({ ...apia, date: day }).fajr);
	// The evening before: the next prayer is the Fajr of the 31st.
	const isha = prayerTimes({ ...apia, date: '2011-12-29' }).isha;
	const { current, next, nextAt } = prayerAt(apia, new Date(+isha + 60_000));
	assert.deepEqual([current, next, +nextAt], ['isha', 'fajr', +prayerTimes({ ...apia, date: '2011-12-31' }).fajr]);
});

test('after a skipped date it is still Isha of the last evening', () => {
	for (const at of ['2011-12-30T09:59:00Z', '2011-12-30T10:30:00Z']) assert.equal(prayerAt(apia, new Date(at)).current, 'isha');
});

test('a year outside 1 to 9999 is refused', () => {
	for (const date of ['0000-01-01', new Date('-000100-01-01'), new Date(8.64e15)]) assert.throws(() => prayerTimes({ ...makkah, date }), RangeError);
	assert.throws(() => prayerAt(apia, new Date(8.64e15)), RangeError);
	for (const date of ['0001-01-01', '9999-12-31']) assert.ok(prayerTimes({ ...makkah, date, ramadan: false }).dhuhr);
});

test('a misspelt option is refused, a field of your own is not', () => {
	for (const wrong of [{ highlatitude: 'angle-based' }, { high_latitude: 'none' }, { Asr: 'hanafi' }, { adjustments: [] }, { adjustments: new Map([['fajr', 5]]) }])
		assert.throws(() => prayerTimes({ ...makkah, ...wrong }), RangeError);
	for (const missing of [undefined, null]) assert.throws(() => prayerTimes(missing), RangeError);
	assert.ok(prayerTimes({ ...makkah, name: 'Makkah', id: 7 }).fajr);
});

test('the shadcn item holds the files as they are', () => {
	const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
	const { files } = JSON.parse(read('registry/prayer-times.json'));
	assert.ok(files.length > 0);
	for (const { path, content } of files) assert.equal(content, read(path), path);
});
