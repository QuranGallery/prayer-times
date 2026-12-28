/**
 * The calculation itself: pure functions, no dependencies. Most callers want `prayerTimes` from the package root.
 *
 * Sun: NOAA's published solar formulas (declination and equation of time). A time is solved by iterating the hour
 * angle at the sun's position for that time, or once at 0h UT for methods that say so. Only what a method version
 * states is applied: a missing margin is 0, a missing rounding is nearest, a missing sunrise altitude is -0.833.
 */

const D2R = Math.PI / 180;

export const NO_SUNRISE = 'the sun does not rise or set that day';

/** Times that begin a prayer: 'safe' rounding never makes them earlier. */
export const STARTS = ['fajr', 'dhuhr', 'asr', 'maghrib', 'isha'] as const;
/** Times that end something: 'safe' rounding never makes them later. */
export const ENDS = ['imsak', 'suhoorEnd', 'sunrise', 'sunset'] as const;

export type TimeName = (typeof STARTS)[number] | (typeof ENDS)[number];
export type Times = Partial<Record<TimeName, number>>;
export type Rounding = 'nearest' | 'up' | 'down' | 'safe' | 'none';

/** The parameters of a method. Angles are degrees below the horizon; safety minutes are added to the result. */
export interface MethodParameters {
	fajrAngle?: number;
	ishaAngle?: number;
	/** Isha as minutes after sunset; used when there is no ishaAngle. */
	ishaMinutes?: number;
	/** Replaces ishaMinutes in Ramadan. */
	ishaRamadanMinutes?: number;
	maghribAngle?: number;
	/** Maghrib as minutes after sunset; default 0. */
	maghribMinutes?: number;
	fajrSafetyMinutes?: number;
	sunriseSafetyMinutes?: number;
	dhuhrSafetyMinutes?: number;
	asrSafetyMinutes?: number;
	maghribSafetyMinutes?: number;
	ishaSafetyMinutes?: number;
	rounding?: Rounding;
	seasonalRule?: 'moonsighting_committee';
	shafaq?: 'general' | 'ahmer' | 'abyad';
	/** Altitude of the sun's centre at sunrise and sunset, degrees; default -0.833. */
	sunriseAltitude?: number;
	/** Lower the horizon for the place's elevation. */
	elevationCorrection?: boolean;
	/** 'daily_0h_ut' solves the day with the sun's position at 0h UT; 'instant' (default) at the time itself. */
	sunPosition?: 'instant' | 'daily_0h_ut';
}

export interface MethodVersion extends MethodParameters {
	/** First day in force, 'YYYY-MM-DD'; absent = since before our records. */
	from?: string;
	/** First day no longer in force; absent = current. */
	until?: string;
}

export interface HighLatitudeStep {
	kind: string;
	fraction?: number;
	anchor?: string;
	minutes?: number;
	triggerAngle?: number;
	prayers: string;
	/** 'MM-DD', inclusive; may wrap the year. */
	appliesFrom?: string;
	appliesUntil?: string;
}

export interface ComputeOptions {
	/** The place's UTC offset that day, in hours. */
	offset: number;
	asr?: string;
	ramadan?: boolean;
	highLatitude?: readonly HighLatitudeStep[];
	/** Metres above sea level. */
	elevation?: number | null;
	imsakMinutes?: number | null;
}

const DAY_MS = 86_400_000;
/** Julian Day of 1970-01-01T00:00Z. */
const UNIX_EPOCH_JD = 2440587.5;

/** Modulo whose result takes the sign of the divisor. */
const mod = (x: number, w: number) => ((x % w) + w) % w;

/** Fail loudly on a missing parameter instead of computing with null. */
function need(x: number | undefined, what: string): number {
	if (x === undefined) throw new TypeError(`missing value: ${what}`);
	return x;
}

/** [declination degrees, equation of time minutes] at Julian Day j. */
export function sun(j: number): [number, number] {
	const t = (j - 2451545.0) / 36525.0;
	const l0 = mod(280.46646 + t * (36000.76983 + t * 0.0003032), 360.0);
	const m = (357.52911 + t * (35999.05029 - 0.0001537 * t)) * D2R;
	const e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t);
	const c =
		Math.sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t)) +
		Math.sin(2 * m) * (0.019993 - 0.000101 * t) +
		Math.sin(3 * m) * 0.000289;
	const omega = (125.04 - 1934.136 * t) * D2R;
	const lam = (l0 + c - 0.00569 - 0.00478 * Math.sin(omega)) * D2R;
	const eps =
		(23.0 +
			(26.0 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60.0) / 60.0 +
			0.00256 * Math.cos(omega)) *
		D2R;
	const decl = Math.asin(Math.sin(eps) * Math.sin(lam)) / D2R;
	const y = Math.tan(eps / 2) ** 2;
	const l = l0 * D2R;
	const eot =
		(4 / D2R) *
		(y * Math.sin(2 * l) -
			2 * e * Math.sin(m) +
			4 * e * y * Math.sin(m) * Math.cos(2 * l) -
			0.5 * y * y * Math.sin(4 * l) -
			1.25 * e * e * Math.sin(2 * m));
	return [decl, eot];
}

