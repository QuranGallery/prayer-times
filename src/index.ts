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
	type Times,
	type Town,
	type Tuning,
	type Rounding
} from './engine.js';
import { RAMADAN_LENGTHS, RAMADAN_STARTS } from './ramadan.js';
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
	/**
	 * Minutes needed to pray Isha before the next Fajr. With a `nearest-latitude` rule, an Isha angle that leaves no more is replaced
	 * as if twilight lasted all night. Default 0: only one that leaves nothing.
	 */
	ishaRoom?: number;
	/** Metres above sea level. Used only by methods that correct for elevation. */
	elevation?: number;
	/**
	 * Metres above the surrounding horizon, for someone up a tower or a mountain or in an aircraft: they see the sun
	 * longer than the people below. Moves sunrise, sunset, Maghrib and the end of suhoor, and what a method counts from
	 * them. Where a high-latitude rule has set Fajr, the end of suhoor follows that Fajr instead. Default 0.
	 */
	height?: number;
	/** Imsak as minutes before Fajr, rounded down by most methods. Without it, `imsak` is null. */
	imsakMinutes?: number;
	/** Override Ramadan detection (default: the Umm al-Qura calendar). Only changes `umm-al-qura`'s Isha and, with
	 * `match: 'closest'`, `muis`'s Maghrib. */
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
	if (Number.isNaN(ms) || date < '0001' || new Date(ms).getUTCDate() !== +date.slice(8))
		throw new RangeError(`invalid date '${date}': expected YYYY-MM-DD`);
	return ms / DAY_MS;
}

/** The day after the last one, which only the night before it needs, counts as the last. */
const LAST_DAY = Date.parse('9999-12-31') / DAY_MS;
const isoDate = (day: number) => new Date(Math.min(day, LAST_DAY) * DAY_MS).toISOString().slice(0, 10);

/** Also a date made in another window or frame. */
const isDate = (value: unknown): value is Date => Object.prototype.toString.call(value) === '[object Date]';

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
		if (dateFormats.size >= 64) dateFormats.clear();
		dateFormats.set(timeZone, format);
	}
	const p = Object.fromEntries(format.formatToParts(at).map((x) => [x.type, x.value]));
	return `${p.year!.padStart(4, '0')}-${p.month}-${p.day}`;
}

function isRamadan(day: number): boolean {
	const i = RAMADAN_STARTS.findLastIndex((start) => start <= day);
	const since = day - (RAMADAN_STARTS[i] ?? NaN);
	const beyond = i === RAMADAN_STARTS.length - 1 && since >= 30;
	if (Number.isNaN(since) || beyond) throw new RangeError('no Ramadan dates are known for that year: pass the `ramadan` option');
	return since < (RAMADAN_LENGTHS[i] === '0' ? 30 : 29);
}

/** Each fitted setting joined with its version, for a method as a whole or for one town. */
const closest = new Map<Tuning, MethodVersion & Tuning>();
const FITTABLE = ['fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha'] as const;
const unfitted = new Map<MethodParameters, { names: readonly string[]; rounding?: Rounding; margins: { fajr?: number; isha?: number } }>();

/**
 * Margins that keep 'cautious' from being early in every town whose table was compared, where the rule was worked out
 * from fewer of them. They belong to the version in force now.
 */
const WIDER: Record<string, MethodParameters & { towns?: Town[] }> = {
	'awqaf-quds': { sunriseSafetyMinutes: -2 },
	'dum-rf': { asrSafetyMinutes: 1, maghribSafetyMinutes: 6 },
	jakim: {
		fajrSafetyMinutes: 5,
		sunriseSafetyMinutes: -4,
		dhuhrSafetyMinutes: 5,
		asrSafetyMinutes: 5,
		maghribSafetyMinutes: 5,
		ishaSafetyMinutes: 5,
		// The Cameron Highlands see the sun longer than the plains.
		towns: [{ lat: 4.4155, lng: 101.3836, sunriseSafetyMinutes: -7, maghribSafetyMinutes: 7 }]
	},
	'qmi-azerbaijan': { ishaSafetyMinutes: 2 },
	tunisia: { maghribSafetyMinutes: 5, ishaSafetyMinutes: 4 }
};
const widened = new Map<object, MethodVersion>();

