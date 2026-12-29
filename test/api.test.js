import assert from 'node:assert/strict';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';
import { dayParts, methods, nightParts, prayerAt, prayerTimes, qibla } from '../dist/index.js';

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

test('nearest-latitude gives a missing twilight its share of the night at latitude 45, and keeps one that appears', () => {
	const bare = { fajrAngle: 18, ishaAngle: 17, rounding: 'none' };
	const at = (lat, date, highLatitude = 'nearest-latitude') =>
		prayerTimes({ lat, lng: 0, timeZone: 'UTC', method: bare, date, highLatitude });
	const shares = (t) => {
		const night = 1440 - gap(t.sunrise, t.sunset);
		return [gap(t.fajr, t.sunrise) / night, gap(t.sunset, t.isha) / night];
	};
	for (const [lat, near, date] of [[55, 45, '2026-06-21'], [-55, -45, '2026-12-21']]) {
		assert.equal(at(lat, date, 'none').isha, null);
		const [here, there] = [shares(at(lat, date)), shares(at(near, date))];
		here.forEach((share, i) => assert.ok(Math.abs(share - there[i]) < 1e-6, `${lat}: ${share} ${there[i]}`));
	}
	assert.deepEqual(at(55, '2026-03-21'), at(55, '2026-03-21', 'none'));
	// Midnight sun and polar night: the whole day of latitude 45.
	for (const date of ['2026-06-21', '2026-12-21']) assert.deepEqual(at(70, date), at(45, date));
});

test('Asr is null without a shadow, and nearest-latitude gives it its usual share of the afternoon', () => {
	const bare = { fajrAngle: 18, ishaAngle: 17, rounding: 'none' };
	const at = (lat, date, highLatitude) => prayerTimes({ lat, lng: 0, timeZone: 'UTC', method: bare, date, highLatitude });
	const share = (t) => gap(t.dhuhr, t.asr) / gap(t.dhuhr, t.sunset);
	for (const [lat, near, date] of [[67.1, 45, '2026-12-21'], [-67.1, -45, '2026-06-21']]) {
		assert.ok(at(lat, date).sunset);
		assert.equal(at(lat, date).asr, null);
		assert.ok(Math.abs(share(at(lat, date, 'nearest-latitude')) - share(at(near, date))) < 1e-6);
	}
	// A real shadow is followed, however short the day.
	assert.deepEqual(at(66, '2026-12-21', 'nearest-latitude').asr, at(66, '2026-12-21').asr);
});

test('height lets the sun be seen longer, with every method, and leaves the other signs alone', () => {
	const day = { ...makkah, method: { fajrAngle: 18, ishaAngle: 17, rounding: 'none' }, date: '2026-12-29' };
	const [ground, tower] = [prayerTimes(day), prayerTimes({ ...day, height: 600 })];
	// 0.85 degrees lower, at the speed the sun sets there.
	for (const longer of [gap(tower.sunrise, ground.sunrise), gap(ground.maghrib, tower.maghrib)]) assert.ok(Math.abs(longer - 4.02) < 0.02);
	for (const method of Object.keys(methods)) {
		const at = (height) => prayerTimes({ ...day, method, height }).maghrib;
		assert.ok(at(600) > at(0), method);
	}
	assert.deepEqual([tower.fajr, tower.dhuhr, tower.asr], [ground.fajr, ground.dhuhr, ground.asr]);
	assert.deepEqual(prayerTimes({ ...day, height: 0 }), ground);
	// The sun sets at 23:03 below, but not for someone 500 m up: no Maghrib is made up for them, with or without a rule.
	const north = { lat: 65, lng: 0, timeZone: 'UTC', method: 'mwl', date: '2026-06-21' };
	for (const highLatitude of ['none', 'nearest-latitude']) {
		const [below, up] = [prayerTimes({ ...north, highLatitude }), prayerTimes({ ...north, highLatitude, height: 500 })];
		assert.deepEqual(up, { ...below, imsak: null, suhoorEnd: null, fajr: null, sunrise: null, sunset: null, maghrib: null, isha: null });
		assert.ok(up.dhuhr && up.asr);
	}
	const { date: _, ...up } = { ...north, height: 500 };
	assert.equal(prayerAt(up, new Date('2026-06-21T20:00Z')).current, 'asr');
	assert.deepEqual([prayerAt(up, new Date('2026-06-21T09:00Z'))].map((n) => [n.current, n.next])[0], [null, 'dhuhr']);
	// Ground below the sea does not take from a tower on it.
	const jordan = { lat: 31.5, lng: 35.5, timeZone: 'Asia/Amman', method: 'jordan', date: '2026-06-01', height: 100 };
	assert.deepEqual(prayerTimes({ ...jordan, elevation: -430 }), prayerTimes(jordan));
});

