// The cases every language must reproduce: spec/cases.json. Expected values are this engine's own results.

/** Repeatable random numbers (mulberry32). */
function random(seed) {
	return () => {
		seed = (seed + 0x6d2b79f5) | 0;
		let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
		t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
		return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
	};
}

const TIMES = ['imsak', 'suhoorEnd', 'fajr', 'sunrise', 'dhuhr', 'asr', 'sunset', 'maghrib', 'isha'];

export function makeCases(engine, data) {
	let next = random(20261229);
	const between = (a, b) => a + next() * (b - a);
	const pick = (list) => list[Math.floor(next() * list.length)];
	const round = (x, n = 4) => +x.toFixed(n);
	const date = (from, to) =>
		new Date(Math.floor(between(Date.UTC(from, 0, 1), Date.UTC(to, 0, 1)) / 864e5) * 864e5).toISOString().slice(0, 10);
	const zone = (lng) => {
		const half = Math.max(-24, Math.min(28, Math.round(lng / 7.5) + pick([0, 0, 1, 2])));
		const abs = Math.abs(half);
		return `${half < 0 ? '-' : '+'}${String(abs >> 1).padStart(2, '0')}:${abs % 2 ? '30' : '00'}`;
	};
	const place = (maxLat = 60) => {
		const lat = round(between(-maxLat, maxLat));
		const lng = round(between(-180, 180));
		return { lat, lng, timeZone: zone(lng) };
	};

	const times = [];
	const add = (options) => {
		const result = engine.prayerTimes(options);
		const midnight = Date.parse(result.date);
		times.push([
			options,
			Object.fromEntries(TIMES.map((n) => [n, result[n] && round((+result[n] - midnight) / 6e4, 5)]))
		]);
	};
	const extras = () => ({
		...(next() < 0.3 && { asr: 'hanafi' }),
		...(next() < 0.2 && { imsakMinutes: pick([5, 10, 20]) }),
		...(next() < 0.2 && { elevation: Math.round(between(0, 2500)) }),
		...(next() < 0.1 && { ramadan: next() < 0.5 }),
		...(next() < 0.1 && { adjustments: { [pick(['fajr', 'sunrise', 'dhuhr', 'isha'])]: pick([-3, 2, 5]) } })
	});
	// The newest rule has its own cases below: here it would change every one drawn after it.
	const rules = [...Object.keys(data.highLatitudeRules).filter((name) => name !== 'nearest-latitude-minutes'), 'none'];

	for (const [method, { versions }] of Object.entries(data.methods))
		for (const { from, until, cautious, closest } of versions) {
			const dates = [Math.max(1950, +(from ?? '1950').slice(0, 4) + 1), Math.min(2100, +(until ?? '2100').slice(0, 4))];
			if (dates[0] >= dates[1]) dates[0] = dates[1] - 1;
			const on = () => {
				for (;;) {
					const d = date(dates[0], dates[1] + 1);
					if ((from ?? '') <= d && (!until || d < until)) return d;
				}
			};
			for (const match of closest ? ['cautious', 'closest'] : ['cautious']) {
				const towns = (match === 'closest' ? closest : cautious).towns ?? [];
				for (const town of towns) {
					// At the town, and at the edge of its circle.
					for (const off of [0.01, 0.13]) {
						const lng = round(town.lng + off);
						add({ lat: round(town.lat + off), lng, timeZone: zone(lng), method, match, date: on(), ...extras() });
					}
				}
				for (let i = 0; i < 8; i++) add({ ...place(), method, match, date: on(), ...extras() });
				for (let i = 0; i < 4; i++)
					add({ ...place(68), method, match, date: on(), highLatitude: pick(rules), ...extras() });
			}
		}

	// High latitudes, short nights and polar days.
	for (let i = 0; i < 300; i++) {
		const lat = round(between(47, 72) * pick([1, 1, 1, -1]));
		const lng = round(between(-180, 180));
		add({
			lat, lng, timeZone: zone(lng),
			method: pick(Object.keys(data.methods)),
			match: pick(['cautious', 'closest']),
			date: `${pick([1999, 2024, 2025, 2026])}-${pick(['05', '06', '07', '08', '12'])}-${pick(['01', '09', '15', '22', '30'])}`,
			...(next() < 0.8 && { highLatitude: pick(rules) }),
			...extras()
		});
	}

	// Around the polar circles on the shortest days and nights, where margins push one time past the next.
	add({ lat: -69.2036, lng: 80.6448, timeZone: '+06:00', method: 'yemen-awqaf', date: '2059-05-29' });
	// A fitted sunrise after sunset, and a sunset that only the rounding puts after Maghrib.
	add({ lat: 68.0287826191768, lng: 44.527385991312286, timeZone: '+00:00', method: 'oman-mara', date: '2026-01-03', match: 'closest' });
	add({ lat: -67.45392965965621, lng: -76.33678481743522, timeZone: '+00:00', method: 'brunei', date: '2027-06-25', match: 'closest' });
	add({ lat: 62.96376098597597, lng: 164.90849380609973, timeZone: '+00:00', method: 'awqaf-quds', date: '2026-11-17', match: 'closest' });
	add({ lat: 65.85, lng: 18, timeZone: '+01:00', method: 'bosnia', date: '2027-06-28', match: 'closest' });
	for (const lat of [30, -30])
		for (const margins of [{ fajrSafetyMinutes: 120 }, { ishaSafetyMinutes: -120 }, { dhuhrSafetyMinutes: 400 }, { asrSafetyMinutes: -300 }])
			add({ lat, lng: 0, timeZone: '+00:00', method: { fajrAngle: 18, ishaAngle: 17, ...margins }, date: '2026-12-29', imsakMinutes: 10 });
	for (let i = 0; i < 250; i++) {
		const lng = round(between(-180, 180));
		add({
			lat: round(between(64.5, 68.5) * pick([1, -1])), lng, timeZone: zone(lng),
			method: pick(['yemen-awqaf', 'diyanet', 'libya-awqaf', 'umm-al-qura', 'jakim', 'mwl', 'egypt']),
			date: `${pick([2024, 2025, 2026])}-${pick(['05-25', '06-05', '06-12', '06-30', '07-10', '11-25', '12-05', '12-12', '12-30', '01-08'])}`,
			...(next() < 0.7 && { highLatitude: pick(rules) }),
			...extras()
		});
	}

	// The share of the night at latitude 45: missing twilight, days without a sunrise or a sunset, and no answer there either.
	for (let i = 0; i < 160; i++) {
		const lng = round(between(-180, 180));
		add({
			lat: round((i % 2 ? between(48.5, 65.5) : between(65.5, 90)) * pick([1, 1, -1])), lng, timeZone: zone(lng),
			method: pick(Object.keys(data.methods)),
			match: pick(['cautious', 'closest']),
			date: `${pick([2024, 2026, 2031])}-${pick(['05-20', '06-05', '06-21', '07-11', '07-25', '12-01', '12-21', '01-10'])}`,
			highLatitude: 'nearest-latitude',
			...extras()
		});
	}
	for (const [lat, angle, sunriseAltitude] of [[0, 67, -0.833], [10, 80, -30], [-10, 80, -30], [0, 80, 70], [50, 25, -0.833]])
		add({
			lat, lng: 0, timeZone: '+00:00', date: '2026-06-21', highLatitude: 'nearest-latitude',
			method: { fajrAngle: angle, ishaAngle: angle, sunriseAltitude }
		});

	// Days too short for a shadow, where Asr takes its share of the afternoon.
	for (const lat of [65.9, 66.3, 66.7, 67.1, -66.2, -66.9])
		for (const day of ['01', '08', '15', '21', '27'])
			add({
				lat, lng: 25.7, timeZone: '+02:00', date: `2026-${lat > 0 ? '12' : '06'}-${day}`, highLatitude: 'nearest-latitude',
				method: pick(['mwl', 'umm-al-qura', 'diyanet', 'egypt', 'moonsighting-committee']),
				...(next() < 0.5 && { asr: 'hanafi' })
			});

	// Up a tower or a mountain, or in an aircraft.
	for (let i = 0; i < 60; i++)
		add({
			...place(i % 3 ? 60 : 72), method: pick(Object.keys(data.methods)), match: pick(['cautious', 'closest']), date: date(2025, 2040),
			...(next() < 0.4 && { highLatitude: pick(rules) }), ...extras(), height: pick([0, 30, 828, 2500, 11000])
		});

	// So high, or so far north, that the sun never sets for the person though it does below; and where it sets for neither.
	for (const [lat, height] of [[65, 400], [65, 500], [66.9, 500], [59.9, 3000], [55, 11000], [-65, 500]])
		for (const highLatitude of ['none', 'nearest-latitude', 'middle-of-night'])
			for (const method of ['mwl', 'qmi-azerbaijan'])
				add({ lat, lng: 0, timeZone: '+00:00', method, date: lat > 0 ? '2026-06-21' : '2026-12-21', height, highLatitude });
	for (const method of ['moonsighting-committee', { fajrAngle: 18, ishaAngle: 17, dhuhrSafetyMinutes: 600 }, { fajrAngle: 18, ishaAngle: 17, asrSafetyMinutes: -600 }])
		add({ lat: 65, lng: 0, timeZone: '+00:00', method, date: '2026-06-21', height: 500 });
	for (const height of [600, 11000])
		add({ lat: 40.4, lng: 49.87, timeZone: '+04:00', method: 'qmi-azerbaijan', date: '2026-06-01', height });
	for (const method of ['jordan', 'morocco', 'mwl'])
		for (const elevation of [-430, 900])
			add({ lat: 31.5, lng: 35.5, timeZone: '+03:00', method, date: '2026-06-01', elevation, height: 100 });

	// Ramadan, the first and last days of it included.
	for (const [first, days] of data.ramadan.filter(([d]) => d > 3650 && d < 40000).filter((_, i) => i % 5 === 0))
		for (const day of [first - 1, first, first + days - 1, first + days])
			for (const [method, match] of [['umm-al-qura', 'cautious'], ['muis', 'closest']])
				add({
					lat: method === 'muis' ? 1.3521 : 21.4225,
					lng: method === 'muis' ? 103.8198 : 39.8262,
					timeZone: method === 'muis' ? '+08:00' : '+03:00',
					method, match,
					date: new Date(day * 864e5).toISOString().slice(0, 10)
				});

	// A caller's own parameters.
	for (let i = 0; i < 200; i++) {
		const seasonal = next() < 0.25;
		const minutes = next() < 0.3;
		const shafaq = seasonal && !minutes ? pick(['general', 'ahmer', 'abyad']) : undefined;
		const method = {
			fajrAngle: round(between(12, 20), 1),
			...(minutes ? { ishaMinutes: pick([75, 90, 120]) } : { ishaAngle: round(between(12, 20), 1) }),
			...(minutes && next() < 0.5 && { ishaRamadanMinutes: 120 }),
			...(seasonal && { seasonalRule: 'moonsighting_committee' }),
			...(shafaq && { shafaq }),
			...(next() < 0.2 && { maghribAngle: 4 }),
			...(next() < 0.2 && { maghribMinutes: 3 }),
			...(next() < 0.2 && { sunriseAltitude: -1.1 }),
			...(next() < 0.2 && { elevationCorrection: true }),
			...(next() < 0.2 && { sunPosition: 'daily_0h_ut' }),
			...(next() < 0.3 && { fajrSafetyMinutes: pick([-2, 1, 2.5]), sunriseSafetyMinutes: -2, asrSafetyMinutes: 1 }),
			rounding: pick(['nearest', 'up', 'down', 'safe', 'none'])
		};
		add({ ...place(66), method, date: date(1950, 2100), ...(next() < 0.4 && { highLatitude: pick(rules) }), ...extras() });
	}

	// Named zones, on the days around clock changes. Only past years: every time zone database agrees on them.
	const zones = [
		['Europe/London', 51.5074, -0.1278, ['2024-03-30', '2024-03-31', '2024-04-01', '2024-10-26', '2024-10-27', '2024-10-28']],
		['America/New_York', 40.7128, -74.006, ['2024-03-09', '2024-03-10', '2024-11-03', '2024-11-04']],
		['Africa/Casablanca', 33.5731, -7.5898, ['2024-03-09', '2024-03-10', '2024-04-14', '2024-04-15']],
		['Africa/Cairo', 30.0444, 31.2357, ['2024-04-25', '2024-04-26', '2024-10-31', '2024-11-01']],
		['Australia/Lord_Howe', -31.55, 159.08, ['2024-04-06', '2024-04-07', '2024-10-06']],
		['Asia/Kathmandu', 27.7172, 85.324, ['2024-07-01']],
		['Pacific/Apia', -13.8333, -171.7667, ['2011-12-29', '2011-12-30', '2011-12-31', '2020-06-01']],
		['Pacific/Kiritimati', 1.87, -157.4, ['2024-12-29']],
		['Asia/Riyadh', 21.4225, 39.8262, ['2024-03-11', '2024-12-29']]
	];
	for (const [timeZone, lat, lng, days] of zones)
		for (const day of days)
			for (const method of ['mwl', 'umm-al-qura', 'moonsighting-committee']) add({ lat, lng, timeZone, method, date: day });

	// Asr with Dhuhr in the last light before the polar night, and the first and last years.
	add({ lat: 89.5, lng: 0, timeZone: '+00:00', method: 'diyanet', date: '2025-09-24', height: 100 });
	add({ lat: 49.6, lng: -41.8, timeZone: '-18:00', method: 'moonsighting-committee', date: '9999-12-29' });
	add({ lat: 21.4225, lng: 39.8262, timeZone: '+03:00', method: 'mwl', date: '0001-01-02' });

	// The first and last days of a twilight, when the sun of noon would not get there.
	for (const day of [27, 28, 29, 30]) add({ lat: 51.5074, lng: -0.1278, timeZone: '+01:00', method: { fajrAngle: 17, ishaAngle: 17 }, date: `2026-05-${day}` });
	for (const day of [14, 15, 16, 17]) add({ lat: 51.5074, lng: -0.1278, timeZone: '+01:00', method: { fajrAngle: 17, ishaAngle: 17 }, date: `2026-07-${day}` });
	add({ lat: -50, lng: 0, timeZone: '+00:00', method: 'morocco', date: '1900-01-01' });

	// An interval of 0 in Ramadan is an interval, not a missing one.
	add({
		lat: 21.4225, lng: 39.8262, timeZone: '+03:00', date: '2026-03-01', ramadan: true,
		method: { fajrAngle: 18, ishaMinutes: 90, ishaRamadanMinutes: 0, ishaSafetyMinutes: 5 }
	});

	// Imsak is counted from the Fajr that is shown, whatever was added to it.
	for (const fajr of [30, -30]) add({ lat: 21.4225, lng: 39.8262, timeZone: '+03:00', method: 'mwl', date: '2026-06-01', imsakMinutes: 10, adjustments: { fajr } });

	const now = [];
	for (let i = 0; i < 200; i++) {
		const options = {
			...place(62),
			method: pick(Object.keys(data.methods)),
			...(next() < 0.5 && { match: 'closest' }),
			...(next() < 0.5 && { highLatitude: pick(rules) })
		};
		// After 2020, when every method has a version in force.
		const instant = new Date(Math.floor(between(Date.UTC(2027, 0, 1), Date.UTC(2040, 0, 1)) / 1000) * 1000);
		const r = engine.prayerAt(options, instant);
		now.push([options, instant.toISOString(), r.current, r.next, r.nextAt?.toISOString() ?? null]);
	}

	// An Isha that would begin together with Fajr is never the next prayer or the current one.
	for (const at of ['2026-08-10T23:00:00Z', '2026-08-11T01:00:00Z', '2026-08-11T03:00:00Z']) {
		const options = { lat: 58, lng: 0, timeZone: '+00:00', method: 'libya-awqaf', highLatitude: 'middle-of-night' };
		const r = engine.prayerAt(options, new Date(at));
		now.push([options, new Date(at).toISOString(), r.current, r.next, r.nextAt.toISOString()]);
	}

	// The same for a Maghrib, which an estimated Fajr can meet.
	for (const at of ['2026-06-09T00:19:00Z', '2026-06-09T00:20:00Z']) {
		const options = { lat: 65.5, lng: -20, timeZone: '+00:00', method: 'tatarstan' };
		const r = engine.prayerAt(options, new Date(at));
		now.push([options, new Date(at).toISOString(), r.current, r.next, r.nextAt.toISOString()]);
	}

	// The hours around the day that Samoa skipped: Isha of the 29th lasts until Fajr of the 31st.
	for (const at of ['2011-12-30T07:00:00Z', '2011-12-30T09:59:00Z', '2011-12-30T10:30:00Z', '2011-12-30T20:00:00Z', '2011-12-31T10:30:00Z']) {
		const options = { lat: -13.8333, lng: -171.7667, timeZone: 'Pacific/Apia', method: 'mwl' };
		const r = engine.prayerAt(options, new Date(at));
		now.push([options, new Date(at).toISOString(), r.current, r.next, r.nextAt?.toISOString() ?? null]);
	}

	// Someone so high that the sun never sets: Asr lasts until the sun is lowest, 12 hours before the next Dhuhr.
	for (const at of ['2026-06-20T23:00:00Z', '2026-06-21T00:01:00Z', '2026-06-21T00:03:00Z', '2026-06-21T09:00:00Z', '2026-06-21T13:00:00Z', '2026-06-21T23:30:00Z', '2026-06-22T00:30:00Z']) {
		const options = { lat: 65, lng: 0, timeZone: '+00:00', method: 'mwl', height: 500 };
		const r = engine.prayerAt(options, new Date(at));
		now.push([options, new Date(at).toISOString(), r.current, r.next, r.nextAt?.toISOString() ?? null]);
	}

	// The first day without any times: the evening prayer before it ends in the night. Midnight sun, polar night, far from 0 east.
	for (const [lat, lng, timeZone, method, instants] of [
		[67, 0, '+00:00', 'qatar', ['2026-06-02T01:20:00Z', '2026-06-02T01:26:00Z', '2026-06-02T02:59:00Z', '2026-06-02T03:01:00Z', '2026-06-02T12:00:00Z']],
		[67.5, 150, '+10:00', 'mwl', ['2026-05-31T13:00:00Z', '2026-05-31T18:00:00Z', '2026-06-01T02:00:00Z', '2026-11-30T12:00:00Z', '2026-12-05T02:00:00Z', '2026-12-10T02:00:00Z']]
	])
		for (const at of instants) {
			const options = { lat, lng, timeZone, method };
			const r = engine.prayerAt(options, new Date(at));
			now.push([options, new Date(at).toISOString(), r.current, r.next, r.nextAt?.toISOString() ?? null]);
		}

	// The night that begins on a date, the one before a skipped day and the two of a skipped day included.
	const minutesAfter = (day, at) => at && (+at - Date.parse(day)) / 6e4;
	const night = [];
	const addNight = (options) => {
		const parts = engine.nightParts(options);
		night.push([options, ...['firstThird', 'midnight', 'lastThird', 'lastSixth'].map((name) => minutesAfter(options.date, parts[name]))]);
	};
	for (let i = 0; i < 80; i++)
		addNight({
			...place(i % 4 ? 55 : 72), method: pick(Object.keys(data.methods)), date: date(2025, 2040),
			...(next() < 0.4 && { highLatitude: pick(rules) }), ...extras()
		});
	for (const day of ['2011-12-28', '2011-12-29', '2011-12-30', '2011-12-31'])
		addNight({ lat: -13.8333, lng: -171.7667, timeZone: 'Pacific/Apia', method: 'mwl', date: day });
	for (const day of ['2024-03-30', '2024-10-26'])
		addNight({ lat: 51.5074, lng: -0.1278, timeZone: 'Europe/London', method: 'mwl', date: day });

	const qibla = [];
	for (let i = 0; i < 40; i++) {
		const { lat, lng } = place(89);
		qibla.push([lat, lng, round(engine.qibla(lat, lng), 6)]);
	}

	// Added later, with their own random numbers, so that the cases above stay as they were.
	next = random(20261230);

	// The day from Fajr to sunset, a skipped day, a clock change and days without a Fajr or a sunset included.
	const day = [];
	const addDay = (options) => {
		const parts = engine.dayParts(options);
		day.push([options, minutesAfter(options.date, parts.quarter), minutesAfter(options.date, parts.middle)]);
	};
	for (let i = 0; i < 60; i++)
		addDay({
			...place(i % 4 ? 55 : 72), method: pick(Object.keys(data.methods)), date: date(2025, 2040),
			...(next() < 0.4 && { highLatitude: pick(rules) }), ...extras()
		});
	addDay({ lat: -13.8333, lng: -171.7667, timeZone: 'Pacific/Apia', method: 'mwl', date: '2011-12-30' });
	addDay({ lat: 51.5074, lng: -0.1278, timeZone: 'Europe/London', method: 'mwl', date: '2024-03-31' });
	addDay({ lat: 69.65, lng: 18.96, timeZone: '+02:00', method: 'mwl', date: '2026-06-21' });

	// The minutes of the twilight at latitude 45, and an Isha that leaves too little of the night to pray it in.
	const summer = (options, from, to) => {
		const lng = round(between(-180, 180));
		const south = next() < 0.2;
		add({
			lat: round(between(from, to) * (south ? -1 : 1)), lng, timeZone: zone(lng),
			date: `${pick([2024, 2026, 2031])}-${pick(south ? ['11-05', '11-20', '12-08', '12-21', '01-10', '02-01'] : ['05-05', '05-20', '06-05', '06-21', '07-11', '07-25', '08-08'])}`,
			...options, ...extras()
		});
	};
	for (let i = 0; i < 80; i++)
		summer({ method: pick(Object.keys(data.methods)), match: pick(['cautious', 'closest']), highLatitude: 'nearest-latitude-minutes' }, 48.5, 72);
	for (let i = 0; i < 120; i++) {
		const highLatitude = pick(['nearest-latitude', 'nearest-latitude', 'nearest-latitude-minutes', 'nearest-latitude-minutes', undefined, 'none', 'middle-of-night']);
		summer({
			method: i % 3 ? pick(Object.keys(data.methods)) : { fajrAngle: pick([15, 18]), ishaAngle: pick([15, 17, 18]) },
			match: pick(['cautious', 'closest']), ishaRoom: pick([0, 20, 45, 90, 120]), ...(highLatitude && { highLatitude })
		}, 46, 58);
	}
	for (const lat of [47.9, 48.2, 48.5, 48.8, 51.5])
		for (const ishaRoom of [0, 45, 120])
			add({ lat, lng: 0, timeZone: '+00:00', method: { fajrAngle: 18, ishaAngle: 18 }, date: '2026-06-21', highLatitude: 'nearest-latitude', ishaRoom });
	// Minutes that leave too little room, an Isha of fixed minutes beside a borrowed Fajr, and a dawn too low to end for someone high up.
	for (const lat of [58, 59.5, -59.5])
		for (const ishaRoom of [0, 45])
			add({ lat, lng: 0, timeZone: '+00:00', method: { fajrAngle: 18, ishaAngle: 18 }, date: lat < 0 ? '2026-12-21' : '2026-06-21', highLatitude: 'nearest-latitude-minutes', ishaRoom });
	for (const lat of [60, 62, 64]) add({ lat, lng: 0, timeZone: '+00:00', method: 'qatar', date: '2026-06-21', highLatitude: 'nearest-latitude-minutes' });
	for (const height of [100, 300, 10000]) add({ lat: 48, lng: 0, timeZone: '+00:00', method: 'mwl', date: '2026-06-21', height });

	// Each replaces options of a valid call, and must be refused.
	const valid = { lat: 21.4225, lng: 39.8262, timeZone: '+03:00', method: 'umm-al-qura', date: '2026-12-29' };
	const invalid = [
		{ lat: 91 }, { lng: -181 }, { date: '2026-02-30' }, { date: '29/12/2026' }, { date: '2026-1-2' }, { date: '0000-01-01' }, { method: 'nope' },
		{ timeZone: 'Mars/Base' }, { timeZone: 'Factory' }, { timeZone: 'AST' }, { timeZone: 'BST' }, { timeZone: 'IST' }, { timeZone: 'PST' }, { timeZone: 'posixrules' }, { timeZone: '' }, { asr: 'other' }, { highLatitude: 'nope' }, { match: 'nope' },
		{ elevation: 1e9 }, { height: -1 }, { height: 1e9 }, { imsakMinutes: -1 }, { imsakMinutes: 121 }, { ishaRoom: -1 }, { ishaRoom: 121 }, { adjustments: { zuhr: 5 } },
		{ adjustments: { fajr: 1e300 } }, { method: {} }, { method: { fajrAngle: 18 } }, { method: { ishaAngle: 18 } },
		{ method: { fajrangle: 18, ishaAngle: 17 } }, { method: { fajrAngle: 95, ishaAngle: 17 } },
		{ method: { fajrAngle: 18, ishaAngle: 17, rounding: 'sideways' } },
		{ method: { fajrAngle: 18, ishaAngle: 17, shafaq: 'general' } },
		{ method: { seasonalRule: 'moonsighting_committee', ishaAngle: 18 } }
	];
	for (const bad of invalid) {
		let refused = false;
		try {
			engine.prayerTimes({ ...valid, ...bad });
		} catch (e) {
			refused = e instanceof RangeError;
		}
		if (!refused) throw new Error(`the engine accepts ${JSON.stringify(bad)}`);
	}

	const rows = (list) => `[\n${list.map((x) => JSON.stringify(x)).join(',\n')}\n]`;
	return `{\n"times": ${rows(times)},\n"now": ${rows(now)},\n"night": ${rows(night)},\n"day": ${rows(day)},\n"qibla": ${rows(qibla)},\n"valid": ${JSON.stringify(valid)},\n"invalid": ${rows(invalid)}\n}\n`;
}