/** A town's published times serve the places around it. */
const TOWN_RADIUS_KM = 20;

function townNear(towns: Town[] | undefined, lat: number, lng: number): Town | undefined {
	let nearest: Town | undefined;
	let least = TOWN_RADIUS_KM;
	for (const town of towns ?? []) {
		const north = (town.lat - lat) * 111.2;
		const east = (town.lng - lng) * 111.2 * Math.cos((lat * Math.PI) / 180);
		const km = Math.hypot(north, east);
		if (km < least) [nearest, least] = [town, km];
	}
	return nearest;
}

interface Applied {
	version: MethodVersion & Tuning;
	/** Set when a town's own published times apply: its place is used instead of the one asked for. */
	town?: Town;
}

function versionOn(options: PrayerTimesOptions, method: string, date: string): Applied {
	if (!Object.hasOwn(METHODS, method)) throw new RangeError(`unknown method '${method}'`);
	const versions: MethodVersion[] = METHODS[method as MethodId];
	const i = versions.findLastIndex(
		(v) => (v.from ?? '') <= date && (v.until === undefined || date < v.until)
	);
	const version = versions[i];
	if (!version) throw new RangeError(`method '${method}' has no version in force on ${date}`);
	const general = options.match === 'closest' ? CLOSEST[method]?.[i] : undefined;
	if (!general) {
		const wider = options.match === 'closest' || version.until ? undefined : WIDER[method];
		if (!wider) return { version };
		const { towns, ...margins } = wider;
		const place = townNear(towns, options.lat, options.lng);
		let cautious = widened.get(place ?? version);
		if (!cautious) {
			const { lat: _lat, lng: _lng, ...own } = place ?? { lat: 0, lng: 0 };
			widened.set(place ?? version, (cautious = { ...version, ...margins, ...own }));
		}
		return { version: cautious };
	}
	const town = townNear(general.towns, options.lat, options.lng);
	const key = town ?? general;
	let fitted = closest.get(key);
	if (!fitted) {
		const { towns: _, ...shared } = general;
		const { lat: _lat, lng: _lng, ...own } = town ?? { lat: 0, lng: 0 };
		const margins: Tuning = { ...shared, ...own };
		fitted = { ...version, ...margins, rounding: 'nearest' };
		closest.set(key, fitted);
		// A time without a fitted margin keeps the authority's own rounding.
		const kept = FITTABLE.filter((name) => margins[`${name}SafetyMinutes`] === undefined);
		unfitted.set(fitted, { names: [...kept, 'sunset'], rounding: version.rounding, margins: { fajr: version.fajrSafetyMinutes, isha: version.ishaSafetyMinutes } });
	}
	return { version: fitted, town };
}

function roundingOf(version: MethodParameters, name: TimeName): Rounding | undefined {
	if (name === 'suhoorEnd') return 'down';
	const own = unfitted.get(version);
	return own?.names.includes(name === 'imsak' ? 'fajr' : name) ? own.rounding : version.rounding;
}

function checkNumber(name: string, value: unknown, min = -Infinity, max = Infinity): void {
	if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max)
		throw new RangeError(
			`${name} must be a number${min === -Infinity ? '' : ` from ${min} to ${max}`}, got ${String(value)}`
		);
}

function checkBoolean(name: string, value: unknown): void {
	if (typeof value !== 'boolean')
		throw new RangeError(`${name} must be true or false, got ${String(value)}`);
}

