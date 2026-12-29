// Maintainers only: regenerate src/closest.ts, the settings behind `match: 'closest'`.
//
// Usage: npm run build && node scripts/fit-closest.mjs <days.json> [--dry]
// The input holds the authorities' published times: [{ m: 'method_code', i: version index, lat, lon, off: UTC offset
// hours, asr, ram: Ramadan, hl: [rule rows], d: 'YYYY-MM-DD', t: { fajr: minutes after midnight, ... } }].
// It is private and never enters this repository; only a few numbers per method and town do. Prints how often the
// fitted settings give the published minute: in weeks left out of the fit, and in towns left out of it.
import { readFileSync, writeFileSync } from 'node:fs';
import { Worker, isMainThread, parentPort, workerData } from 'node:worker_threads';
import { availableParallelism } from 'node:os';
import { compute, monthMiddle } from '../dist/engine.js';
import { METHODS } from '../dist/rules.js';

const PRAYERS = ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha'];
const MIN_DATES = 4;
/** A town gets its own margins from three weeks of times, angles from two months and latitudes from a table over the seasons. */
const TOWN_DATES = 20;
const TOWN_DAYS = 60;
const TOWN_MONTHS = 6;
/** Hours at which common programs take the sun's position, besides the moment of the event itself. */
const LOCAL = { fajr: 5, sunrise: 6, dhuhr: 12, asr: 13, maghrib: 18, isha: 18 };
const FORMULAS = [undefined, 'brief', 'exact'];
/** Every way to take the sun: when ('noon' and 'midnight': by the clock), by which formula, whether with the equation of time of noon, and for Asr also whether the shadow is measured at noon. */
const SUNS = [undefined, { utc: 0 }, { utc: 18 }, { utc: 24 }, { utc: 30 }, 'local', { local: 12 }, { local: 24 }, 'noon', 'midnight'].flatMap((hour) =>
	[undefined, 'noon'].flatMap((equation) => FORMULAS.map((formula) => ({ hour, formula, equation })))
);
/** One week in five is left out of the fit in turn, to be scored by settings that have not seen it. */
const FOLDS = 5;
/** Largest change of an angle and of a latitude, degrees. */
const REACH = 0.8;
/** Rules that differ inside one method. Kazakhstan's own calculator adds 5 minutes from 48° N and 3 south of it. */
const NORTH = { kazakhstan: { latitude: 48, minutes: 2 } };
/** Tatarstan's rounding and Kazakhstan's margins differ since 2026; only the current practice is fitted. */
const SINCE = { tatarstan: '2026-01-01', kazakhstan: '2026-01-01' };
/** Authorities that print one table every year: the year whose sun it follows, found by trying them all. */
const YEAR = { iraq: 2021, bosnia: 1954, kuwait: 1949, 'libya-awqaf': 1954, 'awqaf-quds': 1972, 'qmi-azerbaijan': 2016 };
/** Singapore's Maghrib is a minute later in Ramadan. */
const RAMADAN = { muis: 1 };
/**
 * Wifaq's Fajr is never before the middle of the night, its Isha never after a seventh of the night to come.
 * Tatarstan's Isha leaves the angle for fixed minutes a day later than 18° would.
 */
const NIGHT = {
	tatarstan: [
		{ kind: 'fixed_minutes', anchor: 'sunrise', minutes: -120, prayers: 'fajr' },
		{ kind: 'fixed_minutes', anchor: 'sunset', minutes: 90, triggerAngle: 17.9, prayers: 'isha' }
	],
	'wifaq-ul-ulama': [
		{ kind: 'night_fraction', fraction: 1 / 7, night: 'coming', prayers: 'isha' },
		{ kind: 'night_fraction', fraction: 0.5, night: 'coming', prayers: 'fajr' }
	]
};