test('on the first day without times, the evening prayer before it is no longer current', () => {
	const place = { lat: 67, lng: 0, timeZone: 'UTC', method: 'qatar' };
	assert.equal(prayerAt(place, new Date('2026-06-02T01:30Z')).current, 'isha');
	assert.deepEqual(prayerAt(place, new Date('2026-06-02T12:00Z')), { current: null, next: null, nextAt: null });
});

test('nightParts divides the night from sunset to the next Fajr', () => {
	const day = { ...makkah, date: '2026-12-29' };
	const { sunset } = prayerTimes(day);
	const { fajr } = prayerTimes({ ...day, date: '2026-12-30' });
	const { firstThird, midnight, lastThird, lastSixth } = nightParts(day);
	const night = gap(sunset, fajr);
	assert.equal(gap(sunset, midnight), Math.floor(night / 2));
	assert.equal(gap(lastThird, fajr), Math.floor(night / 3));
	assert.equal(gap(sunset, firstThird), Math.floor(night / 3));
	assert.equal(gap(lastSixth, fajr), Math.floor(night / 6));
	const none = { firstThird: null, midnight: null, lastThird: null, lastSixth: null };
	assert.deepEqual(nightParts({ lat: 69.65, lng: 18.96, timeZone: 'Europe/Oslo', method: 'mwl', date: '2026-06-21' }), none);
	const samoa = { lat: -13.8333, lng: -171.7667, timeZone: 'Pacific/Apia', method: 'mwl' };
	assert.deepEqual(nightParts({ ...samoa, date: '2011-12-30' }), none);
	assert.ok(gap(prayerTimes({ ...samoa, date: '2011-12-29' }).sunset, nightParts({ ...samoa, date: '2011-12-29' }).midnight) < 360);
});

test('dayParts divides the day from Fajr to sunset, and its middle is before Dhuhr', () => {
	const day = { ...makkah, date: '2026-12-29' };
	const { fajr, sunset, dhuhr } = prayerTimes(day);
	const { quarter, middle } = dayParts(day);
	const length = gap(fajr, sunset);
	assert.equal(gap(fajr, quarter), Math.ceil(length / 4));
	assert.equal(gap(fajr, middle), Math.floor(length / 2));
	assert.ok(middle < dhuhr);
	// Without a rule there is no Fajr on this day in London, so no day of fasting to divide.
	assert.deepEqual(dayParts({ lat: 51.5, lng: -0.13, timeZone: 'Europe/London', method: 'mwl', date: '2026-06-21' }), { quarter: null, middle: null });
});

test('ishaRoom borrows Isha where too little of the night is left, and touches nothing else', () => {
	const at = (highLatitude, ishaRoom) =>
		prayerTimes({ lat: 48.5, lng: 0, timeZone: 'UTC', method: { fajrAngle: 18, ishaAngle: 18 }, date: '2026-06-21', highLatitude, ishaRoom });
	for (const rule of ['nearest-latitude', 'nearest-latitude-minutes']) {
		const [late, borrowed] = [at(rule), at(rule, 45)];
		assert.ok(late.isha > borrowed.isha);
		assert.deepEqual({ ...borrowed, isha: null }, { ...late, isha: null });
		assert.deepEqual(at(rule, 5), late);
	}
	// The minutes leave 12 before Fajr here, so asking for more gives the share.
	const far = (ishaRoom) => prayerTimes({ lat: 59.5, lng: 0, timeZone: 'UTC', method: { fajrAngle: 18, ishaAngle: 18 }, date: '2026-06-21', highLatitude: 'nearest-latitude-minutes', ishaRoom });
	assert.ok(gap(far(45).isha, far().isha) > 45);
	assert.ok(at('nearest-latitude-minutes', 45).isha > at('nearest-latitude', 45).isha);
	assert.deepEqual(at('none', 45), at('none'));
	for (const ishaRoom of [-1, 121, NaN]) assert.throws(() => at('nearest-latitude', ishaRoom), /ishaRoom/);
});