function checkInstant(name: string, value: unknown): void {
	if (!isDate(value) || Number.isNaN(value.getTime()))
		throw new RangeError(`${name} is not a valid date: ${String(value)}`);
	// Years before 1 have no calendar date in this form. A day is left for the place's offset.
	if (+value < Date.parse('0001-01-02') || +value >= Date.parse('9999-12-31'))
		throw new RangeError(`${name} is out of range: expected a year from 1 to 9999`);
}

function checkOneOf(name: string, value: unknown, allowed: readonly string[]): void {
	if (!allowed.includes(value as string))
		throw new RangeError(`${name} must be one of ${allowed.join(', ')}; got ${String(value)}`);
}

/** Adjustments and margins beyond a day are mistakes. */
const DAY_MIN = 1440;
/** Lowest and highest value of each numeric parameter. */
const NUMERIC_PARAMETERS: Record<string, readonly [number, number]> = {
	fajrAngle: [0, 90],
	ishaAngle: [0, 90],
	maghribAngle: [0, 90],
	sunriseAltitude: [-90, 90],
	ishaMinutes: [0, DAY_MIN],
	ishaRamadanMinutes: [0, DAY_MIN],
	maghribMinutes: [0, DAY_MIN],
	fajrSafetyMinutes: [-DAY_MIN, DAY_MIN],
	sunriseSafetyMinutes: [-DAY_MIN, DAY_MIN],
	dhuhrSafetyMinutes: [-DAY_MIN, DAY_MIN],
	asrSafetyMinutes: [-DAY_MIN, DAY_MIN],
	maghribSafetyMinutes: [-DAY_MIN, DAY_MIN],
	ishaSafetyMinutes: [-DAY_MIN, DAY_MIN]
};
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
		if (Object.hasOwn(NUMERIC_PARAMETERS, key))
			checkNumber(`method.${key}`, value, ...NUMERIC_PARAMETERS[key]!);
		else if (Object.hasOwn(NAMED_PARAMETERS, key))
			checkOneOf(`method.${key}`, value, NAMED_PARAMETERS[key]!);
		else if (key === 'elevationCorrection') checkBoolean(`method.${key}`, value);
		else
			throw new RangeError(`unknown method parameter '${key}'`);
	}
	if (method.seasonalRule) {
		if (method.shafaq === undefined && method.ishaMinutes === undefined)
			throw new RangeError('method.seasonalRule needs a shafaq or ishaMinutes');
		return;
	}
	if (method.shafaq) throw new RangeError('method.shafaq needs a seasonalRule');
	if (method.fajrAngle === undefined) throw new RangeError('method needs a fajrAngle');
	if (method.ishaAngle === undefined && method.ishaMinutes === undefined)
		throw new RangeError('method needs an ishaAngle or ishaMinutes');
}

/** Abbreviations that browsers read as some zone, often not the one meant: "AST" is Alaska, not Arabia. No IANA names. */
const ABBREVIATIONS = 'ACT AET AGT ART AST BET BST CAT CNT CST CTT EAT ECT IET IST JST MIT NET NST PLT PNT PRT PST SST VST'.split(' ');

const OPTIONS = [
	'lat', 'lng', 'timeZone', 'method', 'date', 'asr', 'highLatitude', 'ishaRoom', 'match', 'elevation', 'height', 'imsakMinutes',
	'ramadan', 'adjustments'
];
/** Names other libraries use. Left unnoticed they would give another school's Asr, or unadjusted times. */
const OTHER_NAMES: Record<string, string> = { madhab: 'asr', madhhab: 'asr', asrmethod: 'asr', adjustment: 'adjustments' };
const plain = (name: string) => name.replace(/[-_]/g, '').toLowerCase();

/** One letter missing, added or wrong. Short names are too close to other words. */
function nearly(name: string, option: string): boolean {
	// Words of their own, not misspellings: elevations, elevation_m, weight.
	if (option.length < 6 || Math.abs(name.length - option.length) > 1 || name[0] !== option[0] || name.startsWith(option))
		return false;
	let i = 0;
	while (i < name.length && name[i] === option[i]) i++;
	return (
		name.slice(i + 1) === option.slice(i + 1) || name.slice(i + 1) === option.slice(i) || name.slice(i) === option.slice(i + 1)
	);
}