/** Slips seen in the Dhuhr of whole groups of tables: a wave over half or a quarter of the sun's year. */
const WAVES = [
	{ minutes: 0.28, from: 0, to: 180 },
	{ minutes: -0.44, from: 180, to: 270 },
	{ minutes: -0.2, from: 180, to: 360, phase: 45 }
];
/** The same slips where they are in every prayer of a town. */
const SHARED_WAVES = [-0.3, -0.36, -0.42, -0.48].map((minutes) => ({ minutes, from: 180, to: 272, all: true }));
/** Towns whose table is another town's plus whole minutes that change with the lunar month (Kedah, from Alor Setar). */
const MONTHLY = {
	jakim: {
		base: [6.12104, 100.36014],
		towns: [[5.58822, 100.37085], [5.6, 100.65], [5.36499, 100.56177], [6.32649, 99.8432]]
	}
};
/** Hours UT for Asr's noon shadow, declination and equation of time: a few programs take each from another moment. */
function asrHoursAt(lng) {
	const noon = Math.round(12 - lng / 15);
	const asr = noon + 3;
	const days = [0, noon, asr, 24, noon + 24];
	return [0, noon, asr, noon + 13].flatMap((shadow) => days.flatMap((decl) => days.map((equation) => [shadow, decl, equation])));
}

const wrap = (x) => ((((x + 720) % 1440) + 1440) % 1440) - 720;
const round = (x, digits = 2) => Math.round(x * 10 ** digits) / 10 ** digits;

const eventOf = (version, p) => (p === 'maghrib' && version.maghribAngle === undefined ? 'sunset' : p);
const inMinute = (e, margin) => Math.floor(e + margin + 0.5) === 0;

/**
 * How well one margin serves these errors. Every hit counts 1, but less within 0.04 minutes of the edge of its minute:
 * so the fit settles in the middle of the settings that work, where days it has not seen fall right as well.
 */
const EDGE = 0.02;
function serve(errors, near) {
	const s = Float64Array.from(errors).sort();
	let hits = 0;
	let middle = 0;
	for (let i = 0, j = 0; i < s.length; i++) {
		while (j < s.length && s[j] < s[i] + 1) j++;
		if (j - i > hits) [hits, middle] = [j - i, (s[i] + s[j - 1]) / 2];
	}
	let best = { score: -1, margin: 0 };
	for (let d = -near; d <= near; d++) {
		const centre = middle + d * 0.02;
		let score = 0;
		for (const e of s) {
			const inside = (0.5 + EDGE - Math.abs(e - centre)) / (2 * EDGE);
			score += inside >= 1 ? 1 : inside > 0 ? inside : 0;
		}
		if (score > best.score) best = { score, margin: -centre };
	}
	best.hits = hits;
	return best;
}

const hijriMonth = new Intl.DateTimeFormat('en-US-u-ca-islamic-umalqura-nu-latn', { month: 'numeric', timeZone: 'UTC' });
const isRamadan = (date) => hijriMonth.formatToParts(Date.parse(date)).find((x) => x.type === 'month').value === '9';
const special = (method) =>
	Object.fromEntries(
		Object.entries({
			year: YEAR[method],
			maghribRamadanMinutes: RAMADAN[method],
			north: NORTH[method],
			nightRule: NIGHT[method]
		}).filter(([, value]) => value !== undefined)
	);

/** The version with one way of taking the sun, an angle change and a latitude for one prayer, and no margins. */
function tuningFor(method, version, base, p, sun, angle, latitude) {
	const event = eventOf(version, p);
	const v = { ...version, ...special(method), ...base };
	v.sunAt = { ...base?.sunAt };
	v.altitudes = { ...base?.altitudes };
	v.latitudes = { ...base?.latitudes };
	if (sun.hour || sun.formula || sun.equation)
		v.sunAt[event] = {
			...(sun.hour === 'local' ? { local: LOCAL[p] } : sun.hour),
			...(sun.formula ? { formula: sun.formula } : {}),
			...(sun.equation && p !== 'dhuhr' ? { equation: sun.equation } : {})
		};
	else delete v.sunAt[event];
	if (angle) v.altitudes[event] = angle;
	else delete v.altitudes[event];
	if (latitude !== undefined) v.latitudes[event] = latitude;
	if (p === 'asr') v.asrShadow = sun.noonShadow ? 'noon' : undefined;
	for (const q of PRAYERS) v[`${q}SafetyMinutes`] = 0;
	return v;
}

/** Calculated minus published for one prayer, or for all, on the given days of a town. */
function errorsOf(tuned, town, days, only) {
	const out = Object.fromEntries((only ? [only] : PRAYERS).map((p) => [p, new Float64Array(days.length).fill(NaN)]));
	days.forEach((c, k) => {
		let times;
		try {
			times = compute(tuned, c.day, town.lat, town.lng, {
				offset: c.off,
				asr: c.asr,
				ramadan: c.ram,
				highLatitude: tuned.nightRule ?? c.hl,
				elevation: c.el
			});
		} catch {
			return;
		}
		for (const p in out) if (c.t[p] !== undefined && times[p] !== undefined) out[p][k] = wrap(times[p] - c.t[p]);
	});
	return only ? out[only] : out;
}
const known = (errors) => errors.filter((e) => !Number.isNaN(e));
const half = (c) => Math.floor(c.day / 14) % 2;

