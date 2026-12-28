import { CLOSEST } from './closest.js';
import {
	NO_SUNRISE,
	compute,
	roundMin,
	utcOffset,
	type HighLatitudeStep,
	type MethodParameters,
	type MethodVersion,
	type TimeName,
	type Times
} from './engine.js';
import { HIGH_LATITUDE_RULES, METHODS } from './rules.js';

export { methods } from './sources.js';
export type { MethodParameters } from './engine.js';

export type MethodId = keyof typeof METHODS;
export type HighLatitudeRule = keyof typeof HIGH_LATITUDE_RULES;
export type AsrSchool = 'standard' | 'hanafi';
export type Prayer = 'fajr' | 'dhuhr' | 'asr' | 'maghrib' | 'isha';

/** Who issues a method and where each version of it comes from. */
export interface MethodInfo {
	name: string;
	/** ISO 3166-1 alpha-2, or null for a method not tied to one country. */
	country: string | null;
	basis: string;
	versions: {
		from: string | null;
		until: string | null;
		/** How well the parameters are established: 'high', 'medium' or 'low'. */
		confidence: string;
		/** The document the parameters come from; null when only secondary sources were found. */
		document: string | null;
		issuer: string | null;
		published: string | null;
		verified: string;
	}[];
}

export interface PrayerTimesOptions {
	/** Latitude in degrees, north positive. */
	lat: number;
	/** Longitude in degrees, east positive. */
	lng: number;
	/** IANA zone of the place, e.g. 'Asia/Riyadh'. */
	timeZone: string;
	/** A method id, or your own parameters. */
	method: MethodId | MethodParameters;
	/** The place's local date 'YYYY-MM-DD', or an instant. Default: now. */
	date?: string | Date;
	/** Shadow length for Asr: 'standard' = 1, 'hanafi' = 2. Never implied by the method. Default 'standard'. */
	asr?: AsrSchool;
	/**
	 * What to do where twilight lasts all night. Default: the method's own rule if it has one, else 'none'.
	 * Methods using the seasonal Moonsighting curves carry their own rule and ignore this.
	 */
	highLatitude?: HighLatitudeRule | 'none';
	/** Metres above sea level. Used only by methods that correct for elevation. */
	elevation?: number;
	/** Imsak as minutes before Fajr. Without it, `imsak` is null. */
	imsakMinutes?: number;
	/** Override Ramadan detection (default: the Umm al-Qura calendar). Only changes methods with a Ramadan Isha. */
	ramadan?: boolean;
	/**
	 * 'cautious' (default): margins that keep a prayer from starting before the authority's published time, at the
	 * price of often being a minute late. 'closest': the nearest match to the published timetable, which can be a
	 * minute early. Methods we have no published times for give the same result either way.
	 */
	match?: 'cautious' | 'closest';
	/** Minutes to add to individual times, after rounding. */
	adjustments?: Partial<Record<Prayer | 'sunrise', number>>;
}

/** Instants, or null where the method gives no such time on that day at that place. */
export interface PrayerTimes extends Record<Prayer, Date | null> {
	/** The place's local date, 'YYYY-MM-DD'. */
	date: string;
	imsak: Date | null;
	/** A cautious end of suhoor: rounded down and never after Fajr. */
	suhoorEnd: Date | null;
	sunrise: Date | null;
	sunset: Date | null;
}

const MIN_MS = 60_000;
const DAY_MS = 86_400_000;
const PRAYERS = ['fajr', 'dhuhr', 'asr', 'maghrib', 'isha'] as const;

/** The rule a method's own authority applies in summer. */
const OWN_RULE: Partial<Record<string, HighLatitudeRule>> = {
	kazakhstan: 'angle-based',
	tatarstan: 'tatarstan',
	'wifaq-ul-ulama': 'wifaq-ul-ulama'
};

/** Days from 1970-01-01 to a civil date. */
function dayNumber(date: string): number {
	const ms = /^\d{4}-\d{2}-\d{2}$/.test(date) ? Date.parse(date) : NaN;
	// Date.parse may roll 30 February over into March.
	if (Number.isNaN(ms) || new Date(ms).getUTCDate() !== +date.slice(8))
		throw new RangeError(`invalid date '${date}': expected YYYY-MM-DD`);
	return ms / DAY_MS;
}

const isoDate = (day: number) => new Date(day * DAY_MS).toISOString().slice(0, 10);

const dateFormats = new Map<string, Intl.DateTimeFormat>();

function localDate(at: Date, timeZone: string): string {
	let format = dateFormats.get(timeZone);
	if (!format) {
		format = new Intl.DateTimeFormat('en-US', {
			timeZone,
			calendar: 'gregory',
			numberingSystem: 'latn',
			year: 'numeric',
			month: '2-digit',
			day: '2-digit'
		});
		dateFormats.set(timeZone, format);
	}
	const p = Object.fromEntries(format.formatToParts(at).map((x) => [x.type, x.value]));
	return `${p.year!.padStart(4, '0')}-${p.month}-${p.day}`;
}

let hijriMonth: Intl.DateTimeFormat | undefined;

