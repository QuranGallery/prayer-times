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
	rounding?: string;
	seasonalRule?: string;
	shafaq?: string;
	/** Altitude of the sun's centre at sunrise and sunset, degrees; default -0.833. */
	sunriseAltitude?: number;
	/** Lower the horizon for the place's elevation. */
	elevationCorrection?: boolean;
	/** 'daily_0h_ut' solves the day with the sun's position at 0h UT. */
	sunPosition?: string;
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
	asr?: string;
	ramadan?: boolean;
	highLatitude?: readonly HighLatitudeStep[];
	/** Metres above sea level. */
	elevation?: number | null;
	imsakMinutes?: number | null;
	offset?: number | null;
}

interface Civil {
	y: number;
	m: number;
	d: number;
}

type EventFn = (decl: number, trt: number) => number | null;

const ISO_DATE = /^(\d{4})-(\d{2})-(\d{2})$/;

const isLeap = (y: number) => y % 4 === 0 && (y % 100 !== 0 || y % 400 === 0);
const monthDays = (y: number, m: number) =>
	m === 2 ? (isLeap(y) ? 29 : 28) : [4, 6, 9, 11].includes(m) ? 30 : 31;

function parseDate(date: string): Civil {
	const match = ISO_DATE.exec(date);
	const civil = match ? { y: +match[1]!, m: +match[2]!, d: +match[3]! } : null;
	if (
		!civil ||
		civil.y < 1 ||
		civil.m < 1 ||
		civil.m > 12 ||
		civil.d < 1 ||
		civil.d > monthDays(civil.y, civil.m)
	) {
		throw new Error(`invalid date '${date}': expected YYYY-MM-DD`);
	}
	return civil;
}

function dayOfYear(c: Civil): number {
	let n = c.d;
	for (let m = 1; m < c.m; m++) n += monthDays(c.y, m);
	return n;
}

function nextDay(c: Civil): Civil {
	if (c.d < monthDays(c.y, c.m)) return { y: c.y, m: c.m, d: c.d + 1 };
	return c.m < 12 ? { y: c.y, m: c.m + 1, d: 1 } : { y: c.y + 1, m: 1, d: 1 };
}

const pad2 = (n: number) => String(n).padStart(2, '0');

/** Modulo whose result takes the sign of the divisor. */
function mod(x: number, w: number): number {
	let r = x % w;
	if (r !== 0) {
		if (w < 0 !== r < 0) r += w;
	} else r = w < 0 ? -0 : 0;
	return r;
}

/** Fail loudly on a missing parameter instead of computing with null. */
function need(x: number | null | undefined, what: string): number {
	if (x === null || x === undefined)
		throw new TypeError(`missing value: ${what}`);
	return x;
}

