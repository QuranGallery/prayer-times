// The three ways an authority's program can differ from ours in what it takes the sun at. Expected values are worked
// out here from the textbook formulas.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { compute, monthMiddle, sun } from '../dist/engine.js';
import { methods, prayerTimes } from '../dist/index.js';

const RAD = Math.PI / 180;
const [lat, lng] = [3.8, 103.3];
const angles = { fajrAngle: 18, ishaAngle: 18 };
const day = (date) => Date.parse(date) / 864e5;
const at = (date, hour) => sun(day(date) + 2440587.5 + hour / 24);
const times = (date, tuning) => compute({ ...angles, ...tuning }, day(date), lat, lng, { offset: 0 });
/** Minutes after midnight UT when the sun is at an altitude, for a declination and an equation of time. */
function eventAt(altitude, declination, equation, side) {
	const cos =
		(Math.sin(altitude * RAD) - Math.sin(lat * RAD) * Math.sin(declination * RAD)) /
		(Math.cos(lat * RAD) * Math.cos(declination * RAD));
	return 720 - lng * 4 - equation + (side * 4 * Math.acos(cos)) / RAD;
}
const near = (actual, expected, what) =>
	assert.ok(Math.abs(actual - expected) < 0.002, `${what}: ${actual} is not ${expected}`);

test('Asr from the sun at three hours', () => {
	for (const date of ['2026-02-10', '2026-04-20', '2026-10-15']) {
		const shadow = 1 + Math.tan(Math.abs(lat - at(date, 0)[0]) * RAD);
		const expected = eventAt(Math.atan(1 / shadow) / RAD, at(date, 8)[0], at(date, 5)[1], 1);
		near(times(date, { asrHours: [0, 8, 5] }).asr, expected, date);
		assert.ok(Math.abs(times(date).asr - expected) > 0.05, `${date}: the hours change nothing`);
	}
});

test('an event with the equation of time of noon', () => {
	const sunAt = { fajr: { utc: 21, equation: 'noon' } };
	for (const date of ['2026-01-05', '2026-12-20']) {
		const noon = (12 * 60 - lng * 4) / 60;
		near(times(date, { sunAt }).fajr, eventAt(-18, at(date, 21)[0], at(date, noon)[1], -1), date);
	}
});

test('a wave in Dhuhr, for part of the year and for Dhuhr only', () => {
	const noonWave = { minutes: 0.3, from: 0, to: 180 };
	for (const [date, minutes] of [
		['2026-03-22', 0.3],
		['2026-06-21', -0.3],
		['2026-12-21', 0]
	]) {
		const [plain, waved] = [times(date), times(date, { noonWave })];
		near(waved.dhuhr - plain.dhuhr, minutes, date);
		assert.deepEqual({ ...waved, dhuhr: 0 }, { ...plain, dhuhr: 0 });
	}
	const turned = { minutes: 0.3, from: 0, to: 180, phase: 45 };
	near(times('2026-06-21', { noonWave: turned }).dhuhr, times('2026-06-21').dhuhr, 'phase');
});