/** Other fields may be there, as in a stored place with a name, but not a misspelt option: it would be ignored silently. */
function checkNames(o: object): void {
	for (const name of Object.keys(o)) {
		const meant = OPTIONS.includes(name) ? undefined : OPTIONS.find((option) => plain(option) === plain(name) || nearly(plain(name), plain(option))) ?? (Object.hasOwn(OTHER_NAMES, plain(name)) ? OTHER_NAMES[plain(name)] : undefined);
		if (meant) throw new RangeError(`unknown option '${name}': write ${meant}`);
	}
}

function checkOptions(o: PrayerTimesOptions): void {
	if (typeof o !== 'object' || o === null) throw new RangeError('the options are missing: lat, lng, timeZone and method');
	checkNames(o);
	checkNumber('lat', o.lat, -90, 90);
	checkNumber('lng', o.lng, -180, 180);
	// Without this, a missing zone would silently become the machine's own.
	if (typeof o.timeZone !== 'string' || o.timeZone === '')
		throw new RangeError("timeZone is required, for example 'Asia/Riyadh'");
	// tzdata's stand-in for "not set", which Cloudflare Workers take for UTC.
	if (o.timeZone.toUpperCase() === 'FACTORY') throw new RangeError("timeZone 'Factory' is not a place: write a name such as 'Asia/Riyadh'");
	if (ABBREVIATIONS.includes(o.timeZone.toUpperCase()))
		throw new RangeError(`timeZone '${o.timeZone}' is an abbreviation: write a name such as 'Asia/Riyadh'`);
	if (typeof o.method !== 'string') checkParameters(o.method);
	if (o.asr !== undefined) checkOneOf('asr', o.asr, ['standard', 'hanafi']);
	if (o.match !== undefined) checkOneOf('match', o.match, ['cautious', 'closest']);
	if (o.highLatitude !== undefined)
		checkOneOf('highLatitude', o.highLatitude, ['none', ...Object.keys(HIGH_LATITUDE_RULES)]);
	if (o.ishaRoom !== undefined) checkNumber('ishaRoom', o.ishaRoom, 0, 120);
	if (o.elevation !== undefined) checkNumber('elevation', o.elevation, -1000, 100_000);
	if (o.height !== undefined) checkNumber('height', o.height, 0, 100_000);
	if (o.ramadan !== undefined) checkBoolean('ramadan', o.ramadan);
	if (o.imsakMinutes !== undefined) checkNumber('imsakMinutes', o.imsakMinutes, 0, 120);
	if (o.adjustments === undefined) return;
	// Not a list or a Map, whose entries would go unnoticed.
	if (Object.prototype.toString.call(o.adjustments) !== '[object Object]')
		throw new RangeError('adjustments must be an object such as { dhuhr: 2 }');
	for (const [name, minutes] of Object.entries(o.adjustments)) {
		checkOneOf('adjustments', name, [...PRAYERS, 'sunrise']);
		if (minutes !== undefined) checkNumber(`adjustments.${name}`, minutes, -DAY_MIN, DAY_MIN);
	}
}

function stepsFor(o: PrayerTimesOptions, version: MethodParameters & Tuning): readonly HighLatitudeStep[] {
	const own = typeof o.method === 'string' ? OWN_RULE[o.method] : undefined;
	const rule = o.highLatitude ?? own ?? 'none';
	// The fitted rule is the method's own; another one the caller asks for comes before it.
	if (rule === own && version.nightRule) return version.nightRule;
	return rule === 'none' || version.seasonalRule ? [] : HIGH_LATITUDE_RULES[rule];
}

