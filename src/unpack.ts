import type { HighLatitudeStep, MethodVersion, Town, Tuning } from './engine.js';
import { FITTED_NAMES, NAMES, PACKED_CLOSEST, PACKED_METHODS, PACKED_RULES } from './packed.js';

/** The build for places where size matters most turns this off, and with it all that only `match: 'closest'` needs. */
const FITTED = true;

let names: string[] | undefined;

/** A packed value with the full names of its settings. */
function unpack(value: unknown): unknown {
	if (typeof value !== 'object' || value === null) return value;
	if (Array.isArray(value)) return value.map(unpack);
	names ??= (FITTED ? `${NAMES} ${FITTED_NAMES}` : NAMES).split(' ');
	const out: Record<string, unknown> = {};
	for (const [letter, inner] of Object.entries(value)) {
		const code = letter.charCodeAt(letter.length - 1);
		out[names[letter.length > 1 ? code - 45 : code > 96 ? code - 97 : code - 39]!] = unpack(inner);
	}
	return out;
}

/** Each entry is unpacked when it is first asked for: a program uses one method, not all of them. */
function table<T>(packed: Record<string, object[]>): (id: string) => T | undefined {
	const known: Record<string, T> = {};
	return (id) => (Object.hasOwn(packed, id) ? (known[id] ??= unpack(packed[id]) as T) : undefined);
}

/** The versions of a method, oldest first. */
export const versionsOf = /* @__PURE__ */ table<MethodVersion[]>(PACKED_METHODS);
/** What matches a method's published times most closely, one per version. */
export const closestOf = FITTED ? /* @__PURE__ */ table<(Tuning & { towns?: Town[] })[]>(PACKED_CLOSEST) : () => undefined;
/** The steps of a high-latitude rule. */
export const stepsOf = /* @__PURE__ */ table<HighLatitudeStep[]>(PACKED_RULES);
/** The ids of the high-latitude rules. */
export const ruleIds = () => Object.keys(PACKED_RULES);
