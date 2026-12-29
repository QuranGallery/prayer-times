/** Types for prayer-times.mjs, 0.1.4. MIT License, Copyright (c) 2026 Quran Gallery. */
export type MethodId = 'afghanistan' | 'algeria' | 'awqaf-ae' | 'awqaf-quds' | 'bangladesh' | 'bosnia' | 'brunei' | 'diyanet' | 'dum-rf' | 'egypt' | 'grande-mosquee-paris' | 'iraq' | 'isna' | 'jakim' | 'jordan' | 'karachi' | 'kazakhstan' | 'kemenag' | 'kuwait' | 'libya-awqaf' | 'mjc' | 'moonsighting-committee' | 'morocco' | 'muftiyat-kg' | 'muhammadiyah' | 'muis' | 'mwl' | 'oman-mara' | 'qatar' | 'qmi-azerbaijan' | 'tatarstan' | 'tunisia' | 'umm-al-qura' | 'uoif' | 'uzbekistan' | 'wifaq-ul-ulama' | 'yemen-awqaf';
export type HighLatitudeRule = 'angle-based' | 'one-seventh' | 'middle-of-night' | 'one-seventh-isha-summer' | 'tatarstan' | 'wifaq-ul-ulama' | 'nearest-latitude' | 'nearest-latitude-minutes';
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
/** Prayer times of one place on one local date. */
export declare function prayerTimes(options: PrayerTimesOptions): PrayerTimes;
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
/** Parts of the night that begins at this date's sunset and ends at the next Fajr. Null where one of the two is missing. */
export declare function nightParts(options: PrayerTimesOptions): NightParts;
/** Parts of the day of fasting, from Fajr to sunset. */
export interface DayParts {
    /** When a quarter has passed, rounded up: from here Duha is at its best. */
    quarter: Date | null;
    /** Halfway, rounded down: in the Hanafi school a fast of Ramadan can be intended until just before it. */
    middle: Date | null;
}
/** Parts of the day from this date's Fajr to its sunset. Null where one of the two is missing. */
export declare function dayParts(options: PrayerTimesOptions): DayParts;
export interface PrayerNow {
    /** The prayer whose time it is; null between sunrise and Dhuhr. */
    current: Prayer | null;
    next: Prayer | null;
    nextAt: Date | null;
}
/** The current and next prayer at an instant (default: now), across midnight. */
export declare function prayerAt(options: Omit<PrayerTimesOptions, 'date'>, instant?: Date): PrayerNow;
/** Direction of the Kaaba along the great circle, in degrees clockwise from true north, [0, 360). */
export declare function qibla(lat: number, lng: number): number;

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
/** Who issues each method, and the document each version was taken from. */
export declare const methods: Record<MethodId, MethodInfo>;