/** Errors near a setting as a quadratic of the angle and latitude changes: far quicker than the engine itself. */
function around(errorsAt, angle, latitude) {
	const h = 0.2;
	const [o, ap, am, lp, lm, al] = [[0, 0], [h, 0], [-h, 0], [0, h], [0, -h], [h, h]].map(([a, l]) => errorsAt(angle + a, latitude + l));
	const rows = [...o.keys()].filter((k) => ![o, ap, am, lp, lm, al].some((e) => Number.isNaN(e[k])));
	const c = rows.map((k) => [
		o[k],
		(ap[k] - am[k]) / (2 * h),
		(lp[k] - lm[k]) / (2 * h),
		(ap[k] - 2 * o[k] + am[k]) / (2 * h * h),
		(lp[k] - 2 * o[k] + lm[k]) / (2 * h * h),
		(al[k] - ap[k] - lp[k] + o[k]) / (h * h)
	]);
	return (a, l) => {
		const x = a - angle;
		const y = l - latitude;
		return c.map((q) => q[0] + x * (q[1] + x * q[3] + y * q[5]) + y * (q[2] + y * q[4]));
	};
}
const NOWHERE = { angle: 0, latitude: 0 };
/** What a departure from the expected angle and latitude has to earn: half a time each, and more the larger it is. */
const cost = (a, l, n, from = NOWHERE) => {
	const x = Math.abs(a - from.angle);
	const y = Math.abs(l - from.latitude);
	return (x ? 0.5 : 0) + (y ? 0.5 : 0) + n * (PULL_A * x + PULL_L * y);
};
const PULL_A = 0.02;
const PULL_L = 0.05;

/** The angle and latitude change that serve one prayer of one town best. */
function search(errorsAt, mayAngle, mayLatitude, rounds, from = NOWHERE) {
	const start = { angle: mayAngle ? from.angle : 0, latitude: mayLatitude ? from.latitude : 0 };
	const plain = known(errorsAt(start.angle, start.latitude));
	const n = plain.length;
	let best = { ...start, n, ...serve(plain, 8) };
	best.value = best.score;
	if (n < MIN_DATES || !(mayAngle || mayLatitude)) return best;
	for (let round = 0; round < rounds; round++) {
		const model = around(errorsAt, best.angle, best.latitude);
		const value = (a, l) =>
			Math.abs(a) > REACH || Math.abs(l) > REACH ? -Infinity : serve(model(a, l), 0).score - cost(a, l, n, start);
		let at = { a: best.angle, l: best.latitude, value: value(best.angle, best.latitude) };
		const consider = (a, l) => {
			const v = value(a, l);
			if (v <= at.value) return false;
			at = { a, l, value: v };
			return true;
		};
		if (round === 0)
			for (let i = mayAngle ? -6 : 0; i <= (mayAngle ? 6 : 0); i++)
				for (let j = mayLatitude ? -6 : 0; j <= (mayLatitude ? 6 : 0); j++) consider(start.angle + i * 0.1, start.latitude + j * 0.1);
		for (let step = 0.06; step > 0.002; ) {
			const x = mayAngle ? step : 0;
			const y = mayLatitude ? step : 0;
			const { a, l } = at;
			const moved = [[1, 0], [-1, 0], [0, 1], [0, -1], [1, 1], [-1, -1], [1, -1], [-1, 1]].some(([i, j]) => consider(a + i * x, l + j * y));
			if (!moved) step /= 2;
		}
		const [angle, latitude] = [round3(at.a), round3(at.l)];
		if (angle === best.angle && latitude === best.latitude) break;
		const real = serve(known(errorsAt(angle, latitude)), 8);
		const v = real.score - cost(angle, latitude, n, start);
		if (v <= best.value) break;
		best = { angle, latitude, n, ...real, value: v };
	}
	return best;
}
const round3 = (x) => round(x, 3);