test('the same wave in every prayer', () => {
	const noonWave = { minutes: -0.3, from: 180, to: 272, all: true };
	const [plain, waved] = [times('2026-09-24'), times('2026-09-24', { noonWave })];
	for (const name of ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha']) near(waved[name] - plain[name], -0.3, name);
	assert.deepEqual(times('2026-03-24', { noonWave }), times('2026-03-24'));
});

test("another town's table plus whole minutes that change with the lunar month", () => {
	const base = { lat: 6, lng: 100 };
	const latitudes = { fajr: 5, sunrise: 5, asr: 5, sunset: 5, isha: 5 };
	const minutes = { fajr: 0.2, dhuhr: -2 };
	const on = (d, tuning) => compute({ ...angles, ...tuning }, d, base.lat, base.lng, { offset: 0 });
	const south = (d) => compute(angles, d, 5, base.lng, { offset: 0 });
	const changes = [];
	let last;
	for (let d = day('2026-01-01'); d < day('2027-01-01'); d++) {
		const got = compute({ ...angles, monthly: { ...base, latitudes, minutes } }, d, 5, 100.3, { offset: 0 });
		const table = on(d);
		const added = Math.round(got.fajr - table.fajr);
		near(got.fajr - table.fajr, added, 'whole minutes');
		near(got.dhuhr - table.dhuhr, -2, 'Dhuhr');
		if (last !== undefined && added !== last) changes.push(d);
		last = added;
		const middle = monthMiddle(d);
		assert.ok(Math.abs(d - middle) <= 15, 'the middle of the same month');
		near(added, Math.round(south(middle).fajr - on(middle).fajr + 0.2), 'set on the middle day');
	}
	assert.ok(changes.length > 2 && changes.length < 13, `${changes.length} changes`);
	// A month begins on 17 June 2026 (1 Muharram 1448) and on 8 February 2027 (1 Ramadan 1448), give or take a day.
	for (const first of ['2026-06-17', '2027-02-08']) {
		const starts = [-1, 0, 1, 2].filter((k) => monthMiddle(day(first) + k) !== monthMiddle(day(first) + k - 1));
		assert.equal(starts.length, 1, first);
	}
});

test('no time where the middle of the month has none', () => {
	const steep = { fajrAngle: 20, ishaAngle: 20 };
	const monthly = { lat: 47, lng: 8, latitudes: {}, minutes: {} };
	let missing = 0;
	for (let d = day('2026-05-01'); d < day('2026-08-01'); d++) {
		const got = compute({ ...steep, monthly }, d, 47, 8, { offset: 0 });
		for (const name in got) assert.ok(Number.isFinite(got[name]), `${name} on day ${d}`);
		const table = compute(steep, d, 47, 8, { offset: 0 });
		if (table.fajr !== undefined && got.fajr === undefined) missing++;
	}
	assert.ok(missing > 0);
});

test('Maghrib is never shown before sunset, however far from its authority', () => {
	for (const method of Object.keys(methods))
		for (const lat of [-65.86, -60, -40, 0, 40, 60, 65.86])
			for (const height of [0, 3000])
				for (let month = 1; month <= 12; month++) {
					const date = `2027-${String(month).padStart(2, '0')}-27`;
					const t = prayerTimes({ lat, lng: 20, timeZone: 'UTC', method, date, match: 'closest', height });
					if (t.maghrib && t.sunset) assert.ok(t.maghrib >= t.sunset, `${method} ${lat} ${date} ${height}`);
				}
});

test("a caller's own Maghrib margin stands, even before sunset", () => {
	const [plain, own] = [times('2026-05-01'), times('2026-05-01', { maghribSafetyMinutes: -3 })];
	near(own.maghrib - plain.maghrib, -3, 'maghrib');
	near(own.sunset, plain.sunset, 'sunset');
});

test('fitted times go on without a jump, however far from the authority', () => {
	const maghrib = (method, date, lat) =>
		+prayerTimes({ lat, lng: 0, timeZone: 'UTC', method, date, match: 'closest' }).maghrib / 6e4;
	for (const method of ['morocco', 'qatar'])
		for (let d = day('2025-01-01'); d < day('2026-01-01'); d++) {
			const [a, b] = [d, d + 1].map((n) => maghrib(method, new Date(n * 864e5).toISOString().slice(0, 10), 55) - n * 1440);
			assert.ok(Math.abs(b - a) <= 4, `${method} on day ${d}: ${b - a} minutes`);
		}
});

test("a rule the caller chooses takes the authority's own margin, not a fitted one", () => {
	const highLatitude = [{ kind: 'night_fraction', fraction: 0.5, prayers: 'both' }];
	const at = (tuning, ruleMargins) =>
		compute({ ...angles, ...tuning }, day('2026-06-21'), 55, 0, { offset: 0, highLatitude, ruleMargins });
	const fitted = { fajrSafetyMinutes: -5, ishaSafetyMinutes: 4 };
	const [plain, own] = [at({}), at(fitted, { fajr: -2 })];
	near(own.fajr - plain.fajr, -2, 'fajr');
	near(own.isha, plain.isha, 'isha');
	near(at(fitted).fajr - plain.fajr, -5, 'fajr of the method itself');
});

test('fitted times keep their order at the edge of the polar night', () => {
	const at = (method, lat, lng, date) => prayerTimes({ lat, lng, timeZone: 'UTC', method, date, match: 'closest' });
	for (const t of [
		at('oman-mara', 68.0287826191768, 44.527385991312286, '2026-01-03'),
		at('brunei', -67.45392965965621, -76.33678481743522, '2027-06-25')
	]) {
		assert.ok(t.sunset);
		assert.equal(t.sunrise, null);
	}
	const rounded = at('awqaf-quds', 62.96376098597597, 164.90849380609973, '2026-11-17');
	assert.deepEqual(rounded.sunset, rounded.maghrib);
});

test('an event near its limit is found to a hundredth of a second', () => {
	for (const lat of [48.6, 50, 55]) {
		for (let d = day('2026-05-01'); d < day('2026-08-15'); d++) {
			const { fajr } = compute(angles, d, lat, 0, { offset: 0 });
			if (fajr === undefined) continue;
			const [declination, equation] = sun(d + 2440587.5 + fajr / 1440);
			const cos = Math.cos(((fajr - 720 + equation) / 4) * RAD);
			const altitude =
				Math.asin(Math.sin(lat * RAD) * Math.sin(declination * RAD) + Math.cos(lat * RAD) * Math.cos(declination * RAD) * cos) / RAD;
			assert.ok(Math.abs(altitude + 18) < 1e-6, `${lat} on day ${d}: ${altitude}`);
		}
	}
});

test('other fields of a stored place are left alone, misspelt options are not', () => {
	const options = { lat: 21.4, lng: 39.8, timeZone: 'Asia/Riyadh', method: 'mwl', date: '2027-01-01' };
	const more = { weight: 1, heightM: 1, elevation_m: 1, elevations: 1, methods: 1, timezones: 1, ramadan1: 1 };
	assert.deepEqual(prayerTimes({ ...options, ...more }), prayerTimes(options));
	for (const name of ['heigt', 'elevaton', 'metod', 'highLattitude', 'adjustmnts'])
		assert.throws(() => prayerTimes({ ...options, [name]: 1 }), /unknown option/, name);
});

test('the last day there is', () => {
	const t = prayerTimes({ lat: 21.4, lng: 39.8, timeZone: 'Asia/Riyadh', method: 'mwl', date: '9999-12-31' });
	assert.ok(t.isha > t.maghrib);
});

test("with a rule the caller chooses, closest mode uses the authority's own margin", () => {
	// JAKIM's fitted margins are three minutes below its own.
	const at = (match) =>
		prayerTimes({ lat: 58, lng: 20, timeZone: 'UTC', method: 'jakim', date: '2027-06-21', highLatitude: 'middle-of-night', match });
	for (const name of ['fajr', 'isha']) assert.ok(Math.abs(at('closest')[name] - at('cautious')[name]) <= 6e4, name);
});