/** [declination, equation of time] at an hour (UT) of one day. */
type SunAt = (ut: number) => [number, number];
/** UT hours of an event, or null where the sun never gets there. */
type Solve = (altitude: number | ((decl: number) => number), morning: boolean) => number | null;

/**
 * The sun through one UT day. The full formula runs at four hours; a cubic through them gives any other hour of
 * -12..36 h to better than 1e-6 minutes, several times faster than running the formula at every step.
 */
function sunOfDay(day: number): SunAt {
	const j = day + UNIX_EPOCH_JD;
	const p = [sun(j - 0.5), sun(j + 1 / 6), sun(j + 5 / 6), sun(j + 1.5)] as const;
	const cubic = (i: 0 | 1) => {
		const [a, b, c, d] = [p[0][i], p[1][i], p[2][i], p[3][i]];
		return [a, b - a, (c - 2 * b + a) / 2, (d - 3 * c + 3 * b - a) / 6] as const;
	};
	const [d0, d1, d2, d3] = cubic(0);
	const [e0, e1, e2, e3] = cubic(1);
	return (ut) => {
		const x = (ut + 12) / 16;
		return [
			d0 + x * (d1 + (x - 1) * (d2 + (x - 2) * d3)),
			e0 + x * (e1 + (x - 1) * (e2 + (x - 2) * e3))
		];
	};
}

let recent: { day: number; at: SunAt } | undefined;

/** Solar transit and an altitude solver for one day at one place. */
function solver(day: number, lat: number, lng: number, atMidnight: boolean) {
	let at: SunAt;
	if (atMidnight) {
		const fixed = sun(day + UNIX_EPOCH_JD);
		at = () => fixed;
	} else {
		// Many places on one day share the sun.
		if (recent?.day !== day) recent = { day, at: sunOfDay(day) };
		at = recent.at;
	}
	const noon = 12 - lng / 15;
	let transit = noon;
	for (let i = 0; i < 4; i++) transit = noon - at(transit)[1] / 60;
	const sinLat = Math.sin(lat * D2R);
	const cosLat = Math.cos(lat * D2R);

	const solve: Solve = (altitude, morning) => {
		let t = transit;
		let sinAlt = typeof altitude === 'number' ? Math.sin(altitude * D2R) : 0;
		for (let i = 0; i < (atMidnight ? 1 : 4); i++) {
			const [decl, eot] = at(t);
			if (typeof altitude === 'function') sinAlt = Math.sin(altitude(decl));
			const x =
				(sinAlt - sinLat * Math.sin(decl * D2R)) / (cosLat * Math.cos(decl * D2R));
			if (!(-1 <= x && x <= 1)) return null;
			const hours = Math.acos(x) / D2R / 15;
			t = noon - eot / 60 + (morning ? -hours : hours);
		}
		return t;
	};
	return { transit, solve };
}

/** The sun's altitude (radians) when a shadow has grown by `factor` times its object since noon. */
const asrAltitude = (lat: number, factor: number) => (decl: number) =>
	Math.atan(1 / (factor + Math.tan(Math.abs(lat - decl) * D2R)));

type Coef = readonly (readonly [number, number])[];
const MC_FAJR: Coef = [
	[75, 28.65],
	[75, 19.44],
	[75, 32.74],
	[75, 48.1]
];
const MC_ISHA: Record<string, Coef> = {
	general: [
		[75, 25.6],
		[75, 2.05],
		[75, -9.21],
		[75, 6.14]
	],
	ahmer: [
		[62, 17.4],
		[62, -7.16],
		[62, 5.12],
		[62, 19.44]
	],
	abyad: [
		[75, 25.6],
		[75, 7.16],
		[75, 36.84],
		[75, 81.84]
	]
};

/**
 * Moonsighting Committee seasonal twilight: [Fajr minutes before sunrise, Isha minutes after sunset].
 * Khalid Shaukat's curves by latitude and days since the winter solstice; see NOTICE for the coefficients.
 */
