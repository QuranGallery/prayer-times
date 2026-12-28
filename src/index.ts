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
		/** The authority's own document; null when none was found. */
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
	/** Minutes to add to individual times, after rounding. */
	adjustments?: Partial<Record<Prayer | 'sunrise', number>>;
}

/** Instants, or null where the method gives no such time on that day at that place. */
export interface PrayerTimes extends Record<Prayer, Date | null> {
	/** The place's local date, 'YYYY-MM-DD'. */
	date: string;
	imsak: Date | null;
	/** A cautious end of suhoor: rounded down, without any margin that would push it past Fajr. */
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

function utcMidnight(date: string): number {
	const ms = /^\d{4}-\d{2}-\d{2}$/.test(date) ? Date.parse(`${date}T00:00:00Z`) : NaN;
	// The round trip also rejects days that do not exist, such as 30 February.
	if (Number.isNaN(ms) || new Date(ms).toISOString().slice(0, 10) !== date)
		throw new RangeError(`invalid date '${date}': expected YYYY-MM-DD`);
	return ms;
}

const addDays = (date: string, n: number) =>
	new Date(utcMidnight(date) + n * DAY_MS).toISOString().slice(0, 10);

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

function isRamadan(date: string): boolean {
	hijriMonth ??= new Intl.DateTimeFormat('en-US-u-ca-islamic-umalqura-nu-latn', {
		month: 'numeric',
		timeZone: 'UTC'
	});
	if (hijriMonth.resolvedOptions().calendar !== 'islamic-umalqura')
		throw new Error('this runtime has no Umm al-Qura calendar: pass the `ramadan` option');
	const month = hijriMonth.formatToParts(utcMidnight(date)).find((p) => p.type === 'month');
	return month?.value === '9';
}

function versionOn(method: string, date: string): MethodVersion {
	if (!Object.hasOwn(METHODS, method)) throw new RangeError(`unknown method '${method}'`);
	const versions: MethodVersion[] = METHODS[method as MethodId];
	const version = versions.findLast(
		(v) => (v.from ?? '') <= date && (v.until === undefined || date < v.until)
	);
	if (!version) throw new RangeError(`method '${method}' has no version in force on ${date}`);
	return version;
}

function checkRange(name: string, value: number, limit: number): void {
	if (!(Math.abs(value) <= limit))
		throw new RangeError(`${name} must be between -${limit} and ${limit}, got ${value}`);
}

function stepsFor(o: PrayerTimesOptions, version: MethodParameters): readonly HighLatitudeStep[] {
	const rule =
		o.highLatitude ?? (typeof o.method === 'string' ? OWN_RULE[o.method] : undefined) ?? 'none';
	if (rule !== 'none' && !Object.hasOwn(HIGH_LATITUDE_RULES, rule))
		throw new RangeError(`unknown highLatitude rule '${rule}'`);
	return rule === 'none' || version.seasonalRule ? [] : HIGH_LATITUDE_RULES[rule];
}

/** Prayer times of one place on one local date. */
export function prayerTimes(options: PrayerTimesOptions): PrayerTimes {
	const { lat, lng, timeZone, asr = 'standard' } = options;
	checkRange('lat', lat, 90);
	checkRange('lng', lng, 180);
	if (asr !== 'standard' && asr !== 'hanafi') throw new RangeError(`unknown asr school '${asr}'`);
	const when = options.date ?? new Date();
	const date = typeof when === 'string' ? when : localDate(when, timeZone);
	utcMidnight(date);

	const version =
		typeof options.method === 'string' ? versionOn(options.method, date) : options.method;
	const offset = utcOffset(date, timeZone);
	// The engine solves the sun on a UT date. Zones more than 12 h from local mean time (Kiritimati, Tonga, Samoa)
	// need the neighbouring one for the results to fall on the requested local date.
	const solarDate = addDays(date, -Math.floor((12 - lng / 15 + offset) / 24));

	let times: Times;
	try {
		times = compute(version, solarDate, lat, lng, timeZone, {
			asr,
			offset,
			ramadan:
				version.ishaRamadanMinutes !== undefined && (options.ramadan ?? isRamadan(date)),
			highLatitude: stepsFor(options, version),
			elevation: options.elevation,
			imsakMinutes: options.imsakMinutes
		});
	} catch (e) {
		if (!(e instanceof Error && e.message === NO_SUNRISE)) throw e;
		times = {}; // polar day or night
	}

	const midnight = utcMidnight(solarDate) - offset * 60 * MIN_MS;
	const at = (name: TimeName, rounding = version.rounding): Date | null => {
		const minutes = times[name];
		if (minutes === undefined) return null;
		const extra = options.adjustments?.[name as Prayer | 'sunrise'] ?? 0;
		return new Date(Math.round(midnight + (roundMin(minutes, name, rounding) + extra) * MIN_MS));
	};
	return {
		date,
		imsak: at('imsak'),
		suhoorEnd: at('suhoorEnd', 'down'),
		fajr: at('fajr'),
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
	const today = localDate(instant, options.timeZone);
	const events = [-1, 0, 1]
		.flatMap((n) => {
			const day = prayerTimes({ ...options, date: addDays(today, n) });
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
	checkRange('lat', lat, 90);
	checkRange('lng', lng, 180);
	const rad = Math.PI / 180;
	const dLng = (KAABA.lng - lng) * rad;
	const east = Math.sin(dLng) * Math.cos(KAABA.lat * rad);
	const north =
		Math.cos(lat * rad) * Math.sin(KAABA.lat * rad) -
		Math.sin(lat * rad) * Math.cos(KAABA.lat * rad) * Math.cos(dLng);
	return (Math.atan2(east, north) / rad + 360) % 360;
}