function fitMethod({ method, index, towns, fold }) {
	const version = METHODS[method][index];
	const daily = version.sunPosition === 'daily_0h_ut';
	const clock = { noon: { utc: 12 - towns[0].days[0].off }, midnight: { utc: 24 - towns[0].days[0].off } };
	const suns = SUNS.filter((s) => !(daily && !s.hour && (s.formula || s.equation))).map((s) => (clock[s.hour] ? { ...s, hour: clock[s.hour] } : s));
	const sunsOf = (p) => (p === 'asr' ? [...suns, ...suns.map((s) => ({ ...s, noonShadow: true }))] : suns);
	const byAngle = (p) => p !== 'dhuhr' && !(p === 'isha' && version.ishaAngle === undefined) && !(p === 'fajr' && version.fajrAngle === undefined);
	const errorsFor = (town, days, p, base, sun) => (angle, latitude) =>
		errorsOf(tuningFor(method, version, base, p, sun, angle, latitude ? town.lat + latitude : undefined), town, days, p);

	/** One town, one prayer, one sun: what the best angle and latitude reach. Reused by every fit on the same days. */
	const trials = new Map();
	const trial = (town, part, p, k) => {
		const key = `${town.lat} ${town.lng} ${part.name} ${p} ${k}`;
		if (!trials.has(key)) {
			const days = town.days.filter(part.use);
			trials.set(key, search(errorsFor(town, days, p, undefined, sunsOf(p)[k]), byAngle(p) && (town.long || towns.length === 1), byAngle(p) && town.full, 1));
		}
		return trials.get(key);
	};

	/** The later or earlier of two latitudes, where that is clearly closer in both halves of the days than one. */
	function twoPoints(town, days, p, base, sun, one) {
		if (!town.full || !byAngle(p) || one.hits >= 0.975 * one.n) return undefined;
		const errorsAt = errorsFor(town, days, p, base, sun);
		const angle = one.general;
		const model = around(errorsAt, angle, 0);
		const steps = Array.from({ length: 17 }, (_, k) => round((k - 8) / 10));
		const tables = new Map(steps.map((l) => [l, model(angle, l)]));
		let best = { score: one.score + 0.015 * one.n };
		for (const keep of ['later', 'earlier']) {
			const f = keep === 'later' ? Math.max : Math.min;
			const joined = (a, b, minutes) => a.map((x, k) => f(x, b[k] + minutes));
			let top = { score: 0 };
			for (const i of steps)
				for (const j of steps)
					if (i < j)
						for (let minutes = -4; minutes <= 4; minutes++) {
							const { score } = serve(joined(tables.get(i), tables.get(j), minutes), 0);
							if (score > top.score) top = { i, j, minutes, score };
						}
			for (let step = 0.05; step > 0.004; ) {
				const { i, j, minutes } = top;
				let moved = false;
				for (const [x, y, z] of [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1], [1, 1, 0], [-1, -1, 0]]) {
					const [a, b, m] = [i + x * step, j + y * step, minutes + z * step * 5];
					if (Math.abs(a) > REACH || Math.abs(b) > REACH) continue;
					const { score } = serve(joined(model(angle, a), model(angle, b), m), 0);
					if (score > top.score) [top, moved] = [{ i: a, j: b, minutes: m, score }, true];
				}
				if (!moved) step /= 2;
			}
			if (top.score <= best.score) continue;
			const [a, b, minutes] = [round(top.i), round(top.j), round(top.minutes)];
			const [ea, eb] = [errorsAt(angle, a || 1e-9), errorsAt(angle, b || 1e-9)];
			const both = joined(ea, eb, minutes);
			const real = serve(known(both), 8);
			// The setting must beat the single point in each half, not only on the whole.
			const single = errorsAt(one.angle, one.latitude);
			const better = [0, 1].every((h) => {
				const hits = (e, margin) => e.filter((x, k) => half(days[k]) === h && inMinute(x, margin)).length;
				return hits(both, real.margin) > hits(single, one.margin) + 1;
			});
			if (better && real.score > best.score) best = { ...real, a, b, minutes, keep, angle };
		}
		return best.keep ? best : undefined;
	}

	/** The base with a slip of the program added for Dhuhr or Asr, where that is clearly closer in both halves of the days. */
	function withSlip(town, days, p, base, sun, angle, latitude) {
		if (!town.own || (p !== 'dhuhr' && p !== 'asr')) return base;
		const key = p === 'asr' ? 'asrHours' : 'noonWave';
		const serveAt = (option, a = angle, l = latitude) => {
			const e = errorsFor(town, days, p, option ? { ...base, [key]: option } : base, sun)(a, l);
			return { e, ...serve(known(e), 0) };
		};
		// The town's latitude is known from its other prayers; the best few are then tried close to it as well.
		const from = serveAt();
		const n = known(from.e).length;
		const near = (option) => {
			let best;
			for (const l of latitude ? [-0.06, -0.03, 0, 0.03, 0.06] : [0]) {
				const s = serveAt(option, angle, latitude + l);
				if (!best || s.score > best.score) best = s;
			}
			return best;
		};
		const single = near();
		const top = (p === 'asr' ? asrHoursAt(town.lng) : WAVES)
			.map((option) => ({ option, score: serveAt(option).score }))
			.sort((a, b) => b.score - a.score)
			.slice(0, 4)
			.map(({ option }) => ({ option, ...near(option) }))
			.sort((a, b) => b.score - a.score)[0];
		if (top.score <= single.score + 2 + 0.01 * n) return base;
		const better = [0, 1].every((h) => {
			const hits = ({ e, margin }) => e.filter((x, k) => half(days[k]) === h && inMinute(x, margin)).length;
			return hits(top) > hits(single);
		});
		return better ? { ...base, [key]: top.option } : base;
	}
	/** The latitude and minutes per prayer that give a town's whole-minute differences from its base town. */
	function monthlyFrom(town, base, use) {
		const { fajrAngle, ishaAngle, ishaMinutes } = version;
		const cache = new Map();
		const times = (day, lat) => {
			const key = `${day} ${lat}`;
			if (!cache.has(key)) cache.set(key, compute({ fajrAngle, ishaAngle, ishaMinutes }, day, lat, base.lng, { offset: town.days[0].off }));
			return cache.get(key);
		};
		const printed = new Map(base.days.map((c) => [c.day, c.t]));
		const result = { lat: base.lat, lng: base.lng, latitudes: {}, minutes: {} };
		for (const p of PRAYERS) {
			const seen = new Map();
			for (const c of town.days) {
				const from = printed.get(c.day);
				if (!use(c) || !from) continue;
				const key = `${monthMiddle(c.day)} ${c.t[p] - from[p]}`;
				seen.set(key, (seen.get(key) ?? 0) + 1);
			}
			const months = [...seen].map(([key, n]) => [...key.split(' ').map(Number), n]);
			let top = { hits: -1, all: [] };
			for (let i = p === 'dhuhr' ? 0 : -60; i <= (p === 'dhuhr' ? 0 : 60); i++) {
				const lat = round(town.lat + i / 100);
				const gaps = months.map(([middle, , n]) => [times(middle, lat)[p] - times(middle, base.lat)[p], n]);
				for (let k = -200; k <= 200; k++) {
					let hits = 0;
					gaps.forEach(([gap, n], m) => (hits += Math.round(gap + k / 50) === months[m][1] ? n : 0));
					if (hits > top.hits) top = { hits, all: [] };
					if (hits === top.hits) top.all.push([lat, k / 50]);
				}
			}
			// The middle of the settings that serve equally well.
			const [lat] = top.all[top.all.length >> 1];
			const same = top.all.filter((x) => x[0] === lat);
			if (p !== 'dhuhr') result.latitudes[eventOf(version, p)] = lat;
			result.minutes[p] = same[same.length >> 1][1];
		}
		return result;
	}
	const keepSlip = (target, base) => {
		for (const key of ['asrHours', 'noonWave']) if (base[key]) target[key] = base[key];
	};

	function fit(list, part, generalOnly = false) {
		const general = special(method);
		const chosen = {};
		const totals = {};
		for (const p of PRAYERS) {
			const dates = new Set(list.flatMap((t) => t.days.filter((c) => c.t[p] !== undefined && part.use(c)).map((c) => c.d)));
			if (dates.size < MIN_DATES) continue;
			totals[p] = sunsOf(p).map((_, k) => list.reduce((sum, t) => sum + Math.max(0, trial(t, part, p, k).value), 0));
			totals[p].n = list.reduce((sum, t) => sum + trial(t, part, p, 0).n, 0);
		}
		// One program computes all prayers with one sun; a prayer departs from it only for a clear gain.
		const best = (p, k) => (p === 'asr' && totals[p][k + suns.length] > totals[p][k] + 1 + 0.003 * totals[p].n ? k + suns.length : k);
		const joint = suns.map((_, k) => Object.keys(totals).reduce((sum, p) => sum + totals[p][best(p, k)], 0));
		let shared = 0;
		joint.forEach((v, k) => {
			if (v > joint[shared] + 2) shared = k;
		});
		for (const p in totals) {
			let k = best(p, shared);
			suns.forEach((_, j) => {
				if (totals[p][best(p, j)] > totals[p][k] && totals[p][best(p, j)] > totals[p][best(p, shared)] + 1.5 + 0.01 * totals[p].n) k = best(p, j);
			});
			chosen[p] = sunsOf(p)[k];
		}
		// The night, and with it any cap on twilight, hangs on sunrise and sunset: they come first.
		const order = ['sunrise', 'maghrib', 'dhuhr', 'asr', 'fajr', 'isha'].filter((p) => chosen[p]);
		const write = (target, base, p, sun, angle, latitude) => {
			const v = tuningFor(method, version, base, p, sun, angle, latitude);
			for (const key of ['sunAt', 'altitudes', 'latitudes']) if (Object.keys(v[key]).length) target[key] = v[key];
			if (p === 'asr' && sun.noonShadow) target.asrShadow = 'noon';
		};
		for (const p of order) {
			const days = list.map((t) => t.days.filter(part.use));
			if (list.length === 1) keepSlip(general, withSlip(list[0], days[0], p, general, chosen[p], 0, 0));
			const pooled = (angle) => list.flatMap((t, k) => [...known(errorsFor(t, days[k], p, general, chosen[p])(angle, 0))]);
			let top = { angle: 0, ...serve(pooled(0), 8) };
			const n = pooled(0).length;
			if (byAngle(p))
				for (const step of [0.1, 0.02, 0.005]) {
					const middle = top.angle;
					for (let i = -6; i <= 6; i++) {
						const angle = round3(middle + i * step);
						if (Math.abs(angle) > REACH) continue;
						const s = serve(pooled(angle), 8);
						if (s.score - cost(angle, 0, n) > top.score - cost(top.angle, 0, n)) top = { angle, ...s };
					}
				}
			write(general, general, p, chosen[p], top.angle);
			general[`${p}SafetyMinutes`] = round(top.margin);
		}
		// An Isha fixed after sunset moves together with Maghrib, so the interval stays what the authority says.
		const follow = (t) => {
			if (version.ishaMinutes !== undefined && t.maghribSafetyMinutes !== undefined)
				t.ishaSafetyMinutes = round((version.ishaSafetyMinutes ?? 0) + t.maghribSafetyMinutes - (version.maghribSafetyMinutes ?? 0));
		};
		if (general.ishaSafetyMinutes === undefined) follow(general);

		if (generalOnly) return { general };
		const separate = list.filter((t) => (t.own && list.length > 1) || t.full);
		const middle = (values) => values.sort((a, b) => a - b)[values.length >> 1];
		// A first pass, each prayer by itself, shows the angles the towns share and the one point each town stands for.
		const first = separate.map((town) =>
			Object.fromEntries(
				order.filter(byAngle).map((p) => [p, search(errorsFor(town, town.days.filter(part.use), p, general, chosen[p]), town.long, town.full, 2)])
			)
		);
		const common = Object.fromEntries(order.filter(byAngle).map((p) => [p, first.length > 2 ? middle(first.map((f) => f[p].angle)) : 0]));
		const ownOf = (town, k, wave) => {
			const found = {};
			if (general.sunAt) found.sunAt = general.sunAt;
			keepSlip(found, wave ? { noonWave: wave } : general);
			const days = town.days.filter(part.use);
			const latitude = town.full ? middle(Object.values(first[k]).map((f) => f.latitude)) : 0;
			const rule = score(general, undefined, town, part.use);
			let gain = 0;
			let hits = 0;
			let total = 0;
			for (const p of order) {
				const sun = chosen[p];
				if (!wave || p !== 'dhuhr') keepSlip(found, withSlip(town, days, p, found, sun, common[p] ?? 0, latitude));
				const one = search(errorsFor(town, days, p, found, sun), byAngle(p) && town.long, byAngle(p) && town.full, 3, { angle: common[p] ?? 0, latitude });
				if (one.n < MIN_DATES) {
					// The general margin stays, so the angle it was fitted with stays too.
					const event = eventOf(version, p);
					if (general.altitudes?.[event] !== undefined) (found.altitudes ??= {})[event] = general.altitudes[event];
					continue;
				}
				one.general = common[p] ?? 0;
				const two = twoPoints(town, days, p, found, sun, one);
				if (two) {
					write(found, found, p, sun, two.angle, round(town.lat + two.a));
					(found.second ??= {})[eventOf(version, p)] = { latitude: round(town.lat + two.b), minutes: two.minutes, keep: two.keep };
				} else write(found, found, p, sun, one.angle, one.latitude ? round3(town.lat + one.latitude) : undefined);
				found[`${p}SafetyMinutes`] = round((two ?? one).margin);
				gain += (two ?? one).hits - (rule[p]?.[0] ?? 0);
				hits += (two ?? one).hits;
				total += one.n;
			}
			// Where the general rule already serves the town, settings of its own would only follow the noise.
			if (gain <= Math.max(3, 0.005 * Object.values(rule).reduce((n, x) => n + x[1], 0))) return { hits, total };
			if (general.altitudes) found.altitudes ??= {};
			if (JSON.stringify(found.sunAt) === JSON.stringify(general.sunAt)) delete found.sunAt;
			if (version.ishaMinutes !== undefined) follow(found);
			return { hits, total, entry: { lat: town.lat, lng: town.lng, ...found } };
		};
		const at = ([lat, lng]) => (t) => t.lat === lat && t.lng === lng;
		const monthly = MONTHLY[method];
		const own = separate.map((town, k) => {
			if (monthly?.towns.some((place) => at(place)(town))) return undefined;
			let best = ownOf(town, k);
			if (town.full && best.hits < 0.97 * best.total)
				for (const wave of SHARED_WAVES) {
					const other = ownOf(town, k, wave);
					if (other.entry && other.hits > best.hits + 0.01 * best.total) best = other;
				}
			return best.entry;
		}).filter(Boolean);
		const base = monthly && list.find(at(monthly.base));
		const baseOwn = own.find((t) => base && t.lat === base.lat && t.lng === base.lng);
		if (baseOwn)
			for (const place of monthly.towns) {
				const town = list.find(at(place));
				if (town) own.push({ ...baseOwn, lat: town.lat, lng: town.lng, monthly: monthlyFrom(town, base, part.use) });
			}
		return { general, own };
	}

	function score(general, own, town, use) {
		const mine = own?.find((o) => o.lat === town.lat && o.lng === town.lng);
		const tuned = { ...version, ...general, ...mine };
		const margins = {};
		for (const p of PRAYERS) {
			margins[p] = tuned[`${p}SafetyMinutes`];
			tuned[`${p}SafetyMinutes`] = 0;
		}
		const errors = errorsOf(tuned, town, town.days.filter(use));
		const out = {};
		for (const p of PRAYERS) {
			if (general[`${p}SafetyMinutes`] === undefined) continue;
			const e = known(errors[p]);
			out[p] = [e.filter((x) => inMinute(x, margins[p])).length, e.length];
		}
		return out;
	}

	const all = { name: 'all', use: () => true };
	const result = { method, index, weeks: {}, general: {}, places: {}, fitted: {}, towns: towns.length };
	if (fold !== undefined) {
		const unseen = (c) => Math.floor(c.day / 7) % FOLDS === fold;
		const f = fit(towns, { name: `weeks ${fold}`, use: (c) => !unseen(c) });
		for (const town of towns) {
			add(result.weeks, score(f.general, f.own, town, unseen));
			add(result.general, score(f.general, undefined, town, unseen));
		}
		return result;
	}
	result.final = fit(towns, all);
	for (const town of towns) add(result.fitted, score(result.final.general, result.final.own, town, all.use));
	// Each town in turn is left out, or a tenth of them where there are many.
	const groups = Math.min(10, towns.length);
	if (groups > 1)
		for (let g = 0; g < groups; g++) {
			const f = fit(towns.filter((_, k) => k % groups !== g), all, true);
			towns.forEach((town, k) => k % groups === g && add(result.places, score(f.general, undefined, town, all.use)));
		}
	return result;
}

