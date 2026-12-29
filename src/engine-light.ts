/**
 * The calculation alone, for a program that keeps its own table of methods and its own rules for the day. It rounds
 * nothing, picks no method version and knows no calendar: most callers want `prayerTimes` from the package root.
 */
import { compute as run, type ComputeOptions, type MethodParameters, type Times } from './engine.js';

export { ENDS, NO_SUNRISE, STARTS, roundMin, sun, utcOffset } from './engine.js';
export type { ComputeOptions, HighLatitudeStep, MethodParameters, Rounding, TimeName, Times } from './engine.js';

/**
 * Unrounded minutes after local midnight for each time the method defines, `day` days after 1970-01-01. A time the sun
 * never reaches is absent. Throws an Error with the message NO_SUNRISE on a polar day or night.
 */
export const compute: (method: MethodParameters, day: number, lat: number, lng: number, options: ComputeOptions) => Times = run;