/** The authority's own margins, for a rule the caller chose: the fitted ones offset a fitted twilight. */
function ruleMargins({ method, highLatitude, match }: PrayerTimesOptions, version: MethodParameters) {
	if (match !== 'closest' || typeof method !== 'string' || !unfitted.has(version)) return undefined;
	if (highLatitude === undefined || highLatitude === OWN_RULE[method]) return undefined;
	return unfitted.get(version)!.margins;
}

/** A place that moved across the date line skipped a day, as Samoa did on 30 December 2011. */
const skipped = (day: number, timeZone: string) => utcOffset(day + 1, timeZone) - utcOffset(day, timeZone) >= 24;

/** Prayer times of one place on one local date. */
export function prayerTimes(options: PrayerTimesOptions): PrayerTimes {
	checkOptions(options);
	const { date = new Date(), timeZone } = options;
	if (typeof date === 'string') {
		const day = dayNumber(date);
		const times = timesOn(options, day);
		return skipped(day, timeZone) ? (Object.fromEntries(Object.keys(times).map((k) => [k, k === 'date' ? date : null])) as never) : times;
	}
	checkInstant('date', date);
	return timesOn(options, dayNumber(localDate(date, timeZone)));
}

function timesOn(options: PrayerTimesOptions, day: number): PrayerTimes {
	const times = uncappedTimesOn(options, day);
	const { dhuhr, isha } = times;
	// On short nights both can fall near the middle of the night, and margins can push Isha past the next day's Fajr.
	if (isha && !(dhuhr && isha.getTime() - dhuhr.getTime() < 9 * 60 * MIN_MS)) {
		const next = uncappedTimesOn(options, day + 1).fajr;
		if (next && +next - +isha <= (options.ishaRoom ?? 0) * MIN_MS) times.isha = uncappedTimesOn(options, day, options.ishaRoom ?? 0).isha;
		const evening = times.maghrib ?? times.sunset;
		// No Isha is left where the next Fajr comes before this evening's Maghrib.
		if (next && times.isha && next < times.isha) times.isha = evening && next > evening ? next : null;
	}
	return times;
}

