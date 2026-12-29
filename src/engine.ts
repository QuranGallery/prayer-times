/**
 * The calculation itself: pure functions, no dependencies. Most callers want `prayerTimes` from the package root.
 *
 * Sun: NOAA's published solar formulas (declination and equation of time). A time is solved by iterating the hour
 * angle at the sun's position for that time, or once at 0h UT for methods that say so. Only what a method version
 * states is applied: a missing margin is 0, a missing rounding is nearest, a missing sunrise altitude is -0.833.
 */

const D2R = Math.PI / 180;

/** See unpack.ts. */
const FITTED = true;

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

/**
 * Formulas for the sun that authorities use: ours, the short approximation of the U.S. Naval Observatory (good to about
 * an arcminute), and one with the pull of the moon and planets, nutation and aberration (a few arcseconds).
 * They differ by up to four seconds of time, enough to change one published minute in thirty.
 */
export type SunFormula = 'standard' | 'brief' | 'exact';

/** The events solved from the sun; `maghrib` only where the method gives it an angle of its own. */
export type SunEvent = 'fajr' | 'sunrise' | 'dhuhr' | 'asr' | 'sunset' | 'maghrib' | 'isha';

/**
 * How an authority's own software departs from the exact solution, worked out from its published times. Many programs
 * take the sun's position once, at one hour of the day, instead of at the moment of each prayer.
 */
export interface Tuning extends MethodParameters {
	/**
	 * Where the sun's position for an event comes from: taken once at an hour (UT, or local mean time) instead of at
	 * the event itself, by another formula than our own, or with the equation of time of noon.
	 */
	sunAt?: Partial<Record<SunEvent, { utc?: number; local?: number; formula?: SunFormula; equation?: 'noon' }>>;
	/** Degrees added to the altitude of an event: another twilight angle, horizon or shadow than the rule's own. */
	altitudes?: Partial<Record<SunEvent, number>>;
	/** Latitude an event is calculated for, where it is not the town's own. */
	latitudes?: Partial<Record<SunEvent, number>>;
	/** A zone calculated for two points: the later or the earlier of the event there and at this second latitude. */
	second?: Partial<Record<SunEvent, { latitude: number; minutes: number; keep: 'later' | 'earlier' }>>;
	/** The year a table was calculated for, where the authority prints the same table every year. */
	year?: number;
	/** Minutes added to Maghrib in Ramadan only. */
	maghribRamadanMinutes?: number;
	/** The method's own rule for short nights, as its timetable applies it. */
	nightRule?: readonly HighLatitudeStep[];
	/** Asr's shadow is measured against the shadow at noon, not against the sun's declination at Asr itself. */
	asrShadow?: 'noon';
	/** Asr from the sun at three hours UT: its declination for the noon shadow, its declination at Asr, the equation of time. */
	asrHours?: readonly [shadow: number, declination: number, equation: number];
	/**
	 * A slip in a program's solar noon: minutes times cos 2(solar longitude - phase), added only while the sun's
	 * longitude is between two values (0 = March equinox, 180 = September equinox). In Dhuhr alone unless `all` is set.
	 */
	noonWave?: { minutes: number; from: number; to: number; phase?: number; all?: true };
	/**
	 * A table made from another town's: its times plus whole minutes set once per lunar month, namely the difference
	 * between two latitudes on the month's middle day, with `minutes` added before rounding.
	 */
	monthly?: {
		lat: number;
		lng: number;
		latitudes: Partial<Record<SunEvent, number>>;
		minutes: Partial<Record<TimeName, number>>;
	};
	/** More margin from this latitude northwards: subtracted from sunrise, added to Dhuhr, Asr and Maghrib. */
	north?: { latitude: number; minutes: number };
}

