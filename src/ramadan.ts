/**
 * Ramadan by the Umm al-Qura calendar, 1300 to 1600 AH (1882 to 2174), so that no runtime needs to know that calendar.
 * test/ramadan.test.js compares it with the runtime's own.
 */

/** The first day of the first one, in days since 1970-01-01. */
const FIRST = -31590;

/** One digit a year: 1 more for a Ramadan of 30 days instead of 29, 2 more where the next begins 355 days later instead of 354. */
const YEARS =
	'3030113030301130301113032001132030113033000032011132020000320011303030013203000303011303200113032000' +
	'0203011303201113030111303130130301130303011303030003201113030301132030113030300032011130320000203011' +
	'1320301132030001320113020301130303000203011303030111330111332011132030111320113003301113030111320301' +
	'1';

let table: [first: number, days: number][] | undefined;

/** [first day, number of days] of each, in days since 1970-01-01. */
export function ramadans(): readonly (readonly [first: number, days: number])[] {
	if (table) return table;
	let first = FIRST;
	return (table = [...YEARS].map((digit) => {
		const entry: [number, number] = [first, 29 + (+digit % 2)];
		first += +digit > 1 ? 355 : 354;
		return entry;
	}));
}

/** Whether a day is in Ramadan; undefined where no dates are known. */
export function inRamadan(day: number): boolean | undefined {
	const known = ramadans();
	const [last, days] = known[known.length - 1]!;
	if (day < FIRST || day >= last + days) return undefined;
	const [first, length] = known.findLast(([start]) => start <= day)!;
	return day < first + length;
}