function jdCivil(c: Civil, ut: number): number {
	const [y, m] = c.m <= 2 ? [c.y - 1, c.m + 12] : [c.y, c.m];
	const a = Math.floor(y / 100);
	return (
		Math.trunc(365.25 * (y + 4716)) +
		Math.trunc(30.6001 * (m + 1)) +
		c.d +
		2 -
		a +
		Math.floor(a / 4) -
		1524.5 +
		ut / 24
	);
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

/** UT hours of the event fn(declination, transit) -> UT, iterated at the sun's position for that time. */
function solve(d: Civil, lon: number, ut0: boolean, fn: EventFn): number | null {
	const at = (ut: number) => {
		const de = sun(jdCivil(d, ut));
		return fn(de[0], 12.0 - lon / 15.0 - de[1] / 60.0);
	};
	if (ut0) return at(0.0);
	let tr = 12.0 - lon / 15.0;
	for (let i = 0; i < 3; i++) tr = 12.0 - lon / 15.0 - sun(jdCivil(d, tr))[1] / 60.0; // transit
	let t = at(tr);
	for (let i = 0; i < 3; i++) {
		if (t === null) return null;
		t = at(t);
	}
	return t;
}

function altEvent(lat: number, alt: number, morning: boolean): EventFn {
	return (decl, trt) => {
		const x =
			(Math.sin(alt * D2R) - Math.sin(lat * D2R) * Math.sin(decl * D2R)) /
			(Math.cos(lat * D2R) * Math.cos(decl * D2R));
		if (!(-1 <= x && x <= 1)) return null;
		const h = Math.acos(x) / D2R / 15;
		return morning ? trt - h : trt + h;
	};
}

function asrEvent(lat: number, factor: number): EventFn {
	return (decl, trt) =>
		altEvent(
			lat,
			Math.atan(1 / (factor + Math.tan(Math.abs(lat - decl) * D2R))) / D2R,
			false
		)(decl, trt);
}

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
function mc(lat: number, d: Civil, shafaq: string | null | undefined): [number, number | null] {
	const leap = isLeap(d.y);
	const len = leap ? 366 : 365;
	let n = lat >= 0 ? dayOfYear(d) + 10 : dayOfYear(d) - (leap ? 173 : 172);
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

const tzFormats = new Map<string, Intl.DateTimeFormat>();

/** Milliseconds since the epoch of a proleptic-Gregorian wall time read as UTC (any year, no 19xx mapping). */
function utcMs(y: number, m: number, d: number, h = 0, mi = 0, sec = 0): number {
	const t = new Date(0);
	t.setUTCFullYear(y, m - 1, d);
	t.setUTCHours(h, mi, sec, 0);
	return t.getTime();
}

function wallClockMs(tz: string, instantMs: number): number {
	let fmt = tzFormats.get(tz);
	if (!fmt) {
		fmt = new Intl.DateTimeFormat('en-US', {
			timeZone: tz,
			hourCycle: 'h23',
			year: 'numeric',
			month: 'numeric',
			day: 'numeric',
			hour: 'numeric',
			minute: 'numeric',
			second: 'numeric'
		});
		tzFormats.set(tz, fmt);
	}
	const p: Record<string, string> = {};
	for (const part of fmt.formatToParts(instantMs)) p[part.type] = part.value;
	return utcMs(+p.year!, +p.month!, +p.day!, +p.hour!, +p.minute!, +p.second!);
}

/** The zone's UTC offset in ms at the instant. */
const offsetAt = (tz: string, instantMs: number) =>
	wallClockMs(tz, instantMs) - Math.floor(instantMs / 1000) * 1000;

function utcOffsetCivil(c: Civil, tz: string): number {
	const T = utcMs(c.y, c.m, c.d, 12);
	const H = 3600_000;
	const before = offsetAt(tz, T - 16 * H); // an instant before local noon in every zone
	const after = offsetAt(tz, T + 14 * H); // an instant after local noon in every zone
	let off = before;
	if (before !== after) {
		// A transition near noon: a repeated hour takes the first occurrence, a skipped hour the offset before the
		// transition. The new offset applies only when noon is unambiguously after it.
		const beforeValid = offsetAt(tz, T - before) === before;
		const afterValid = offsetAt(tz, T - after) === after;
		off = afterValid && !beforeValid ? after : before;
	}
	return off / 1000 / 3600;
}

/** UTC offset in hours of zone tz at 12:00 local time on date ('YYYY-MM-DD'). */
export function utcOffset(date: string, tz: string): number {
	const key = `${date}|${tz}`;
	let offset = offsets.get(key);
	if (offset === undefined) {
		offset = utcOffsetCivil(parseDate(date), tz);
		if (offsets.size >= 4096) offsets.clear();
		offsets.set(key, offset);
	}
	return offset;
}

// Each lookup costs several Intl calls, and a timetable asks for the same days again and again.
const offsets = new Map<string, number>();

/**
 * Unrounded minutes after local midnight for each prayer the method defines, for one version of a method on a civil
 * date. `opts.offset` is the UTC offset in hours (default: the zone's at noon that day). Throws NO_SUNRISE on a polar
 * day or night.
 */
export function compute(
	v: MethodParameters,
	date: string,
	lat: number,
	lon: number,
	tz: string,
	opts: ComputeOptions = {}
): Times {
	const {
		asr = 'standard',
		ramadan = false,
		highLatitude = [],
		elevation = null,
		imsakMinutes = null,
		offset = null
	} = opts;
	const d = parseDate(date);
	const g = (k: keyof MethodParameters, dflt = 0): number => (v[k] ?? dflt) as number;
	const ut0 = v.sunPosition === 'daily_0h_ut';
	const tzh = offset === null || offset === undefined ? utcOffsetCivil(d, tz) : offset;
	const loc = (ut: number | null) => (ut === null ? null : (ut + tzh) * 60);
	const when = (fn: EventFn) => loc(solve(d, lon, ut0, fn));
	let h0 = g('sunriseAltitude', -0.833);
	if (v.elevationCorrection && elevation)
		h0 -= 0.0347 * Math.sqrt(Math.max(0.0, elevation));
	const sr = when(altEvent(lat, h0, true));
	const ss = when(altEvent(lat, h0, false));
	if (sr === null || ss === null) throw new Error(NO_SUNRISE);
	const r: Times = {
		sunrise: sr + g('sunriseSafetyMinutes'),
		sunset: ss,
		dhuhr:
			need(
				when((_decl, trt) => trt),
				'dhuhr'
			) + g('dhuhrSafetyMinutes'),
		asr:
			need(when(asrEvent(lat, asr === 'hanafi' ? 2 : 1)), 'asr') +
			g('asrSafetyMinutes')
	};
	const mg =
		v.maghribAngle !== null && v.maghribAngle !== undefined
			? need(when(altEvent(lat, -v.maghribAngle, false)), 'maghrib')
			: ss + g('maghribMinutes');
	r.maghrib = mg + g('maghribSafetyMinutes');
	let fj: number | null =
		v.fajrAngle !== null && v.fajrAngle !== undefined
			? when(altEvent(lat, -v.fajrAngle, true))
			: null;
	let ish: number | null = null;
	if (v.ishaAngle !== null && v.ishaAngle !== undefined) {
		ish = when(altEvent(lat, -v.ishaAngle, false));
	} else if (v.ishaMinutes !== null && v.ishaMinutes !== undefined) {
		ish = ss + (ramadan && v.ishaRamadanMinutes ? v.ishaRamadanMinutes : v.ishaMinutes);
	}
	if (v.seasonalRule) {
		if (v.seasonalRule !== 'moonsighting_committee') {
			throw new Error(`seasonalRule ${v.seasonalRule} is not implemented`);
		}
		if (highLatitude.length)
			throw new Error(
				'a high-latitude rule cannot be combined with a seasonal method, which carries its own'
			);
		const night = sr + 1440 - ss;
		const [fm, im] = mc(lat, d, v.shafaq);
		if (Math.abs(lat) >= 55) {
			// 1/7 of the night replaces the angle; still the later Fajr, the earlier Isha
			fj = sr - night / 7;
			ish = v.ishaMinutes !== null && v.ishaMinutes !== undefined ? ish : ss + night / 7;
		}
		fj = fj === null ? sr - fm : Math.max(fj, sr - fm);
		if (v.ishaMinutes === null || v.ishaMinutes === undefined) {
			// fixed minutes stand as they are
			const cap = ss + need(im, 'shafaq');
			ish = ish === null ? cap : Math.min(ish, cap);
		}
	}
	const md = `${pad2(d.m)}-${pad2(d.d)}`;
	for (const rule of highLatitude) {
		const a = rule.appliesFrom;
		const b = rule.appliesUntil;
		if (a) {
			if (b === null || b === undefined)
				throw new TypeError('high-latitude rule: appliesFrom without appliesUntil');
			if (!(a <= b ? a <= md && md <= b : md >= a || md <= b)) continue;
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
					(p === 'isha' && (ang === null || ang === undefined))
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
			const trig = rule.triggerAngle || v.fajrAngle;
			const nightOf = rule.prayers === 'isha' ? nextDay(d) : d; // isha's night ends the next morning
			if (
				trig !== null &&
				trig !== undefined &&
				solve(nightOf, lon, ut0, altEvent(lat, -trig, true)) === null
			) {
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
		r.fajr = fj + g('fajrSafetyMinutes');
		if (imsakMinutes !== null && imsakMinutes !== undefined) r.imsak = r.fajr - imsakMinutes;
		// rounded down, always
		r.suhoorEnd = Math.min(r.imsak ?? Infinity, fj + Math.min(0, g('fajrSafetyMinutes')));
	}
	if (ish !== null) r.isha = ish + g('ishaSafetyMinutes');
	return r;
}

/** Whole minutes by the version's rounding; safe = starts up, ends (sunrise, imsak, sunset) down. */
export function roundMin(x: number, prayer: string, rule: string | null | undefined): number {
	let how = rule || 'nearest';
	if (how === 'none') return x;
	if (how === 'safe') how = (ENDS as readonly string[]).includes(prayer) ? 'down' : 'up';
	if (how === 'up') return Math.ceil(x - 1e-9);
	if (how === 'down') return Math.floor(x + 1e-9);
	return Math.floor(x + 0.5);
}
