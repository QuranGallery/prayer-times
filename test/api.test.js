import assert from 'node:assert/strict';
import { test } from 'node:test';
import { methods, prayerAt, prayerTimes, qibla } from '../dist/index.js';

const makkah = { lat: 21.4225, lng: 39.8262, timeZone: 'Asia/Riyadh', method: 'umm-al-qura' };
const london = { lat: 51.5074, lng: -0.1278, timeZone: 'Europe/London' };
const clock = (d, timeZone) =>
	d.toLocaleTimeString('en-GB', { timeZone, hour: '2-digit', minute: '2-digit' });
const gap = (a, b) => (b - a) / 60_000;

test('Isha in Makkah is 90 minutes after Maghrib, 120 in Ramadan', () => {
	const ordinary = prayerTimes({ ...makkah, date: '2026-12-29' });
	assert.equal(gap(ordinary.maghrib, ordinary.isha), 90);
	const ramadan = prayerTimes({ ...makkah, date: '2026-03-05' });
	assert.equal(gap(ramadan.maghrib, ramadan.isha), 120);
	const overridden = prayerTimes({ ...makkah, date: '2026-03-05', ramadan: false });
	assert.equal(gap(overridden.maghrib, overridden.isha), 90);
});

test('a past date uses the version in force then', () => {
	const before = prayerTimes({ ...london, method: 'isna', date: '2015-03-01' });
	const after = prayerTimes({ ...london, method: 'isna', date: '2018-03-01' });
	assert.ok(gap(before.fajr, before.sunrise) > gap(after.fajr, after.sunrise) + 10);
});

test('no invented times where twilight lasts all night, unless a rule is chosen', () => {
	const june = { ...london, method: 'mwl', date: '2026-06-21' };
	assert.equal(prayerTimes(june).fajr, null);
	assert.ok(prayerTimes({ ...june, highLatitude: 'one-seventh' }).fajr instanceof Date);
	const wifaq = { ...june, method: 'wifaq-ul-ulama' };
	assert.ok(prayerTimes(wifaq).fajr instanceof Date);
	assert.equal(prayerTimes({ ...wifaq, highLatitude: 'none' }).fajr, null);
});

test('polar day gives nulls', () => {
	const t = prayerTimes({ lat: 69.65, lng: 18.96, timeZone: 'Europe/Oslo', method: 'mwl', date: '2026-06-21' });
	assert.equal(t.sunrise, null);
	assert.equal(t.dhuhr, null);
});

test('times fall on the requested local date beyond UTC+12', () => {
	const t = prayerTimes({ lat: 1.87, lng: -157.4, timeZone: 'Pacific/Kiritimati', method: 'mwl', date: '2026-12-29' });
	const day = new Intl.DateTimeFormat('en-CA', { timeZone: 'Pacific/Kiritimati' });
	assert.equal(day.format(t.dhuhr), '2026-12-29');
});

test('custom parameters, Hanafi Asr, imsak and adjustments', () => {
	const base = { ...london, date: '2026-12-29', method: { fajrAngle: 18, ishaAngle: 17 } };
	assert.deepEqual(prayerTimes(base), prayerTimes({ ...base, method: 'mwl' }));
	const t = prayerTimes({ ...base, asr: 'hanafi', imsakMinutes: 10, adjustments: { dhuhr: 5 } });
	assert.ok(t.asr > prayerTimes(base).asr);
	assert.equal(gap(t.imsak, t.fajr), 10);
	assert.equal(gap(prayerTimes(base).dhuhr, t.dhuhr), 5);
});

test('prayerAt crosses midnight and has no prayer between sunrise and Dhuhr', () => {
	const at = (iso) => prayerAt(makkah, new Date(iso));
	const night = at('2026-12-29T22:00:00Z'); // 01:00 on the 30th in Makkah
	assert.equal(night.current, 'isha');
	assert.equal(night.next, 'fajr');
	assert.equal(clock(night.nextAt, 'UTC') < '03:00', true);
	const morning = at('2026-12-29T06:00:00Z');
	assert.equal(morning.current, null);
	assert.equal(morning.next, 'dhuhr');
});