/** A town whose published times come from a reference point of their own. */
export interface Town extends Tuning {
	lat: number;
	lng: number;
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
	/** Where to take the share of the night from, in the place's own hemisphere. */
	latitude?: number;
	/** 'minutes': twilight lasts as many minutes as there, unless both twilights would not fit into the night. */
	take?: 'minutes';
	/** 'coming': the share is of the night that follows sunset, up to tomorrow's sunrise, not today's. */
	night?: 'coming';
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
	/** Metres above the surrounding horizon. */
	height?: number | null;
	imsakMinutes?: number | null;
	/** Margins for a Fajr or Isha set by `highLatitude`, where fitted ones belong to a twilight that is not used then. */
	ruleMargins?: { fajr?: number; isha?: number };
	/** Give Isha as if its twilight did not end, where a `nearest_latitude` step can replace it, and leave this many minutes for it. */
	borrowIsha?: number;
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

/** Declination and equation of time from the sun's mean and apparent longitude and the obliquity, all in degrees. */
function fromLongitude(mean: number, apparent: number, obliquity: number): [number, number] {
	const l = apparent * D2R;
	const e = obliquity * D2R;
	const ascension = Math.atan2(Math.cos(e) * Math.sin(l), Math.cos(l)) / D2R;
	const turn = (mean - ascension) / 360;
	return [Math.asin(Math.sin(e) * Math.sin(l)) / D2R, (turn - Math.round(turn)) * 1440];
}

function briefSun(j: number): [number, number] {
	const d = j - 2451545;
	const g = (357.529 + 0.98560028 * d) * D2R;
	const q = 280.459 + 0.98564736 * d;
	return fromLongitude(q, q + 1.915 * Math.sin(g) + 0.02 * Math.sin(2 * g), 23.439 - 0.00000036 * d);
}

function exactSun(j: number): [number, number] {
	const t = (j - 2415020) / 36525;
	const sin = (x: number) => Math.sin(x * D2R);
	const cos = (x: number) => Math.cos(x * D2R);
	const m = 358.47583 + 35999.04975 * t - 0.00015 * t * t;
	const l = 279.69668 + 36000.76892 * t + 0.0003025 * t * t + 0.00178 * sin(231.19 + 20.2 * t);
	const center =
		(1.91946 - 0.004789 * t - 0.000014 * t * t) * sin(m) +
		(0.020094 - 0.0001 * t) * sin(2 * m) +
		0.000293 * sin(3 * m);
	const pull =
		0.00134 * cos(153.23 + 22518.7541 * t) +
		0.00154 * cos(216.57 + 45037.5082 * t) +
		0.002 * cos(312.69 + 32964.3577 * t) +
		0.00179 * sin(350.74 + 445267.1142 * t - 0.00144 * t * t);
	const node = 259.18 - 1934.142 * t;
	const moon = 270.4342 + 481267.8831 * t;
	const nutation =
		(-17.2 * sin(node) - 1.27 * sin(2 * l) - 0.23 * sin(2 * moon) + 0.21 * sin(2 * node)) / 3600;
	const obliquity =
		23.452294 -
		0.0130125 * t +
		(9.2 * cos(node) + 0.55 * cos(2 * l) + 0.1 * cos(2 * moon)) / 3600;
	return fromLongitude(
		l - 0.0057183 + nutation * cos(obliquity),
		l + center + pull - 0.00569 + nutation,
		obliquity
	);
}

const FORMULAS: Record<SunFormula, (j: number) => [number, number]> = {
	standard: sun,
	brief: briefSun,
	exact: exactSun
};

/** [declination, equation of time] at an hour (UT) of one day. */
type SunAt = (ut: number) => [number, number];
/** UT hours of an event, or null where the sun never gets there. */
type Solve = (
	altitude: number | ((decl: number, lat: number) => number),
	morning: boolean,
	event?: SunEvent
) => number | null;

/**
 * The sun through one UT day. The full formula runs at four hours; a cubic through them gives any other hour of
 * -12..36 h to better than 1e-6 minutes, several times faster than running the formula at every step.
 */
function sunOfDay(day: number, sun: (j: number) => [number, number]): SunAt {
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

/** The sun of a day by formula: many places on one day share it. */
const recent: Partial<Record<SunFormula, { day: number; at: SunAt }>> = {};

function sunOn(day: number, formula: SunFormula): SunAt {
	let known = recent[formula];
	if (known?.day !== day) recent[formula] = known = { day, at: sunOfDay(day, FITTED ? FORMULAS[formula] : sun) };
	return known.at;
}

/** Hours between two steps of the solver that count as the same time. Near the limit the steps shrink slowly, so it is small. */
const SETTLED = 1e-6;
/** Minutes a fitted setting may move a time. Far from the authority's own country the same setting can move it by hours. */
const MAX_TUNING = 5;
/** Minutes some authorities' own Maghrib is before the sunset calculated here, at most. */
const MAX_BEFORE_SUNSET = 0.7;

/** Far from its authority a fitted Maghrib could fall well before sunset. It may not, and sunset is never shown after it. */
function keepSunset(v: Tuning, r: Times): Times {
	if (r.maghrib === undefined || r.sunset === undefined || r.maghrib >= r.sunset) return r;
	if (r.sunset - r.maghrib > MAX_BEFORE_SUNSET) {
		// A caller's own margin may do that; a fitted setting may not.
		if (!FITTED || !(v.altitudes || v.latitudes || v.year !== undefined)) return r;
		r.maghrib = r.sunset - MAX_BEFORE_SUNSET;
	}
	r.sunset = r.maghrib;
	return r;
}

/** Minutes the wave adds on a day, from the sun's longitude to about a hundredth of a degree. */
function waveOn(day: number, { minutes, from, to, phase = 0 }: NonNullable<Tuning['noonWave']>): number {
	const n = day + UNIX_EPOCH_JD - 2451545 + 0.2;
	const longitude = 280.46 + 0.9856474 * n + 1.915 * Math.sin((357.528 + 0.9856003 * n) * D2R);
	const turned = ((longitude % 360) + 360) % 360;
	return turned >= from && turned < to ? minutes * Math.cos(2 * (turned - phase) * D2R) : 0;
}

/** Solar transit and an altitude solver for one day at one place. */
function solver(
	day: number,
	lat: number,
	lng: number,
	atMidnight: boolean,
	tuning: Tuning = {}
) {
	const { sunAt, altitudes, latitudes, second, asrShadow, asrHours, noonWave } = FITTED ? tuning : ({} as Tuning);
	let at: SunAt;
	if (atMidnight) {
		const fixed = sun(day + UNIX_EPOCH_JD);
		at = () => fixed;
	} else {
		at = sunOn(day, 'standard');
	}
	const noon = 12 - lng / 15;
	const hourFor = (event: SunEvent | undefined) => {
		const hour = FITTED && event ? sunAt?.[event] : undefined;
		return hour?.utc ?? (hour?.local === undefined ? undefined : hour.local - lng / 15);
	};
	const sunFor = (event: SunEvent | undefined): SunAt =>
		(FITTED && event && sunAt?.[event]?.formula && sunOn(day, sunAt[event].formula)) || at;
	let transit = noon;
	const noonHour = FITTED ? hourFor('dhuhr') : undefined;
	const noonSun = sunFor('dhuhr');
	if (FITTED && noonHour !== undefined) transit = noon - noonSun(noonHour)[1] / 60;
	else for (let i = 0; i < 4; i++) transit = noon - noonSun(transit)[1] / 60;
	const wave = FITTED && noonWave ? waveOn(day, noonWave) / 60 : 0;
	const sinLat = Math.sin(lat * D2R);
	const cosLat = Math.cos(lat * D2R);

	const iterate = (
		altitude: Parameters<Solve>[0],
		morning: boolean,
		event: SunEvent | undefined,
		own: number | undefined,
		tuned: boolean
	): number | null => {
		const sinRef = own === undefined ? sinLat : Math.sin(own * D2R);
		const cosRef = own === undefined ? cosLat : Math.cos(own * D2R);
		const hours3 = FITTED && tuned && event === 'asr' ? asrHours : undefined;
		const hour = !FITTED ? undefined : hours3 ? hours3[1] : tuned ? hourFor(event) : undefined;
		const sunNow = FITTED && tuned ? sunFor(event) : at;
		const added = FITTED ? ((tuned && event && altitudes?.[event]) || 0) * D2R : 0;
		let t = hour ?? transit;
		const noonDecl = !FITTED
			? undefined
			: hours3
			? sunNow(hours3[0])[0]
			: event === 'asr' && asrShadow
				? sunNow(transit)[0]
				: undefined;
		const noonEot = !FITTED
			? undefined
			: hours3
			? sunNow(hours3[2])[1]
			: tuned && event && sunAt?.[event]?.equation
				? sunNow(transit)[1]
				: undefined;
		let sinAlt = typeof altitude === 'number' ? Math.sin(altitude * D2R + added) : 0;
		let equation = 0;
		/** Cosine of the hour angle at which the sun of this moment is at the altitude. */
		const cosHour = (moment: number) => {
			const [decl, eot] = sunNow(moment);
			equation = (noonEot ?? eot) / 60;
			if (typeof altitude === 'function')
				sinAlt = Math.sin(altitude(noonDecl ?? decl, own ?? lat) + added);
			return (sinAlt - sinRef * Math.sin(decl * D2R)) / (cosRef * Math.cos(decl * D2R));
		};
		const once = atMidnight || hour !== undefined;
		let step = Infinity;
		for (let i = 0; i < (once ? 1 : 4); i++) {
			const x = cosHour(t);
			if (!(-1 <= x && x <= 1)) {
				if (once) return null;
				step = Infinity;
				break;
			}
			const hours = Math.acos(x) / D2R / 15;
			const next = noon - equation + (morning ? -hours : hours);
			step = Math.abs(next - t);
			t = next;
		}
		if (once || step < SETTLED) return t;
		// On the first and last days of an event the sun of noon does not get there, but that of the event itself may: it is
		// looked for between noon, when the sun is above the altitude, and midnight, when it is below.
		let above = transit;
		let below = transit + (morning ? -12 : 12);
		if (!(cosHour(above) <= 1 && cosHour(below) >= -1)) return null;
		for (let i = 0; i < 30; i++) {
			const middle = (above + below) / 2;
			const x = cosHour(middle);
			if (Math.cos((middle - noon + equation) * 15 * D2R) > x) above = middle;
			else below = middle;
		}
		return (above + below) / 2;
	};
	const solveAt: (...a: [...Parameters<Solve>, number?]) => number | null = (
		altitude,
		morning,
		event,
		own = event && latitudes?.[event]
	) => {
		const plain = iterate(altitude, morning, event, own, false);
		if (!FITTED || !event || plain === null || !(sunAt?.[event] || altitudes?.[event] || (event === 'asr' && asrHours) || noonWave?.all))
			return plain;
		const exact = iterate(altitude, morning, event, own, true);
		// Where the sun never gets to the fitted altitude, the event is past the last moment it could be: outside the day's
		// middle, or towards noon for a sun that is hardly up.
		const outwards = Math.abs(plain - transit) > 6 === morning ? -Infinity : Infinity;
		const tuned = exact === null ? outwards : noonWave?.all ? exact + wave : exact;
		// Held at the limit, not dropped: the margin fitted along with it stays, so the times go on without a jump.
		const most = MAX_TUNING / 60;
		return Math.min(Math.max(tuned, plain - most), plain + most);
	};
	const solve: Solve = (altitude, morning, event) => {
		const first = solveAt(altitude, morning, event);
		const other = event && second?.[event];
		if (!FITTED || !other || first === null) return first;
		const there = solveAt(altitude, morning, event, other.latitude);
		if (there === null) return first;
		return Math[other.keep === 'later' ? 'max' : 'min'](first, there + other.minutes / 60);
	};
	return { transit, wave, solve: FITTED ? solve : solveAt };
}

/**
 * The sun's altitude (radians) when a shadow has grown by `factor` times its object since noon. NaN, which the sun never
 * reaches, where it is below the horizon at noon: only refraction shows it then, and nothing casts a shadow.
 */
const asrAltitude = (factor: number) => (decl: number, lat: number) => {
	const fromZenith = Math.abs(lat - decl);
	return fromZenith < 90 ? Math.atan(1 / (factor + Math.tan(fromZenith * D2R))) : NaN;
};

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

/** What a clock in the zone shows at an instant, as the milliseconds since 1970 at which one in UTC shows the same. */
export function wallClock(timeZone: string, instant: number): number {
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
		if (zoneFormats.size >= 64) zoneFormats.clear();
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

/** Days looked at together: no zone has changed its clocks and back again within a week. */
const OFFSET_BLOCK = 7;

/** UTC offset in hours of a zone at 12:00 local time, `day` days after 1970-01-01. */
export function utcOffset(day: number, timeZone: string): number {
	let zone = offsets.get(timeZone);
	if (!zone) {
		if (offsets.size >= 64) offsets.clear();
		offsets.set(timeZone, (zone = new Map()));
	}
	const known = zone.get(day);
	if (known !== undefined) return known;
	if (zone.size >= 4096) zone.clear();
	const at = (instant: number) => wallClock(timeZone, instant) - instant;
	const first = Math.floor(day / OFFSET_BLOCK) * OFFSET_BLOCK;
	if (!zone.has(first) && !zone.has(first + OFFSET_BLOCK - 1)) {
		const start = at(first * DAY_MS - 4 * HOUR_MS);
		if (start === at((first + OFFSET_BLOCK) * DAY_MS + 2 * HOUR_MS)) {
			for (let d = first; d < first + OFFSET_BLOCK; d++) zone.set(d, start / HOUR_MS);
			return start / HOUR_MS;
		}
	}
	const noon = day * DAY_MS + 12 * HOUR_MS;
	const before = at(noon - 16 * HOUR_MS); // before local noon in every zone
	const after = at(noon + 14 * HOUR_MS); // after local noon in every zone
	// On a day the clocks change, the new offset applies only when noon is unambiguously after the change.
	const changed = before !== after && at(noon - after) === after && at(noon - before) !== before;
	const offset = (changed ? after : before) / HOUR_MS;
	zone.set(day, offset);
	return offset;
}

/** First day of a lunar month, in days after 1970-01-01, and the mean length of one: within a day of the calendar's. */
const NEW_MOON = 7.9;
const LUNAR_MONTH = 29.530588861;

/** The middle day of the lunar month a day is in. */
export function monthMiddle(day: number): number {
	const month = Math.floor((day - NEW_MOON) / LUNAR_MONTH);
	return Math.ceil(NEW_MOON + month * LUNAR_MONTH) + 14;
}

/**
 * Unrounded minutes after local midnight for each time the method defines, `day` days after 1970-01-01. A time the sun
 * never reaches is absent. Throws NO_SUNRISE on a polar day or night.
 */
export function compute(
	v: Tuning,
	day: number,
	lat: number,
	lng: number,
	opts: ComputeOptions
): Times {
	if (FITTED && v.monthly) return monthlyTimes(v, v.monthly, day, lat, lng, opts);
	const times = computeOn(v, day, lat, lng, opts);
	if (!FITTED || v.year === undefined) return times;
	const date = new Date(day * DAY_MS);
	let printed: Times;
	try {
		printed = computeOn(v, Date.UTC(v.year, date.getUTCMonth(), date.getUTCDate()) / DAY_MS, lat, lng, opts);
	} catch (e) {
		// The sun rises on the day itself, but not on that date of the table's year.
		if (e instanceof Error && e.message === NO_SUNRISE) return times;
		throw e;
	}
	// Another year's sun may only move a time a little, also far north, where it would move it further.
	for (const name of Object.keys(times) as TimeName[])
		if (printed[name] !== undefined) times[name]! += Math.min(Math.max(printed[name]! - times[name]!, -MAX_TUNING), MAX_TUNING);
	return keepSunset(v, times);
}

/** The latitude a `nearest_latitude` step refers to, in the place's own hemisphere. */
const nearestLatitude = (rule: HighLatitudeStep, lat: number) =>
	lat > 0 ? need(rule.latitude, 'latitude') : -need(rule.latitude, 'latitude');

function monthlyTimes(
	v: Tuning,
	{ lat: baseLat, lng: baseLng, latitudes, minutes }: NonNullable<Tuning['monthly']>,
	day: number,
	lat: number,
	lng: number,
	opts: ComputeOptions
): Times {
	const times = compute({ ...v, monthly: undefined }, day, baseLat, baseLng, opts);
	const middle = monthMiddle(day);
	const { fajrAngle, ishaAngle, ishaMinutes } = v;
	const plain = { fajrAngle, ishaAngle, ishaMinutes };
	// The minutes belong to the printed table, so nothing of the observer's own (height, high-latitude rule) goes into them.
	const printed = { offset: opts.offset, asr: opts.asr };
	const there = computeOn(plain, middle, baseLat, baseLng, printed);
	const here = computeOn({ ...plain, latitudes }, middle, baseLat, baseLng, printed);
	for (const name of Object.keys(times) as TimeName[]) {
		const own = name === 'imsak' || name === 'suhoorEnd' ? 'fajr' : name;
		const [from, to] = [there[own], here[own]];
		if (from === undefined || to === undefined) delete times[name];
		else times[name]! += Math.round(to - from + (minutes[own] ?? 0));
	}
	const { sunset } = computeOn(plain, day, lat, lng, opts);
	// Not for someone so high up that the sun never sets.
	if (sunset === undefined) delete times.sunset;
	else times.sunset = sunset;
	return keepSunset(v, times);
}

function computeOn(v: Tuning, day: number, lat: number, lng: number, opts: ComputeOptions): Times {
	const { asr = 'standard', ramadan = false, highLatitude = [], elevation, height, imsakMinutes, ruleMargins } = opts;
	const atMidnight = v.sunPosition === 'daily_0h_ut';
	const { transit, wave, solve } = solver(day, lat, lng, atMidnight, v);
	const local = (ut: number | null) => (ut === null ? null : (ut + opts.offset) * 60);

	let horizon = v.sunriseAltitude ?? -0.833;
	// From high up the sun is seen longer: whoever sees it has not reached sunset, whatever the ground below has.
	const ground = Math.max(0, (v.elevationCorrection && elevation) || 0);
	const dip = 0.0347 * Math.sqrt(ground + (height ?? 0));
	horizon -= dip;
	// A Maghrib set by an angle is lowered by the observer's part of it.
	const lower = dip - 0.0347 * Math.sqrt(ground);
	const sr = local(solve(horizon, true, 'sunrise'));
	const ss = local(solve(horizon, false, 'sunset'));
	if (sr === null || ss === null) {
		// The sun sets for the ground below, but never for someone this high: Dhuhr and Asr are all they have.
		if (lower > 0 && solve(horizon + lower, true, 'sunrise') !== null && solve(horizon + lower, false, 'sunset') !== null) {
			const { dhuhr, asr } = computeOn(v, day, lat, lng, { ...opts, height: 0 });
			return asr === undefined ? { dhuhr } : { dhuhr, asr };
		}
		// No day or no night to share out: the whole day is that of the nearest latitude, if the caller chose that rule.
		const near = highLatitude.find((rule) => rule.kind === 'nearest_latitude');
		if (!near) throw new Error(NO_SUNRISE);
		return computeOn(v, day, nearestLatitude(near, lat), lng, { ...opts, highLatitude: [] });
	}

	const extra = FITTED && v.north && lat >= v.north.latitude ? v.north.minutes : 0;
	const r: Times = {
		sunrise: sr + (v.sunriseSafetyMinutes ?? 0) - extra,
		// Settings fitted to Maghrib are not a different sunset.
		sunset: FITTED && (v.altitudes || v.latitudes) ? (local(solve(horizon, false)) ?? ss) : ss,
		dhuhr: (transit + wave + opts.offset) * 60 + (v.dhuhrSafetyMinutes ?? 0) + extra
	};
	const shadow = asrAltitude(asr === 'hanafi' ? 2 : 1);
	const as = local(solve(shadow, false, 'asr'));
	if (as !== null) r.asr = as + (v.asrSafetyMinutes ?? 0) + extra;
	const mg =
		v.maghribAngle !== undefined
			? local(solve(-v.maghribAngle - lower, false, 'maghrib'))
			: ss + (v.maghribMinutes ?? 0);
	if (mg !== null)
		r.maghrib =
			mg + (v.maghribSafetyMinutes ?? 0) + extra + ((FITTED && ramadan && v.maghribRamadanMinutes) || 0);

	let fj = v.fajrAngle !== undefined ? local(solve(-v.fajrAngle, true, 'fajr')) : null;
	const byAngle = fj;
	let ish: number | null = null;
	if (v.ishaAngle !== undefined) ish = local(solve(-v.ishaAngle, false, 'isha'));
	else if (v.ishaMinutes !== undefined)
		ish = ss + ((ramadan ? v.ishaRamadanMinutes : undefined) ?? v.ishaMinutes);

	keepSunset(v, r);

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
	const [dawn, dusk] = [fj, ish];
	for (const rule of highLatitude) {
		const a = rule.appliesFrom;
		const b = rule.appliesUntil;
		if (a !== undefined && b !== undefined) {
			const today = new Date(day * DAY_MS).toISOString().slice(-19, -14); // MM-DD
			if (!(a <= b ? a <= today && today <= b : today >= a || today <= b)) continue;
		}
		if (rule.kind === 'angle_based' || rule.kind === 'night_fraction') {
			// twilight capped at a share of the night
			const next =
				rule.night === 'coming'
					? local(solver(day + 1, lat, lng, atMidnight, v).solve(horizon, true, 'sunrise'))
					: sr;
			const night = (next ?? sr) + 1440 - ss;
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
		} else if (rule.kind === 'nearest_latitude') {
			// Only a sign that never appears is replaced: by its share of the night where it does appear.
			const near = solver(day, nearestLatitude(rule, lat), lng, atMidnight);
			const there = near.solve;
			const rise = there(horizon, true);
			const set = there(horizon, false);
			if (rise === null || set === null) continue;
			const night = sr + 1440 - ss;
			const first = v.fajrAngle === undefined ? null : there(-v.fajrAngle, true);
			const last = v.ishaAngle === undefined ? null : there(-v.ishaAngle, false);
			const morning = first === null ? 0 : rise - first;
			const evening = last === null ? 0 : last - set;
			const borrow = ish === null || opts.borrowIsha !== undefined;
			const taken = (borrow ? evening * 60 : ish! - ss) + (fj === null ? morning * 60 : sr - fj);
			const fits = rule.take === 'minutes' && taken + (opts.borrowIsha ?? 0) < night;
			const scale = fits ? 60 : night / (rise + 24 - set);
			if (fj === null && first !== null) fj = sr - morning * scale;
			if (borrow && last !== null) ish = ss + evening * scale;
			// Where the sun is too low for a shadow, or Asr would fall together with Dhuhr, Asr takes its usual share of the
			// afternoon.
			const usual = (r.asr ?? -Infinity) < r.dhuhr! + 1 ? there(shadow, false) : null;
			if (usual !== null) {
				const noon = (transit + opts.offset) * 60;
				const share = (usual - near.transit) / (set - near.transit);
				r.asr = noon + share * (ss - noon) + (v.asrSafetyMinutes ?? 0) + extra;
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
		const margin = (ruleMargins && fj !== dawn ? ruleMargins.fajr : v.fajrSafetyMinutes) ?? 0;
		r.fajr = fj + margin;
		if (imsakMinutes !== undefined && imsakMinutes !== null) r.imsak = r.fajr - imsakMinutes;
		// Whoever is high up sees the dawn earlier too. Only the end of eating follows it: Fajr is the dawn on the ground.
		// Where no night is dark enough for that, eating ends when the sun is lowest.
		const seen =
			lower > 0 && fj === byAngle
				? (local(solve(-v.fajrAngle! - lower, true, 'fajr')) ?? (transit + opts.offset) * 60 - 720)
				: fj;
		r.suhoorEnd = Math.min(r.imsak ?? Infinity, seen + Math.min(0, margin));
	}
	if (ish !== null) r.isha = ish + ((ruleMargins && ish !== dusk ? ruleMargins.isha : v.ishaSafetyMinutes) ?? 0);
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