function mc(lat: number, day: number, shafaq: string | undefined): [number, number | null] {
	const year = new Date(day * DAY_MS).getUTCFullYear();
	const jan1 = new Date(0).setUTCFullYear(year, 0, 1) / DAY_MS;
	const len = new Date(0).setUTCFullYear(year + 1, 0, 1) / DAY_MS - jan1;
	const dayOfYear = day - jan1 + 1;
	let n = lat >= 0 ? dayOfYear + 10 : dayOfYear - (len - 193);
	n = n >= len ? n - len : n < 0 ? n + len : n;

	const curve = (coef: Coef | undefined): number => {
		if (!coef) throw new Error(`unknown shafaq '${shafaq}'`);
		const [a, b, c, e] = coef.map(([k, s]) => k + (s / 55) * Math.abs(lat)) as [
			number,
			number,
			number,
			number
		];
		const pieces: [number, number, number, number][] = [
			[0, 91, a, b],
			[91, 46, b, c],
			[137, 46, c, e],
			[183, 46, e, c],
			[229, 46, c, b]
		];
		for (const [lo, span, x, y] of pieces) {
			if (n < lo + span) return x + ((y - x) / span) * (n - lo);
		}
		return b + ((a - b) / 91) * (n - 275);
	};
	return [curve(MC_FAJR), shafaq ? curve(MC_ISHA[shafaq]) : null];
}

const zoneFormats = new Map<string, Intl.DateTimeFormat>();

function wallClockMs(timeZone: string, instant: number): number {
	let format = zoneFormats.get(timeZone);
	if (!format) {
		format = new Intl.DateTimeFormat('en-US', {
			timeZone,
			hourCycle: 'h23',
			year: 'numeric',
			month: 'numeric',
			day: 'numeric',
			hour: 'numeric',
			minute: 'numeric',
			second: 'numeric'
		});
		zoneFormats.set(timeZone, format);
	}
	const p: Record<string, number> = {};
	for (const { type, value } of format.formatToParts(instant)) p[type] = +value;
	const t = new Date(0);
	t.setUTCFullYear(p.year!, p.month! - 1, p.day!);
	return t.setUTCHours(p.hour!, p.minute!, p.second!, 0);
}

const HOUR_MS = 3_600_000;
const offsets = new Map<string, Map<number, number>>();

/** UTC offset in hours of a zone at 12:00 local time, `day` days after 1970-01-01. */
export function utcOffset(day: number, timeZone: string): number {
	let zone = offsets.get(timeZone);
	if (!zone) {
		if (offsets.size >= 64) offsets.clear();
		offsets.set(timeZone, (zone = new Map()));
	}
	const known = zone.get(day);
	if (known !== undefined) return known;
	const noon = day * DAY_MS + 12 * HOUR_MS;
	const at = (instant: number) => wallClockMs(timeZone, instant) - instant;
	const before = at(noon - 16 * HOUR_MS); // before local noon in every zone
	const after = at(noon + 14 * HOUR_MS); // after local noon in every zone
	// On a day the clocks change, the new offset applies only when noon is unambiguously after the change.
	const changed = before !== after && at(noon - after) === after && at(noon - before) !== before;
	const offset = (changed ? after : before) / HOUR_MS;
	if (zone.size >= 4096) zone.clear();
	zone.set(day, offset);
	return offset;
}

/**
 * Unrounded minutes after local midnight for each time the method defines, `day` days after 1970-01-01. A time the sun
 * never reaches is absent. Throws NO_SUNRISE on a polar day or night.
 */