function uncappedTimesOn(options: PrayerTimesOptions, day: number, borrowIsha?: number): PrayerTimes {
	const { timeZone, method, adjustments } = options;
	const date = isoDate(day);
	const { version, town }: Applied =
		typeof method === 'string' ? versionOn(options, method, date) : { version: method as MethodVersion };
	const { lat, lng } = town ?? options;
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
				(version.ishaRamadanMinutes ?? version.maghribRamadanMinutes) !== undefined &&
				(options.ramadan ?? isRamadan(day)),
			highLatitude: stepsFor(options, version),
			elevation: options.elevation,
			height: options.height,
			imsakMinutes: options.imsakMinutes,
			ruleMargins: ruleMargins(options, version),
			borrowIsha
		});
	} catch (e) {
		if (!(e instanceof Error && e.message === NO_SUNRISE)) throw e;
		times = {}; // polar day or night
	}

	const midnight = solarDay * DAY_MS - offset * 60 * MIN_MS;
	const late = times.maghrib! >= times.sunset!;
	for (const name of Object.keys(times) as TimeName[])
		times[name] = roundMin(times[name]!, name, roundingOf(version, name));
	// Sunset rounds up, and Maghrib may not.
	if (late && times.maghrib! < times.sunset!) times.sunset = times.maghrib;
	// Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next:
	// Fajr after sunrise, Dhuhr after sunset, Asr before Dhuhr, Isha before Maghrib. Such a time means nothing.
	if (times.fajr! >= times.sunrise!) {
		delete times.fajr;
		delete times.suhoorEnd;
		delete times.imsak;
	}
	if (times.asr! <= times.dhuhr! || times.asr! >= Math.min(times.maghrib ?? Infinity, times.sunset ?? Infinity))
		delete times.asr;
	if (times.dhuhr! <= times.sunrise! || times.dhuhr! >= times.sunset!) delete times.dhuhr;
	if (times.sunrise! >= times.sunset!) delete times.sunrise;
	if (times.isha! <= (times.maghrib ?? times.sunset)!) delete times.isha;

	const at = (name: TimeName, latest?: Date | null): Date | null => {
		const minutes = times[name];
		if (minutes === undefined) return null;
		// Imsak moves with Fajr.
		const extra = adjustments?.[(name === 'imsak' ? 'fajr' : name) as Prayer | 'sunrise'] ?? 0;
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

/** Parts of the night that begins on the given date. */
export interface NightParts {
	/** When the first third ends, rounded down: the preferred time of Isha ends here, in all four schools by one view. */
	firstThird: Date | null;
	/** Halfway from sunset to the next Fajr, rounded down. */
	midnight: Date | null;
	/** When the last third of that night begins, rounded up. */
	lastThird: Date | null;
	/** When the last sixth begins, rounded up: the time of suhoor. The best night prayer is from `midnight` until here. */
	lastSixth: Date | null;
}

const toMinute = (ms: number, round: (x: number) => number) => new Date(round(ms / MIN_MS) * MIN_MS);

/** Parts of the night that begins at this date's sunset and ends at the next Fajr. Null where one of the two is missing. */
export function nightParts(options: PrayerTimesOptions): NightParts {
	const { date, sunset } = prayerTimes(options);
	const tomorrow = dayNumber(date) + 1;
	const end = sunset && uncappedTimesOn(options, skipped(tomorrow, options.timeZone) ? tomorrow + 1 : tomorrow).fajr;
	if (!end || end <= sunset) return { firstThird: null, midnight: null, lastThird: null, lastSixth: null };
	const night = +end - +sunset;
	return {
		firstThird: toMinute(+sunset + night / 3, Math.floor),
		midnight: toMinute(+sunset + night / 2, Math.floor),
		lastThird: toMinute(+end - night / 3, Math.ceil),
		lastSixth: toMinute(+end - night / 6, Math.ceil)
	};
}

/** Parts of the day of fasting, from Fajr to sunset. */
export interface DayParts {
	/** When a quarter has passed, rounded up: from here Duha is at its best. */
	quarter: Date | null;
	/** Halfway, rounded down: in the Hanafi school a fast of Ramadan can be intended until just before it. */
	middle: Date | null;
}

/** Parts of the day from this date's Fajr to its sunset. Null where one of the two is missing. */
export function dayParts(options: PrayerTimesOptions): DayParts {
	const { fajr, sunset } = prayerTimes(options);
	if (!fajr || !sunset || sunset <= fajr) return { quarter: null, middle: null };
	const day = +sunset - +fajr;
	return { quarter: toMinute(+fajr + day / 4, Math.ceil), middle: toMinute(+fajr + day / 2, Math.floor) };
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
	if ((options as PrayerTimesOptions).date !== undefined) throw new RangeError('prayerAt takes an instant, not a date');
	checkInstant('instant', instant);
	const today = dayNumber(localDate(instant, options.timeZone));
	const events = [skipped(today - 1, options.timeZone) ? -2 : -1, 0, 1]
		.flatMap((n) => {
			const day = timesOn(options, today + n);
			return [
				...PRAYERS.map((prayer) => ({ prayer, at: day[prayer] })),
				// Where the sun never sets for someone high up, the day begins when it is lowest.
				// A day with no times at all ends the evening before it, 3 hours after midnight by the sun.
				{
					prayer: null,
					at: day.sunrise ?? new Date(day.dhuhr ? +day.dhuhr - 12 * 60 * MIN_MS : (today + n) * DAY_MS + (3 - options.lng / 15) * 60 * MIN_MS)
				}
			];
		})
		.filter((e): e is { prayer: Prayer | null; at: Date } => e.at !== null)
		// A Maghrib or Isha that would begin together with Fajr has no time of its own.
		.filter(
			(e, _, all) =>
				(e.prayer !== 'maghrib' && e.prayer !== 'isha') || !all.some((f) => f.prayer === 'fajr' && +f.at === +e.at)
		)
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
