// Checks the built JavaScript files in drop-in/ against spec/cases.json. Usage: node spec/run/js.mjs
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (path) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const cases = JSON.parse(read('spec/cases.json'));
const source = read('drop-in/prayer-times.js');
const page = vm.createContext({ Intl, Date, RangeError });
vm.runInContext(source, page); // as a script tag
const module = { exports: {} };
new Function('module', source)(module); // as a CommonJS module

let failed = 0;
for (const [name, api] of [
	['import', await import('../../drop-in/prayer-times.mjs')],
	['script tag', vm.runInContext('PrayerTimes', page)],
	['require', module.exports]
]) {
	const failures = [];
	const check = (ok, ...what) => ok || failures.push(JSON.stringify(what));
	for (const [o, expected] of cases.times) {
		const t = api.prayerTimes(o);
		for (const [n, minutes] of Object.entries(expected)) {
			const got = t[n] && (+t[n] - Date.parse(t.date)) / 6e4;
			check(got === minutes || Math.abs(got - minutes) < 1e-4, o, n, minutes, got);
		}
	}
	for (const [o, instant, current, next, at] of cases.now) {
		const r = api.prayerAt(o, new Date(instant));
		check(r.current === current && r.next === next && +(r.nextAt ?? 0) === (at ? Date.parse(at) : 0), o, instant, r);
	}
	for (const [o, ...expected] of cases.night) {
		const parts = api.nightParts(o);
		const got = [parts.firstThird, parts.midnight, parts.lastThird, parts.lastSixth].map((at) => at && (+at - Date.parse(o.date)) / 6e4);
		check(String(got) === String(expected), 'night', o, expected, got);
	}
	for (const [o, ...expected] of cases.day) {
		const parts = api.dayParts(o);
		const got = [parts.quarter, parts.middle].map((at) => at && (+at - Date.parse(o.date)) / 6e4);
		check(String(got) === String(expected), 'day', o, expected, got);
	}
	for (const [lat, lng, degrees] of cases.qibla) check(Math.abs(api.qibla(lat, lng) - degrees) < 1e-5, lat, lng);
	for (const bad of cases.invalid) {
		let refused = false;
		try {
			api.prayerTimes({ ...cases.valid, ...bad });
		} catch (e) {
			refused = e instanceof RangeError;
		}
		check(refused, 'accepted', bad);
	}
	console.log(failures.slice(0, 20).join('\n'));
	const total = cases.times.length + cases.now.length + cases.night.length + cases.day.length + cases.qibla.length + cases.invalid.length;
	console.log(`javascript (${name}): ${total} cases, ${failures.length} failures`);
	failed += failures.length;
}
process.exitCode = failed ? 1 : 0;