function isRamadan(day: number): boolean {
	hijriMonth ??= new Intl.DateTimeFormat('en-US-u-ca-islamic-umalqura-nu-latn', {
		month: 'numeric',
		timeZone: 'UTC'
	});
	if (hijriMonth.resolvedOptions().calendar !== 'islamic-umalqura')
		throw new Error('this runtime has no Umm al-Qura calendar: pass the `ramadan` option');
	const month = hijriMonth.formatToParts(day * DAY_MS).find((p) => p.type === 'month');
	return month?.value === '9';
}

/** Every method's versions with the margins that match its published timetable most closely. */
const closest = new Map<MethodVersion, MethodVersion>();

function versionOn(method: string, date: string, match: 'cautious' | 'closest'): MethodVersion {
	if (!Object.hasOwn(METHODS, method)) throw new RangeError(`unknown method '${method}'`);
	const versions: MethodVersion[] = METHODS[method as MethodId];
	const i = versions.findLastIndex(
		(v) => (v.from ?? '') <= date && (v.until === undefined || date < v.until)
	);
	const version = versions[i];
	if (!version) throw new RangeError(`method '${method}' has no version in force on ${date}`);
	const margins = match === 'closest' ? CLOSEST[method]?.[i] : undefined;
	if (!margins) return version;
	let fitted = closest.get(version);
	if (!fitted) closest.set(version, (fitted = { ...version, ...margins, rounding: 'nearest' }));
	return fitted;
}

function checkNumber(name: string, value: unknown, min = -Infinity, max = Infinity): void {
	if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max)
		throw new RangeError(
			`${name} must be a number${min === -Infinity ? '' : ` from ${min} to ${max}`}, got ${String(value)}`
		);
}

function checkOneOf(name: string, value: unknown, allowed: readonly string[]): void {
	if (!allowed.includes(value as string))
		throw new RangeError(`${name} must be one of ${allowed.join(', ')}; got ${String(value)}`);
}

const NUMERIC_PARAMETERS = [
	'fajrAngle',
	'ishaAngle',
	'ishaMinutes',
	'ishaRamadanMinutes',
	'maghribAngle',
	'maghribMinutes',
	'fajrSafetyMinutes',
	'sunriseSafetyMinutes',
	'dhuhrSafetyMinutes',
	'asrSafetyMinutes',
	'maghribSafetyMinutes',
	'ishaSafetyMinutes',
	'sunriseAltitude'
];
const NAMED_PARAMETERS: Record<string, readonly string[]> = {
	rounding: ['nearest', 'up', 'down', 'safe', 'none'],
	seasonalRule: ['moonsighting_committee'],
	shafaq: ['general', 'ahmer', 'abyad'],
	sunPosition: ['instant', 'daily_0h_ut']
};

function checkParameters(method: MethodParameters): void {
	if (typeof method !== 'object' || method === null)
		throw new RangeError('method must be a method id or an object of parameters');
	for (const [key, value] of Object.entries(method)) {
		if (value === undefined) continue;
		if (NUMERIC_PARAMETERS.includes(key)) checkNumber(`method.${key}`, value);
		else if (Object.hasOwn(NAMED_PARAMETERS, key))
			checkOneOf(`method.${key}`, value, NAMED_PARAMETERS[key]!);
		else if (key !== 'elevationCorrection')
			throw new RangeError(`unknown method parameter '${key}'`);
	}
	if (method.fajrAngle === undefined && method.seasonalRule === undefined)
		throw new RangeError('method needs a fajrAngle');
	if (method.ishaAngle === undefined && method.ishaMinutes === undefined && !method.shafaq)
		throw new RangeError('method needs an ishaAngle or ishaMinutes');
}

function checkOptions(o: PrayerTimesOptions): void {
	checkNumber('lat', o.lat, -90, 90);
	checkNumber('lng', o.lng, -180, 180);
	// Without this, a missing zone would silently become the machine's own.
	if (typeof o.timeZone !== 'string' || o.timeZone === '')
		throw new RangeError("timeZone is required, for example 'Asia/Riyadh'");
	if (typeof o.method !== 'string') checkParameters(o.method);
	if (o.asr !== undefined) checkOneOf('asr', o.asr, ['standard', 'hanafi']);
	if (o.match !== undefined) checkOneOf('match', o.match, ['cautious', 'closest']);
	if (o.highLatitude !== undefined)
		checkOneOf('highLatitude', o.highLatitude, ['none', ...Object.keys(HIGH_LATITUDE_RULES)]);
	if (o.elevation !== undefined) checkNumber('elevation', o.elevation);
	if (o.imsakMinutes !== undefined) checkNumber('imsakMinutes', o.imsakMinutes, 0, 120);
	for (const [name, minutes] of Object.entries(o.adjustments ?? {})) {
		checkOneOf('adjustments', name, [...PRAYERS, 'sunrise']);
		if (minutes !== undefined) checkNumber(`adjustments.${name}`, minutes);
	}
}