test('qibla', () => {
	assert.ok(Math.abs(qibla(51.5074, -0.1278) - 119) < 0.1);
	assert.ok(Math.abs(qibla(40.7128, -74.006) - 58.5) < 0.1);
	assert.ok(Math.abs(qibla(-6.2088, 106.8456) - 295.1) < 0.2);
});

test('bad input throws', () => {
	for (const bad of [
		{ lat: 91 },
		{ lng: NaN },
		{ date: '2026-02-30' },
		{ date: '29/12/2026' },
		{ method: 'nope' },
		{ method: 'toString' },
		{ timeZone: 'Mars/Base' },
		{ asr: 'other' },
		{ highLatitude: 'nope' },
		{ match: 'nope' },
		{ timeZone: undefined },
		{ timeZone: '' },
		{ lat: null },
		{ lng: '39' },
		{ elevation: 'abc' },
		{ imsakMinutes: NaN },
		{ adjustments: { dhuhr: '5' } },
		{ adjustments: { dhuhr: NaN } },
		{ adjustments: { zuhr: 5 } },
		{ method: undefined },
		{ method: null },
		{ method: {} },
		{ method: { fajrAngle: 18 } },
		{ method: { fajrangle: 18, ishaAngle: 17 } },
		{ method: { fajrAngle: '18', ishaAngle: 17 } },
		{ method: { fajrAngle: 18, ishaAngle: 17, rounding: 'sideways' } }
	])
		assert.throws(() => prayerTimes({ ...makkah, date: '2026-12-29', ...bad }), RangeError, JSON.stringify(bad));
});

test('every method computes today and lists its origin', () => {
	for (const [method, info] of Object.entries(methods)) {
		assert.ok(info.name && info.versions.length, method);
		assert.ok(prayerTimes({ ...makkah, method }).fajr instanceof Date, method);
	}
});

test('a method whose Maghrib angle is never reached gives null, not an error', () => {
	const reykjavik = { lat: 64.15, lng: -21.94, timeZone: 'Atlantic/Reykjavik', method: 'qmi-azerbaijan' };
	const t = prayerTimes({ ...reykjavik, date: '2026-06-21' });
	assert.equal(t.maghrib, null);
	assert.ok(t.sunset instanceof Date);
	assert.ok(prayerAt(reykjavik, new Date('2026-06-21T12:00:00Z')));
});

test('suhoor never ends after the adjusted Fajr', () => {
	const t = prayerTimes({
		...london,
		method: 'mwl',
		date: '2026-12-29',
		imsakMinutes: 10,
		adjustments: { fajr: -30 }
	});
	assert.ok(t.suhoorEnd <= t.fajr && t.imsak <= t.fajr);
});

test('times stay in order at every latitude, all year, for every method', () => {
	const rules = [undefined, 'one-seventh', 'middle-of-night', 'one-seventh-isha-summer'];
	for (const method of Object.keys(methods))
		for (const match of ['cautious', 'closest'])
			for (const lat of [-66, -45, 0, 30, 50, 58, 62, 65, 66, 67])
				for (let day = 0; day < 365; day += 7)
					for (const highLatitude of rules) {
						const date = new Date(Date.UTC(2026, 0, 1 + day));
						const t = prayerTimes({ lat, lng: 10, timeZone: 'UTC', method, match, highLatitude, date });
						const order = [t.suhoorEnd, t.fajr, t.sunrise, t.dhuhr, t.asr, t.maghrib, t.isha].filter(Boolean);
						assert.ok(
							order.every((x, i) => i === 0 || order[i - 1] <= x),
							JSON.stringify([method, match, lat, highLatitude, t])
						);
					}
});

test("'closest' differs from 'cautious' by minutes only, and not at all without published times", () => {
	const day = { ...makkah, date: '2026-12-29' };
	const cautious = prayerTimes(day);
	const closest = prayerTimes({ ...day, match: 'closest' });
	for (const p of ['fajr', 'dhuhr', 'asr', 'maghrib', 'isha'])
		assert.ok(Math.abs(gap(cautious[p], closest[p])) <= 2, p);
	assert.equal(gap(closest.maghrib, closest.isha), 90);
	const mwl = { ...day, method: 'mwl' };
	assert.deepEqual(prayerTimes(mwl), prayerTimes({ ...mwl, match: 'closest' }));
});