const add = (to, from) => {
	for (const [p, [a, b]] of Object.entries(from)) {
		to[p] ??= [0, 0];
		to[p][0] += a;
		to[p][1] += b;
	}
};

if (!isMainThread) {
	parentPort.on('message', (job) => parentPort.postMessage(fitMethod(job)));
} else {
	const jobs = new Map();
	for (const c of JSON.parse(readFileSync(process.argv[2], 'utf8'))) {
		const method = c.m.replaceAll('_', '-');
		if (c.d < (SINCE[method] ?? '')) continue;
		const key = `${method} ${c.i}`;
		if (!jobs.has(key)) jobs.set(key, { method, index: c.i, towns: new Map() });
		const { towns } = jobs.get(key);
		const place = `${c.lat} ${c.lon}`;
		if (!towns.has(place)) towns.set(place, { lat: c.lat, lng: c.lon, days: [] });
		towns.get(place).days.push({ ...c, day: Date.parse(c.d) / 864e5, ram: RAMADAN[method] ? isRamadan(c.d) : c.ram });
	}
	const parts = [undefined, ...Array.from({ length: FOLDS }, (_, k) => k)];
	const queue = [...jobs.values()].flatMap((j) => {
		const towns = [...j.towns.values()];
		return parts.map((fold) => ({ ...j, towns, fold }));
	});
	for (const { towns } of queue)
		for (const t of towns)
			[t.own, t.long] = [TOWN_DATES, TOWN_DAYS].map((n) => t.days.length >= n);
	for (const { towns } of queue)
		for (const t of towns)
			t.full = t.long && new Set(t.days.map((c) => c.d.slice(5, 7))).size >= TOWN_MONTHS;
	const size = (j) => j.towns.reduce((n, t) => n + t.days.length, 0);
	queue.sort((a, b) => size(b) - size(a));
	const order = [...jobs.keys()];
	const results = new Map();
	await Promise.all(
		Array.from({ length: Math.max(1, Math.min(8, availableParallelism() - 3)) }, async () => {
			const worker = new Worker(new URL(import.meta.url), { workerData });
			worker.setMaxListeners(0);
			for (let job; (job = queue.shift()); ) {
				const result = await new Promise((resolve, reject) => {
					worker.once('message', resolve);
					worker.once('error', reject);
					worker.postMessage(job);
				});
				const key = `${result.method} ${result.index}`;
				const known = results.get(key);
				if (known) {
					known.final ??= result.final;
					for (const k of ['weeks', 'general', 'places', 'fitted']) add(known[k], result[k]);
				} else results.set(key, result);
			}
			await worker.terminate();
		})
	);

	const sum = (r) => Object.values(r).reduce(([a, b], [x, y]) => [a + x, b + y], [0, 0]);
	const percent = ([a, b]) => (b ? ((100 * a) / b).toFixed(1) : '-').padStart(5);
	const totals = { weeks: [0, 0], general: [0, 0], places: [0, 0], fitted: [0, 0] };
	const out = {};
	console.log('method                 towns  unseen weeks (without town settings)  unseen towns  all | unseen weeks by prayer');
	for (const key of order) {
		const r = results.get(key);
		for (const k in totals) {
			const [a, b] = sum(r[k]);
			totals[k][0] += a;
			totals[k][1] += b;
		}
		const { towns: _, ...shared } = r.final.general;
		console.log(
			`${r.method.padEnd(24)} ${String(r.towns).padStart(2)}  ${percent(sum(r.weeks))} (${percent(sum(r.general))})  ${percent(sum(r.places))}  ${percent(sum(r.fitted))} | ${Object.entries(r.weeks).map(([p, x]) => `${p} ${percent(x).trim()}`).join(' ')} | ${[...new Set(Object.values(shared.sunAt ?? {}).map((s) => JSON.stringify(s)))].join(' ')} ${shared.asrShadow ?? ''} ${JSON.stringify(shared.altitudes ?? {})}`
		);
		const entry = r.final.own.length ? { ...shared, towns: r.final.own } : shared;
		(out[r.method] ??= METHODS[r.method].map(() => ({})))[r.index] = entry;
	}
	for (const k in totals) console.log(k.padEnd(8), percent(totals[k]), 'of', totals[k][1]);

	if (!process.argv.includes('--dry'))
		writeFileSync(
			new URL('../src/closest.ts', import.meta.url),
			`// Generated by scripts/fit-closest.mjs. Do not edit by hand.
import type { Town, Tuning } from './engine.js';

/** What matches each method's published times most closely, per version in the order of METHODS. */
export const CLOSEST: Record<string, (Tuning & { towns?: Town[] })[]> = ${JSON.stringify(out, null, '\t')};
`
		);
}