function stepsFor(o: PrayerTimesOptions, version: MethodParameters): readonly HighLatitudeStep[] {
	const rule =
		o.highLatitude ?? (typeof o.method === 'string' ? OWN_RULE[o.method] : undefined) ?? 'none';
	return rule === 'none' || version.seasonalRule ? [] : HIGH_LATITUDE_RULES[rule];
}

/** Prayer times of one place on one local date. */
export function prayerTimes(options: PrayerTimesOptions): PrayerTimes {
	checkOptions(options);
	const when = options.date ?? new Date();
	return timesOn(
		options,
		dayNumber(typeof when === 'string' ? when : localDate(when, options.timeZone))
	);
}

function timesOn(options: PrayerTimesOptions, day: number): PrayerTimes {
	const { lat, lng, timeZone, method, adjustments } = options;
	const date = isoDate(day);
	const version =
		typeof method === 'string' ? versionOn(method, date, options.match ?? 'cautious') : method;
	const offset = utcOffset(day, timeZone);
	// The engine solves the sun on a UT date. Zones more than 12 h from local mean time (Kiritimati, Tonga, Samoa)
	// need the neighbouring one for the results to fall on the requested local date.
	const solarDay = day - Math.floor((12 - lng / 15 + offset) / 24);

	let times: Times;
	try {
		times = compute(version, solarDay, lat, lng, {
			offset,
			asr: options.asr,
			ramadan:
				version.ishaRamadanMinutes !== undefined && (options.ramadan ?? isRamadan(day)),
			highLatitude: stepsFor(options, version),
			elevation: options.elevation,
			imsakMinutes: options.imsakMinutes
		});
	} catch (e) {
		if (!(e instanceof Error && e.message === NO_SUNRISE)) throw e;
		times = {}; // polar day or night
	}

	const midnight = solarDay * DAY_MS - offset * 60 * MIN_MS;
	for (const name of Object.keys(times) as TimeName[])
		times[name] = roundMin(times[name]!, name, name === 'suhoorEnd' ? 'down' : version.rounding);
	// Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next:
	// Fajr after sunrise, Asr before Dhuhr, Isha before Maghrib. Such a time means nothing.
	if (times.fajr! >= times.sunrise!) {
		delete times.fajr;
		delete times.suhoorEnd;
		delete times.imsak;
	}
	if (times.asr! <= times.dhuhr! || times.asr! >= times.maghrib!) delete times.asr;
	if (times.isha! <= times.maghrib!) delete times.isha;

	const at = (name: TimeName, latest?: Date | null): Date | null => {
		const minutes = times[name];
		if (minutes === undefined) return null;
		const extra = adjustments?.[name as Prayer | 'sunrise'] ?? 0;
		const ms = Math.round(midnight + (minutes + extra) * MIN_MS);
		return new Date(latest ? Math.min(ms, latest.getTime()) : ms);
	};
	const fajr = at('fajr');
	return {
		date,
		imsak: at('imsak', fajr),
		suhoorEnd: at('suhoorEnd', fajr),
		fajr,
		sunrise: at('sunrise'),
		dhuhr: at('dhuhr'),
		asr: at('asr'),
		sunset: at('sunset'),
		maghrib: at('maghrib'),
		isha: at('isha')
	};
}

export interface PrayerNow {
	/** The prayer whose time it is; null between sunrise and Dhuhr. */
	current: Prayer | null;
	next: Prayer | null;
	nextAt: Date | null;
}

/** The current and next prayer at an instant (default: now), across midnight. */
export function prayerAt(
	options: Omit<PrayerTimesOptions, 'date'>,
	instant: Date = new Date()
): PrayerNow {
	checkOptions(options);
	const today = dayNumber(localDate(instant, options.timeZone));
	const events = [-1, 0, 1]
		.flatMap((n) => {
			const day = timesOn(options, today + n);
			return [
				...PRAYERS.map((prayer) => ({ prayer, at: day[prayer] })),
				{ prayer: null, at: day.sunrise }
			];
		})
		.filter((e): e is { prayer: Prayer | null; at: Date } => e.at !== null)
		.sort((a, b) => a.at.getTime() - b.at.getTime());
	const next = events.find((e) => e.prayer !== null && e.at > instant);
	return {
		current: events.findLast((e) => e.at <= instant)?.prayer ?? null,
		next: next?.prayer ?? null,
		nextAt: next?.at ?? null
	};
}

const KAABA = { lat: 21.4225, lng: 39.8262 };

/** Direction of the Kaaba along the great circle, in degrees clockwise from true north, [0, 360). */
export function qibla(lat: number, lng: number): number {
	checkNumber('lat', lat, -90, 90);
	checkNumber('lng', lng, -180, 180);
	const rad = Math.PI / 180;
	const dLng = (KAABA.lng - lng) * rad;
	const east = Math.sin(dLng) * Math.cos(KAABA.lat * rad);
	const north =
		Math.cos(lat * rad) * Math.sin(KAABA.lat * rad) -
		Math.sin(lat * rad) * Math.cos(KAABA.lat * rad) * Math.cos(dLng);
	return (Math.atan2(east, north) / rad + 360) % 360;
}
