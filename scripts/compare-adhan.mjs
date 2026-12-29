// Maintainers only: the figures of "Compared with adhan" in README.md.
//
// Usage: npm run build && TZ=UTC node scripts/compare-adhan.mjs <days.json> <folder of the unpacked npm package adhan>
// The first file is the private one described in fit-closest.mjs. Each authority is compared by the method adhan's guide
// names for it, with that guide's 30 minutes more for Isha in Ramadan at Makkah.
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { resolve } from 'node:path';
import { prayerTimes } from '../dist/index.js';

const [days, folder] = process.argv.slice(2);
const adhan = createRequire(import.meta.url)(resolve(folder, 'lib/cjs/Adhan.js'));
const NAMES = {
	'umm-al-qura': 'UmmAlQura', diyanet: 'Turkey', egypt: 'Egyptian', 'awqaf-ae': 'Dubai', qatar: 'Qatar',
	'moonsighting-committee': 'MoonsightingCommittee', muis: 'Singapore', jakim: 'Singapore',
	kuwait: 'Kuwait', kemenag: 'Singapore'
};
/** Malaysia has used 18 degrees for Fajr since 2020; adhan's method for it still has 20. Scored both ways. */
const ANGLES = { jakim: 18 };
const scores = {};
for (const { m, d, lat, lon, off, asr, ram, t: printed } of JSON.parse(readFileSync(days, 'utf8'))) {
	const method = m.replaceAll('_', '-');
	if (!NAMES[method]) continue;
	const score = (scores[method] ??= { times: 0, adhanSame: 0, adhanWithinOne: 0, same: 0, withinOne: 0, cautiousSame: 0, adhanSameByAngle: 0, adhanWithinOneByAngle: 0 });
	const params = adhan.CalculationMethod[NAMES[method]]();
	if (asr === 'hanafi') params.madhab = adhan.Madhab.Hanafi;
	if (method === 'umm-al-qura' && ram) params.adjustments.isha = 30;
	const [y, month, day] = d.split('-').map(Number);
	const run = () => new adhan.PrayerTimes(new adhan.Coordinates(lat, lon), new Date(y, month - 1, day), params);
	const theirs = run();
	if (ANGLES[method]) params.fajrAngle = ANGLES[method];
	const byAngle = run();
	const minutes = Math.round(Math.abs(off) * 60);
	const timeZone = `${off < 0 ? '-' : '+'}${String(Math.floor(minutes / 60)).padStart(2, '0')}:${String(minutes % 60).padStart(2, '0')}`;
	const place = { lat, lng: lon, timeZone, method, date: d, asr };
	const ours = prayerTimes({ ...place, match: 'closest' });
	const cautious = prayerTimes(place);
	const midnight = Date.UTC(y, month - 1, day) - off * 3_600_000;
	/** Whole minutes from the printed time, across midnight where that is nearer. */
	const gap = (time, prayer) => (time ? Math.abs(Math.round(((((time - midnight) / 60_000 - printed[prayer] + 720) % 1440) + 1440) % 1440 - 720)) : Infinity);
	for (const prayer of Object.keys(printed)) {
		if (printed[prayer] == null) continue;
		const [a, b] = [gap(theirs[prayer], prayer), gap(ours[prayer], prayer)];
		score.times++;
		score.adhanSame += a === 0;
		score.adhanWithinOne += a <= 1;
		score.same += b === 0;
		score.withinOne += b <= 1;
		score.cautiousSame += gap(cautious[prayer], prayer) === 0;
		score.adhanSameByAngle += gap(byAngle[prayer], prayer) === 0;
		score.adhanWithinOneByAngle += gap(byAngle[prayer], prayer) <= 1;
	}
}
for (const [method, { times, ...rest }] of Object.entries(scores))
	console.log(method, times, Object.entries(rest).map(([k, v]) => `${k} ${((100 * v) / times).toFixed(1)}%`).join(', '));
