// Results printed in the books, next to what the engine gives for the same input.
import { compute, sun } from '../dist/engine.js';
import { qibla } from '../dist/index.js';

const JD_1970 = 2440587.5;
const RAD = Math.PI / 180;
const dms = (d, m = 0, s = 0) => d + m / 60 + s / 3600;
const day = (y, m, d) => Date.UTC(y, m - 1, d) / 864e5;

// Al-Marrakushi, latitude 30: red twilight ends at 16 degrees, dawn is at 20, the horizon is geometric.
const arcs = (date) => {
	const t = compute({ fajrAngle: 20, ishaAngle: 16, sunriseAltitude: 0 }, date, 30, 0, { offset: 0 });
	return { dawn: (t.sunrise - t.fajr) / 4, dusk: (t.isha - t.sunset) / 4 };
};
const [aries, cancer, capricorn] = [arcs(day(2026, 3, 20)), arcs(day(2026, 6, 21)), arcs(day(2026, 12, 21))];

// Riyadh journal 3/327-328: 13 February 1975, 18 degrees, the sun's centre on the horizon.
const riyadh = compute({ fajrAngle: 18, ishaAngle: 18, sunriseAltitude: 0 }, day(1975, 2, 13), 24.6, 46.7, { offset: 3 });

// Al-Marrakushi p. 268: the sun overhead at noon.
const overhead = () => {
	const date = day(2026, 3, 20);
	const [decl] = sun(date + JD_1970 + 0.5);
	const t = compute({ asrShadow: 'noon' }, date, decl, 0, { offset: 0 });
	const hour = ((t.asr - t.dhuhr) / 4) * RAD;
	return Math.asin(Math.sin(decl * RAD) ** 2 + Math.cos(decl * RAD) ** 2 * Math.cos(hour)) / RAD;
};

// Noon where the sun stands over Makka, or over the point opposite it. The page gives no year.
const over = (date, side) => compute({}, date, side * 21.4225, side > 0 ? 39.8262 : 39.8262 - 180, { offset: 0 }).dhuhr;
const [declination, equation] = sun(2448908.5);
const M = 'al-Marrākushī';
const J = 'Majallat al-Buḥūth';
const Q = 'IslamQA';

/**
 * { book, at, what, printed, engine, unit, within }; `note` where the printed number needs a word, and `corrected`,
 * the number to compare with, where it is a misprint.
 */
export const EXAMPLES = [
	{ book: Q, at: '5/902', what: 'The sun over Makka, 28 May, GMT', printed: 9 * 60 + 18, engine: over(day(2026, 5, 28), 1), unit: 'time', within: 1 },
	{ book: Q, at: '5/902', what: 'The sun over Makka, 16 July, GMT', printed: 9 * 60 + 27, engine: over(day(2026, 7, 16), 1), unit: 'time', within: 1 },
	{ book: Q, at: '5/902', what: 'The sun opposite Makka, 28 November, GMT', printed: 21 * 60 + 9, engine: over(day(2026, 11, 28), -1), unit: 'time', within: 1 },
	{
		book: Q, at: '5/902', what: 'The sun opposite Makka, 13 January, GMT', printed: 21 * 60 + 9, corrected: 21 * 60 + 29, engine: over(day(2026, 1, 13), -1), unit: 'time', within: 1,
		note: 'The page repeats the time of November. Noon in January is about 20 minutes later there, because of the equation of time; we compare with 21:29.'
	},
	{ book: M, at: 'p. 297', what: 'Dawn to sunrise, sun entering Aries', printed: dms(23, 16), engine: aries.dawn, unit: '°', within: 0.1 },
	{ book: M, at: 'p. 297', what: 'Dawn to sunrise, sun entering Cancer', printed: dms(28, 29), engine: cancer.dawn, unit: '°', within: 0.1 },
	{
		book: M, at: 'p. 297', what: 'Dawn to sunrise, sun entering Capricorn', printed: dms(24, 15), corrected: dms(24, 54), engine: capricorn.dawn, unit: '°', within: 0.1,
		note: 'A misprint: the page’s own steps give 24°54′ (24.90°), which is what we compare with: half the night is 84°32′ + 20°4′ = 104°36′ (p. 298), less 79°42′.'
	},
	{ book: M, at: 'p. 298', what: 'Sunset to end of twilight, Capricorn', printed: dms(20, 4), engine: capricorn.dusk, unit: '°', within: 0.1 },
	{ book: M, at: 'p. 298', what: 'Sunset to end of twilight, Aries', printed: dms(18, 33), engine: aries.dusk, unit: '°', within: 0.1 },
	{ book: M, at: 'p. 298', what: 'Sunset to end of twilight, Cancer', printed: dms(22, 13), engine: cancer.dusk, unit: '°', within: 0.1 },
	{ book: M, at: 'p. 268', what: 'Sun’s altitude at ʿAṣr when it was overhead at noon', printed: 45, engine: overhead(), unit: '°', within: 0.01 },
	{ book: J, at: '3/328', what: 'Riyadh, 13 February 1975: Fajr', printed: 5 * 60 + 12, engine: riyadh.fajr, unit: 'time', within: 1 },
	{ book: J, at: '3/328', what: 'Sunrise (centre of the sun)', printed: 6 * 60 + 33, engine: riyadh.sunrise, unit: 'time', within: 1 },
	{ book: J, at: '3/328', what: 'Dhuhr', printed: 12 * 60 + 7.5, engine: riyadh.dhuhr, unit: 'time', within: 1 },
	{ book: J, at: '3/328', what: 'ʿAṣr', printed: 15 * 60 + 21, engine: riyadh.asr, unit: 'time', within: 1 },
	{ book: J, at: '3/328', what: 'Maghrib (centre of the sun)', printed: 17 * 60 + 42, engine: riyadh.sunset, unit: 'time', within: 1 },
	{ book: J, at: '3/328', what: 'Isha', printed: 19 * 60 + 3, engine: riyadh.isha, unit: 'time', within: 1 },
	{
		book: 'al-Bīrūnī, Taḥdīd', at: 'p. 274', what: 'Qibla of Ghazna, from south towards west', printed: dms(70, 48, 15),
		engine: qibla(dms(33, 35), 39.8262 + dms(27, 22, 24)) - 180, unit: '°', within: 0.5,
		note: 'With his latitude and longitude difference. He puts Makka at latitude 21°40′; the engine has 21°25′, which explains the difference: with his figure the same formula gives 70.78°. The page prints the longitude difference as 26;22,24, but his longitudes (94;22,24 and 67;0) and his sine need 27;22,24.'
	},
	{ book: 'Meeus', at: 'p. 153, example 24.a', what: 'Sun’s declination, 13 October 1992', printed: -7.78507, engine: declination, unit: '°', within: 0.0001 },
	{ book: 'Meeus', at: 'p. 173, example 27.b', what: 'Equation of time, the same day', printed: 13 + 42.7 / 60, engine: equation, unit: 'min', within: 0.002 }
];