test('nearest-latitude-minutes gives twilight its length at latitude 45, and the share where that does not fit', () => {
	const at = (lat, highLatitude = 'nearest-latitude-minutes') =>
		prayerTimes({ lat, lng: 0, timeZone: 'UTC', method: { fajrAngle: 18, ishaAngle: 18, rounding: 'none' }, date: '2026-06-21', highLatitude });
	const [there, here] = [at(45), at(52)];
	assert.ok(Math.abs(gap(here.sunset, here.isha) - gap(there.sunset, there.isha)) < 1 / 20_000); // a Date is whole milliseconds
	assert.ok(Math.abs(gap(here.fajr, here.sunrise) - gap(there.fajr, there.sunrise)) < 1 / 20_000);
	assert.deepEqual(at(62), at(62, 'nearest-latitude'));
	// An Isha of fixed minutes takes its part of the night too: the borrowed Fajr does not swallow it.
	const doha = { lat: 64, lng: 0, timeZone: 'UTC', method: 'qatar', highLatitude: 'nearest-latitude-minutes' };
	assert.ok(prayerTimes({ ...doha, date: '2026-06-21' }).isha < prayerTimes({ ...doha, date: '2026-06-22' }).fajr);
});

test('whoever is high up stops eating at the dawn they see, while Fajr stays that of the ground', () => {
	const day = { ...makkah, method: { fajrAngle: 18, ishaAngle: 17, rounding: 'none' }, date: '2026-12-29' };
	const [ground, tower] = [prayerTimes(day), prayerTimes({ ...day, height: 600 })];
	const lower = prayerTimes({ ...day, method: { ...day.method, fajrAngle: 18 + 0.0347 * Math.sqrt(600) } });
	assert.deepEqual(tower.fajr, ground.fajr);
	assert.deepEqual(tower.suhoorEnd, lower.suhoorEnd);
	assert.ok(tower.suhoorEnd < ground.suhoorEnd);
	// Going higher never lets anyone eat longer, also where the dawn seen from there never begins.
	const ends = [0, 100, 200, 300, 600, 10000].map((height) => prayerTimes({ lat: 48, lng: 0, timeZone: 'UTC', method: 'mwl', date: '2026-06-21', height }).suhoorEnd);
	for (let i = 1; i < ends.length; i++) assert.ok(ends[i] <= ends[i - 1]);
	// The seasonal Fajr is counted from sunrise and has moved with it already: suhoor ends in the minute before it, as on the ground.
	const curve = { lat: 51.5, lng: -0.13, timeZone: 'Europe/London', method: 'moonsighting-committee', date: '2026-06-21' };
	for (const t of [prayerTimes(curve), prayerTimes({ ...curve, height: 600 })]) assert.equal(gap(t.suhoorEnd, t.fajr), 1);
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
		{ method: { fajrAngle: 18, ishaAngle: 17, rounding: 'sideways' } },
		{ method: { fajrAngle: 18, ishaAngle: 17, elevationCorrection: 'no' } },
		{ method: { fajrAngle: 1e300, ishaAngle: 17 } },
		{ method: { fajrAngle: 18, shafaq: 'general' } },
		{ method: { seasonalRule: 'moonsighting_committee', ishaAngle: 18 } },
		{ date: 20261229 },
		{ date: null },
		{ date: new Date('x') },
		{ ramadan: 'false' },
		{ adjustments: 5 },
		{ adjustments: null },
		{ adjustments: { fajr: 1e300 } }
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
	const rules = [undefined, 'nearest-latitude', 'one-seventh', 'middle-of-night', 'one-seventh-isha-summer'];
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

test("'closest' keeps the authority's rounding where no margin was fitted", () => {
	const dhaka = { lat: 23.81, lng: 90.41, timeZone: 'Asia/Dhaka', method: 'bangladesh' };
	for (let day = 0; day < 365; day += 5) {
		const date = new Date(Date.UTC(2026, 0, 1 + day, 6));
		const cautious = prayerTimes({ ...dhaka, date });
		const closest = prayerTimes({ ...dhaka, date, match: 'closest' });
		for (const p of ['sunrise', 'dhuhr', 'asr', 'isha']) assert.deepEqual(closest[p], cautious[p], p);
	}
});

test('Dhuhr after sunset is null', () => {
	const t = prayerTimes({
		lat: -69.2036,
		lng: 80.6448,
		timeZone: 'Asia/Kashgar',
		method: 'yemen-awqaf',
		date: '2059-05-29'
	});
	assert.equal(t.dhuhr, null);
	assert.ok(t.sunset instanceof Date);
});

test('Isha never passes the next Fajr, and Fajr is then the current prayer', () => {
	const place = { lat: 58, lng: 0, timeZone: 'UTC', method: 'libya-awqaf', highLatitude: 'middle-of-night' };
	for (let day = 0; day < 365; day++) {
		const today = prayerTimes({ ...place, date: new Date(Date.UTC(2026, 0, 1 + day, 12)) });
		const next = prayerTimes({ ...place, date: new Date(Date.UTC(2026, 0, 2 + day, 12)) });
		assert.ok(today.isha <= next.fajr, today.date);
	}
	assert.equal(prayerAt(place, new Date('2026-08-11T01:00:00Z')).current, 'fajr');
});

test("'closest' knows Kazakhstan's larger margin in the north", () => {
	const minutes = (lat) => {
		const day = { lat, lng: 71.43, timeZone: 'Asia/Almaty', method: 'kazakhstan', date: '2026-12-29' };
		return gap(prayerTimes({ ...day, method: 'mwl' }).dhuhr, prayerTimes({ ...day, match: 'closest' }).dhuhr);
	};
	assert.equal(minutes(51.13) - minutes(43.24), 2);
});

test('how software samples the sun is not a public parameter', () => {
	const method = { fajrAngle: 18, ishaAngle: 17, sunAt: { asr: { utc: 24 } } };
	assert.throws(() => prayerTimes({ ...makkah, method }), RangeError);
});

test('Isha never passes the next Fajr when today has no Fajr', () => {
	const place = { lat: 65.824, lng: 4.521, timeZone: 'Europe/London', method: 'umm-al-qura', highLatitude: 'one-seventh' };
	const today = prayerTimes({ ...place, date: '2023-06-27' });
	const next = prayerTimes({ ...place, date: '2023-06-28' });
	assert.ok(!today.isha || !next.fajr || today.isha <= next.fajr);
});

test("'closest' leaves sunset as it is where no margin was fitted for it", () => {
	const day = { lat: 23.81, lng: 90.41, timeZone: 'Asia/Dhaka', method: 'bangladesh', date: '2026-01-01' };
	assert.deepEqual(prayerTimes({ ...day, match: 'closest' }).sunset, prayerTimes(day).sunset);
});

test('names that would be passed over in silence are refused', () => {
	for (const bad of [{ madhab: 'hanafi' }, { asrMethod: 'hanafi' }, { adjustment: { dhuhr: 2 } }, { timezone: 'UTC' }])
		assert.throws(() => prayerTimes({ ...makkah, ...bad }), RangeError);
	assert.throws(() => prayerAt({ ...makkah, date: '2026-01-01' }), RangeError);
	assert.ok(prayerTimes({ ...makkah, name: 'Home', constructor: 'x' }));
});

test('the next prayer is never an Isha that begins together with Fajr', () => {
	const place = { lat: 58, lng: 0, timeZone: 'UTC', method: 'libya-awqaf', highLatitude: 'middle-of-night' };
	const now = prayerAt(place, new Date('2026-08-10T23:00:00Z'));
	assert.equal(now.next, 'fajr');
	assert.equal(prayerAt(place, now.nextAt).current, 'fajr');
});

test("'closest' gives a town's own times around it, and the general rule farther away", () => {
	const at = (lat, lng) =>
		prayerTimes({ lat, lng, timeZone: 'Asia/Dubai', method: 'awqaf-ae', match: 'closest', date: '2026-05-05' });
	assert.deepEqual(at(24.25, 55.8), at(24.19167, 55.76056));
	assert.notDeepEqual(at(24.19167, 55.2), at(24.19167, 55.76056));
});

test("'closest' stays near the exact solution far from the authority's country", () => {
	const london = { lat: 51.5, lng: -0.12, timeZone: 'Europe/London', method: 'umm-al-qura' };
	for (const date of ['2026-05-19', '2026-07-23', '2026-12-29']) {
		const exact = prayerTimes({ ...london, date });
		const closest = prayerTimes({ ...london, date, match: 'closest' });
		assert.equal(exact.fajr === null, closest.fajr === null, date);
		for (const p of ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha'])
			if (exact[p]) assert.ok(Math.abs(gap(exact[p], closest[p])) <= 6, `${date} ${p}`);
	}
});

test("the caller's night rule comes before the fitted one", () => {
	const borders = { lat: 55.95, lng: -2.24, timeZone: 'Europe/London', method: 'wifaq-ul-ulama', date: '2026-06-15' };
	const seventh = { ...borders, highLatitude: 'one-seventh' };
	const [exact, closest] = [prayerTimes(seventh), prayerTimes({ ...seventh, match: 'closest' })];
	assert.ok(Math.abs(gap(exact.fajr, closest.fajr)) <= 4);
	assert.ok(Math.abs(gap(closest.fajr, prayerTimes({ ...borders, match: 'closest' }).fajr)) > 60);
});

test("'closest' adds Singapore's minute to Maghrib in Ramadan only", () => {
	const at = (date, ramadan) =>
		prayerTimes({ lat: 1.28967, lng: 103.85007, timeZone: 'Asia/Singapore', method: 'muis', match: 'closest', date, ramadan });
	assert.equal(gap(at('2026-03-01', false).maghrib, at('2026-03-01').maghrib), 1);
	assert.equal(gap(at('2026-06-01', false).maghrib, at('2026-06-01').maghrib), 0);
	assert.deepEqual(at('2026-03-01').isha, at('2026-03-01', false).isha);
});

test("'closest' repeats a table that is printed every year", () => {
	const at = (year) =>
		prayerTimes({ lat: 33.34058, lng: 44.40088, timeZone: 'Asia/Baghdad', method: 'iraq', match: 'closest', date: `${year}-09-10` });
	for (const p of ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha'])
		assert.equal(at(2026)[p].toISOString().slice(5), at(2028)[p].toISOString().slice(5), p);
});

test("Maghrib in the Cameron Highlands waits for the later sunset there", () => {
	const at = (lat, lng) => prayerTimes({ lat, lng, timeZone: 'Asia/Kuala_Lumpur', method: 'jakim', date: '2026-01-01' });
	assert.equal(at(4.4155, 101.3836).maghrib.toISOString(), '2026-01-01T11:21:00.000Z');
	assert.ok(gap(at(4.4155, 101.8).maghrib, at(4.4155, 101.3836).maghrib) >= 3);
});

test("a table made for another year does not reach far from its country", () => {
	for (const method of ['awqaf-quds', 'bosnia', 'kuwait', 'iraq', 'libya-awqaf', 'qmi-azerbaijan'])
		for (let day = 0; day < 365; day++) {
			const date = new Date(Date.UTC(2026, 0, 1 + day)).toISOString().slice(0, 10);
			const at = (match) => prayerTimes({ lat: 51.5, lng: -0.12, timeZone: 'Europe/London', method, date, match });
			const [exact, closest] = [at('cautious'), at('closest')];
			for (const p of ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha']) {
				assert.equal(exact[p] === null, closest[p] === null, `${method} ${date} ${p}`);
				if (exact[p]) assert.ok(Math.abs(gap(exact[p], closest[p])) <= 14, `${method} ${date} ${p}`);
			}
		}
});

test('a day with a sunrise keeps its times where the year of the table has none', () => {
	const at = (match) => prayerTimes({ lat: 65.85, lng: 18, timeZone: '+01:00', method: 'bosnia', date: '2027-06-28', match });
	assert.ok(at('cautious').sunrise);
	assert.ok(at('closest').sunrise && at('closest').dhuhr && at('closest').maghrib);
});

test('misspelt options, dates from another window and a Ramadan Isha of 0 minutes', () => {
	const makkah = { lat: 21.4225, lng: 39.8262, timeZone: 'Asia/Riyadh', method: 'umm-al-qura', date: '2026-02-20' };
	for (const name of ['highLattitude', 'hight', 'elevaton', 'ramadhan', 'imsakMinute', 'timeZon'])
		assert.throws(() => prayerTimes({ ...makkah, [name]: 1 }), RangeError, name);
	assert.ok(prayerTimes({ ...makkah, name: 'Makkah', country: 'SA' }).fajr);
	const { date: _, ...place } = makkah;
	assert.ok(prayerAt(place, runInNewContext('new Date(1780000000000)')).next);
	const none = { fajrAngle: 18, ishaMinutes: 90, ishaRamadanMinutes: 0 };
	assert.equal(prayerTimes({ ...makkah, method: none }).isha, null);
});