export function compute(
	v: MethodParameters,
	day: number,
	lat: number,
	lng: number,
	opts: ComputeOptions
): Times {
	const { asr = 'standard', ramadan = false, highLatitude = [], elevation, imsakMinutes } = opts;
	const atMidnight = v.sunPosition === 'daily_0h_ut';
	const { transit, solve } = solver(day, lat, lng, atMidnight);
	const local = (ut: number | null) => (ut === null ? null : (ut + opts.offset) * 60);

	let horizon = v.sunriseAltitude ?? -0.833;
	if (v.elevationCorrection && elevation) horizon -= 0.0347 * Math.sqrt(Math.max(0, elevation));
	const sr = local(solve(horizon, true));
	const ss = local(solve(horizon, false));
	if (sr === null || ss === null) throw new Error(NO_SUNRISE);

	const r: Times = {
		sunrise: sr + (v.sunriseSafetyMinutes ?? 0),
		sunset: ss,
		dhuhr: (transit + opts.offset) * 60 + (v.dhuhrSafetyMinutes ?? 0)
	};
	const as = local(solve(asrAltitude(lat, asr === 'hanafi' ? 2 : 1), false));
	if (as !== null) r.asr = as + (v.asrSafetyMinutes ?? 0);
	const mg =
		v.maghribAngle !== undefined
			? local(solve(-v.maghribAngle, false))
			: ss + (v.maghribMinutes ?? 0);
	if (mg !== null) r.maghrib = mg + (v.maghribSafetyMinutes ?? 0);

	let fj = v.fajrAngle !== undefined ? local(solve(-v.fajrAngle, true)) : null;
	let ish: number | null = null;
	if (v.ishaAngle !== undefined) ish = local(solve(-v.ishaAngle, false));
	else if (v.ishaMinutes !== undefined)
		ish = ss + (ramadan && v.ishaRamadanMinutes ? v.ishaRamadanMinutes : v.ishaMinutes);

	if (v.seasonalRule) {
		if (v.seasonalRule !== 'moonsighting_committee') {
			throw new Error(`seasonalRule ${v.seasonalRule} is not implemented`);
		}
		if (highLatitude.length)
			throw new Error(
				'a high-latitude rule cannot be combined with a seasonal method, which carries its own'
			);
		const night = sr + 1440 - ss;
		const [fm, im] = mc(lat, day, v.shafaq);
		if (Math.abs(lat) >= 55) {
			// 1/7 of the night replaces the angle; still the later Fajr, the earlier Isha
			fj = sr - night / 7;
			ish = v.ishaMinutes !== undefined ? ish : ss + night / 7;
		}
		fj = fj === null ? sr - fm : Math.max(fj, sr - fm);
		if (v.ishaMinutes === undefined) {
			// fixed minutes stand as they are
			const cap = ss + need(im ?? undefined, 'shafaq');
			ish = ish === null ? cap : Math.min(ish, cap);
		}
	}
	for (const rule of highLatitude) {
		const a = rule.appliesFrom;
		const b = rule.appliesUntil;
		if (a !== undefined && b !== undefined) {
			const today = new Date(day * DAY_MS).toISOString().slice(-19, -14); // MM-DD
			if (!(a <= b ? a <= today && today <= b : today >= a || today <= b)) continue;
		}
		if (rule.kind === 'angle_based' || rule.kind === 'night_fraction') {
			// twilight capped at a share of the night
			const night = sr + 1440 - ss;
			for (const [p, ang] of [
				['fajr', v.fajrAngle],
				['isha', v.ishaAngle]
			] as const) {
				if (
					(rule.prayers !== p && rule.prayers !== 'both') ||
					(p === 'isha' && ang === undefined)
				) {
					continue;
				}
				const part =
					(rule.kind === 'angle_based'
						? need(ang, 'angle') / 60
						: need(rule.fraction, 'fraction')) * night;
				if (p === 'fajr' && (fj === null || sr - fj > part)) fj = sr - part;
				if (p === 'isha' && (ish === null || ish - ss > part)) ish = ss + part;
			}
		} else if (rule.kind === 'fixed_minutes') {
			const trigger = rule.triggerAngle ?? v.fajrAngle;
			// Fajr's night ends this morning, Isha's the next.
			const night =
				rule.prayers === 'isha' ? solver(day + 1, lat, lng, atMidnight).solve : solve;
			if (trigger !== undefined && night(-trigger, true) === null) {
				if (rule.prayers === 'fajr' && rule.anchor === 'sunrise') {
					fj = sr + need(rule.minutes, 'minutes');
				} else if (rule.prayers === 'isha' && rule.anchor === 'sunset') {
					ish = ss + need(rule.minutes, 'minutes');
				} else {
					throw new Error(
						`high-latitude rule: anchor ${rule.anchor} is not implemented`
					);
				}
			}
		} else {
			throw new Error(`high-latitude rule kind ${rule.kind} is not implemented`);
		}
	}
	if (fj !== null) {
		const margin = v.fajrSafetyMinutes ?? 0;
		r.fajr = fj + margin;
		if (imsakMinutes !== undefined && imsakMinutes !== null) r.imsak = r.fajr - imsakMinutes;
		r.suhoorEnd = Math.min(r.imsak ?? Infinity, fj + Math.min(0, margin));
	}
	if (ish !== null) r.isha = ish + (v.ishaSafetyMinutes ?? 0);
	return r;
}

/** Whole minutes by the version's rounding; safe = starts up, ends (sunrise, imsak, sunset) down. */
export function roundMin(x: number, prayer: string, rule: Rounding | undefined): number {
	let how = rule || 'nearest';
	if (how === 'none') return x;
	if (how === 'safe') how = (ENDS as readonly string[]).includes(prayer) ? 'down' : 'up';
	if (how === 'up') return Math.ceil(x - 1e-9);
	if (how === 'down') return Math.floor(x + 1e-9);
	return Math.floor(x + 0.5);
}
