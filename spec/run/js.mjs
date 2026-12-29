// Checks the built JavaScript files in drop-in/ against spec/cases.json. Usage: node spec/run/js.mjs
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (path) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const cases = JSON.parse(read('spec/cases.json'));
const script = (file) => {
	const page = vm.createContext({ Intl, Date, RangeError });
	vm.runInContext(read(file), page);
	return vm.runInContext('PrayerTimes', page);
};
const required = (file) => {
	const module = { exports: {} };
	new Function('module', read(file))(module);
	return module.exports;
};

let failed = 0;
for (const [name, api, light] of [
	['import', await import('../../drop-in/prayer-times.mjs')],
	['script tag', script('drop-in/prayer-times.js')],
	['require', required('drop-in/prayer-times.js')],
	['light import', await import('../../drop-in/prayer-times-light.mjs'), true],
	['light script tag', script('drop-in/prayer-times-light.js'), true],
	['light require', required('drop-in/prayer-times-light.js'), true]
]) {
	let total = 0;
	/** The light files refuse the cases with `match: 'closest'`, and must do so. */
	const known = (list) =>
		list.filter(([o]) => {
			total++;
			if (!light || o.match !== 'closest') return true;
			let refused = false;
			try {
				api.prayerTimes(o);
			} catch (e) {
				refused = e instanceof RangeError;
			}
			check(refused, 'light accepted', o);
			return false;
		});
	const failures = [];
	const check = (ok, ...what) => ok || failures.push(JSON.stringify(what));
	for (const [o, expected] of known(cases.times)) {
		const t = api.prayerTimes(o);
		for (const [n, minutes] of Object.entries(expected)) {
			const got = t[n] && (+t[n] - Date.parse(t.date)) / 6e4;
			check(got === minutes || Math.abs(got - minutes) < 1e-4, o, n, minutes, got);
		}
	}
	for (const [o, instant, current, next, at] of known(cases.now)) {
		const r = api.prayerAt(o, new Date(instant));
		check(r.current === current && r.next === next && +(r.nextAt ?? 0) === (at ? Date.parse(at) : 0), o, instant, r);
	}
	for (const [o, ...expected] of known(cases.night)) {
		const parts = api.nightParts(o);
		const got = [parts.firstThird, parts.midnight, parts.lastThird, parts.lastSixth].map((at) => at && (+at - Date.parse(o.date)) / 6e4);
		check(String(got) === String(expected), 'night', o, expected, got);
	}
	for (const [o, ...expected] of known(cases.day)) {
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
	total += cases.qibla.length + cases.invalid.length;
	console.log(`javascript (${name}): ${total} cases, ${failures.length} failures`);
	failed += failures.length;
}
process.exitCode = failed ? 1 : 0;
