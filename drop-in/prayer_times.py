"""Islamic prayer times 0.1.1 in one file. Python 3.9 or later, no dependencies.

Copy this file into your project:

    from prayer_times import prayer_times, prayer_at, night_parts, qibla

    t = prayer_times(lat=21.4225, lng=39.8262, time_zone='Asia/Riyadh', method='umm-al-qura')
    t.fajr.strftime('%H:%M')   # a datetime in the place's own zone, or None where the method gives no such time

Command line:  python3 prayer_times.py 21.4225 39.8262 Asia/Riyadh umm-al-qura

https://github.com/QuranGallery/prayer-times - MIT License, Copyright (c) 2026 Quran Gallery.
The coefficients of the seasonal Fajr and Isha curves come from adhan-js, MIT License, Copyright (c) 2016 Batoul Apps.
Both licences: permission is granted, free of charge, to any person obtaining a copy of this software to deal in it
without restriction, provided that these copyright notices and this permission notice are included in all copies or
substantial portions of the software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

Calculation settings are generated from the project's source. Do not edit between BEGIN DATA and END DATA.
"""
# The options are checked when the program runs, and the settings are JSON.
# mypy: allow-untyped-defs, allow-untyped-calls, allow-incomplete-defs, no-warn-return-any
from __future__ import annotations

import json
import re
from dataclasses import dataclass
from datetime import date as Date, datetime, timedelta, timezone, tzinfo
from decimal import Decimal
from functools import lru_cache
from math import acos, asin, atan, atan2, ceil, cos, floor, hypot, inf, pi, sin, sqrt, tan
from typing import Any, Callable, Dict, FrozenSet, List, Optional, Tuple, Union

__all__ = ['prayer_times', 'prayer_at', 'night_parts', 'qibla', 'methods', 'PrayerTimes', 'PrayerNow', 'NightParts', 'VERSION']

PRAYERS = ('fajr', 'dhuhr', 'asr', 'maghrib', 'isha')
_D2R = pi / 180
_EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
_EPOCH_ORDINAL = Date(1970, 1, 1).toordinal()


@dataclass(frozen=True)
class PrayerTimes:
    """Times in the place's own zone, or None where the method gives no such time on that day."""

    date: str
    imsak: Optional[datetime]
    suhoor_end: Optional[datetime]
    fajr: Optional[datetime]
    sunrise: Optional[datetime]
    dhuhr: Optional[datetime]
    asr: Optional[datetime]
    sunset: Optional[datetime]
    maghrib: Optional[datetime]
    isha: Optional[datetime]


@dataclass(frozen=True)
class PrayerNow:
    """`current` is None between sunrise and Dhuhr."""

    current: Optional[str]
    next: Optional[str]
    next_at: Optional[datetime]


@dataclass(frozen=True)
class NightParts:
    """`midnight` is halfway from sunset to the next Fajr, rounded down; `last_third` begins the last third, rounded up."""

    midnight: Optional[datetime]
    last_third: Optional[datetime]


def prayer_times(
    *,
    lat: float,
    lng: float,
    time_zone: Union[str, tzinfo],
    method: Union[str, Dict[str, Any]],
    date: Union[str, Date, datetime, None] = None,
    asr: str = 'standard',
    high_latitude: Optional[str] = None,
    match: str = 'cautious',
    elevation: Optional[float] = None,
    height: Optional[float] = None,
    imsak_minutes: Optional[float] = None,
    ramadan: Optional[bool] = None,
    adjustments: Optional[Dict[str, float]] = None,
) -> PrayerTimes:
    """Prayer times of one place on one local date.

    time_zone      IANA name ('Asia/Riyadh'), an offset ('+03:00') or a tzinfo. On Windows, names need `pip install tzdata`.
    method         a method id (see `methods()`), or your own parameters: {'fajr_angle': 18, 'isha_angle': 17}
    date           the place's local date 'YYYY-MM-DD', a date, or an aware datetime; default now
    asr            'standard' or 'hanafi'; the method never decides this for you
    high_latitude  'none', 'one-seventh', 'one-seventh-isha-summer', 'middle-of-night', 'angle-based',
                   'nearest-latitude', 'tatarstan', 'wifaq-ul-ulama'; default: the method's own rule if it has one,
                   else 'none'
    match          'cautious': never before the authority's published time; 'closest': nearest to it
    elevation      metres; used only by methods that correct for it
    height         metres above the surrounding horizon, for someone up a tower or a mountain or in an aircraft: moves
                   sunrise, sunset and Maghrib, and what a method counts from them
    imsak_minutes  imsak as minutes before Fajr, rounded down by most methods; without it `imsak` is None
    ramadan        override Ramadan detection (Umm al-Qura calendar)
    adjustments    minutes to add per time: {'dhuhr': 2}

    A wrong value raises ValueError.
    """
    o = _Options(lat, lng, time_zone, method, asr, high_latitude, match, elevation, height, imsak_minutes, ramadan, adjustments)
    try:
        day = _local_day(o, date)
        if date is not None and not isinstance(date, datetime) and _skipped(day, o.zone):
            return _result(o, day, {})
        return _result(o, day, _times_on(o, day))
    except OverflowError as e:
        raise ValueError(f'date {date!r} is at the edge of what Python can represent') from e


def prayer_at(instant: Optional[datetime] = None, **options: Any) -> PrayerNow:
    """The current and next prayer at an aware datetime (default: now). Options as for `prayer_times`, without `date`."""
    if 'date' in options:
        raise ValueError('prayer_at takes an instant, not a date')
    o = _Options(**options)
    if instant is None:
        instant = datetime.now(timezone.utc)
    if not isinstance(instant, datetime):
        raise ValueError(f'invalid instant {instant!r}: expected an aware datetime')
    try:
        return _prayer_at(o, instant)
    except OverflowError as e:
        raise ValueError(f'instant {instant!r} is at the edge of what Python can represent') from e


def night_parts(*, date: Union[str, Date, datetime, None] = None, **options: Any) -> NightParts:
    """The middle and the last third of the night that begins at this date's sunset. Options as for `prayer_times`.

    Both are None where the date has no sunset or the night no Fajr.
    """
    if date is None:
        date = datetime.now(timezone.utc)
    sunset = prayer_times(date=date, **options).sunset
    if sunset is None:
        return NightParts(None, None)
    o = _Options(**options)
    try:
        tomorrow = _local_day(o, date) + 1
        end = _uncapped(o, tomorrow + 1 if _skipped(tomorrow, o.zone) else tomorrow).get('fajr')
    except OverflowError as e:
        raise ValueError(f'date {date!r} is at the edge of what Python can represent') from e
    start = (sunset - _EPOCH) / timedelta(milliseconds=1)
    if end is None or end <= start:
        return NightParts(None, None)
    night = end - start
    return NightParts(o.at(floor((start + night / 2) / 60_000) * 60_000), o.at(ceil((end - night / 3) / 60_000) * 60_000))


def _prayer_at(o: _Options, instant: datetime) -> PrayerNow:
    today = _local_day(o, instant)
    now = (instant - _EPOCH) / timedelta(milliseconds=1)
    events: List[Tuple[float, Optional[str]]] = []
    for day in (today - 2 if _skipped(today - 1, o.zone) else today - 1, today, today + 1):
        times = _times_on(o, day)
        events += [(times[p], p) for p in PRAYERS if p in times]
        if 'sunrise' in times:
            events.append((times['sunrise'], None))
        elif 'dhuhr' in times:
            # Where the sun never sets for someone high up, the day begins when it is lowest.
            events.append((times['dhuhr'] - 43_200_000, None))
        else:
            # A day with no times at all ends the evening before it, 3 hours after midnight by the sun.
            events.append((day * 86_400_000 + (3 - o.lng / 15) * 3_600_000, None))
    # A Maghrib or Isha that would begin together with Fajr has no time of its own.
    fajrs = {at for at, prayer in events if prayer == 'fajr'}
    events = sorted((e for e in events if e[1] not in ('maghrib', 'isha') or e[0] not in fajrs), key=lambda e: e[0])
    current = next((prayer for at, prayer in reversed(events) if at <= now), None)
    coming = next(((at, prayer) for at, prayer in events if prayer and at > now), None)
    return PrayerNow(current, coming and coming[1], coming and o.at(coming[0]))


def qibla(lat: float, lng: float) -> float:
    """Direction of the Kaaba along the great circle, in degrees clockwise from true north, [0, 360)."""
    lat, lng = _degrees('lat', lat, 90), _degrees('lng', lng, 180)
    kaaba, d_lng = 21.4225 * _D2R, (39.8262 - lng) * _D2R
    east = sin(d_lng) * cos(kaaba)
    north = cos(lat * _D2R) * sin(kaaba) - sin(lat * _D2R) * cos(kaaba) * cos(d_lng)
    return (atan2(east, north) / _D2R + 360) % 360


def methods() -> Dict[str, Dict[str, Optional[str]]]:
    """Method ids with the name of the authority and its country (ISO 3166-1 alpha-2, or None)."""
    return {k: {'name': m['name'], 'country': m['country']} for k, m in _RULES['methods'].items()}


# --- Options --------------------------------------------------------------------------------------------------------

_NUMERIC = {
    'fajrAngle': (0, 90), 'ishaAngle': (0, 90), 'maghribAngle': (0, 90), 'sunriseAltitude': (-90, 90),
    'ishaMinutes': (0, 1440), 'ishaRamadanMinutes': (0, 1440), 'maghribMinutes': (0, 1440),
    'fajrSafetyMinutes': (-1440, 1440), 'sunriseSafetyMinutes': (-1440, 1440), 'dhuhrSafetyMinutes': (-1440, 1440),
    'asrSafetyMinutes': (-1440, 1440), 'maghribSafetyMinutes': (-1440, 1440), 'ishaSafetyMinutes': (-1440, 1440),
}
_NAMED = {
    'rounding': ('nearest', 'up', 'down', 'safe', 'none'),
    'seasonalRule': ('moonsighting_committee',),
    'shafaq': ('general', 'ahmer', 'abyad'),
    'sunPosition': ('instant', 'daily_0h_ut'),
}


def _number(name: str, value: Any, low: float, high: float) -> None:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not low <= value <= high:
        raise ValueError(f'{name} must be a number from {low} to {high}, got {value!r}')


def _degrees(name: str, value: Any, limit: int) -> float:
    if isinstance(value, Decimal):  # as database columns give it
        value = float(value)
    _number(name, value, -limit, limit)
    return value


def _one_of(name: str, value: Any, allowed: Any) -> None:
    if value not in tuple(allowed):
        raise ValueError(f"{name} must be one of {', '.join(allowed)}; got {value!r}")


def _custom(method: Any) -> Dict[str, Any]:
    if not isinstance(method, dict):
        raise ValueError('method must be a method id or a dict of parameters')
    out = {}
    for name, value in method.items():
        if value is None:
            continue
        key = re.sub(r'_([a-z])', lambda m: m[1].upper(), str(name))
        if key in _NUMERIC:
            _number(f'method {name}', value, *_NUMERIC[key])
        elif key in _NAMED:
            _one_of(f'method {name}', value, _NAMED[key])
        elif key == 'elevationCorrection':
            if not isinstance(value, bool):
                raise ValueError(f'method {name} must be True or False, got {value!r}')
        else:
            raise ValueError(f'unknown method parameter {name!r}')
        out[key] = value
    if 'seasonalRule' in out:
        if 'shafaq' not in out and 'ishaMinutes' not in out:
            raise ValueError('a seasonal_rule needs a shafaq or isha_minutes')
    elif 'shafaq' in out:
        raise ValueError('shafaq needs a seasonal_rule')
    elif 'fajrAngle' not in out:
        raise ValueError('method needs a fajr_angle')
    elif 'ishaAngle' not in out and 'ishaMinutes' not in out:
        raise ValueError('method needs an isha_angle or isha_minutes')
    return out


@lru_cache(maxsize=None)
def _zone_names() -> FrozenSet[str]:
    from zoneinfo import available_timezones

    return frozenset(available_timezones() - {'Factory', 'localtime'})


def _zone(time_zone: Any) -> tzinfo:
    if isinstance(time_zone, tzinfo):
        return time_zone
    if not isinstance(time_zone, str) or not time_zone:
        raise ValueError("time_zone is required, for example 'Asia/Riyadh' or '+03:00'")
    fixed = re.fullmatch(r'([+-])([01]\d|2[0-3]):([0-5]\d)', time_zone)
    if fixed:
        minutes = int(fixed[2]) * 60 + int(fixed[3])
        return timezone(timedelta(minutes=-minutes if fixed[1] == '-' else minutes))
    from zoneinfo import ZoneInfo

    try:
        zone = ZoneInfo(time_zone)
        # Some systems also find 'asia/riyadh', or files that are not places, such as 'posixrules'.
        if time_zone not in _zone_names():
            raise ValueError('not an IANA name')
        return zone
    except (KeyError, ValueError, OSError) as e:
        raise ValueError(f"unknown time_zone {time_zone!r}: expected a name such as 'Asia/Riyadh' (on Windows, run 'pip install tzdata') or an offset such as '+03:00'") from e


class _Options:
    def __init__(self, lat, lng, time_zone, method, asr='standard', high_latitude=None, match='cautious',
                 elevation=None, height=None, imsak_minutes=None, ramadan=None, adjustments=None):
        self.lat, self.lng, self.zone = _degrees('lat', lat, 90), _degrees('lng', lng, 180), _zone(time_zone)
        if isinstance(method, str):
            if method not in _RULES['methods']:
                raise ValueError(f'unknown method {method!r}')
            self.method, self.custom = _RULES['methods'][method], None
        else:
            self.method, self.custom = {}, _custom(method)
        self.method_id = method
        _one_of('asr', asr, ('standard', 'hanafi'))
        _one_of('match', match, ('cautious', 'closest'))
        if high_latitude is not None:
            _one_of('high_latitude', high_latitude, ('none', *_RULES['highLatitudeRules']))
        if elevation is not None:
            _number('elevation', elevation, -1000, 100_000)
        if height is not None:
            _number('height', height, 0, 100_000)
        if imsak_minutes is not None:
            _number('imsak_minutes', imsak_minutes, 0, 120)
        if ramadan is not None and not isinstance(ramadan, bool):
            raise ValueError(f'ramadan must be True or False, got {ramadan!r}')
        if adjustments is not None and not isinstance(adjustments, dict):
            raise ValueError("adjustments must be a dict such as {'dhuhr': 2}")
        self.adjustments = {k: v for k, v in (adjustments or {}).items() if v is not None}
        for name, minutes in self.adjustments.items():
            _one_of('adjustments', name, (*PRAYERS, 'sunrise'))
            _number(f'adjustments {name}', minutes, -1440, 1440)
        self.asr, self.match, self.high_latitude = asr, match, high_latitude
        self.elevation, self.height = elevation, height
        self.imsak_minutes, self.ramadan = imsak_minutes, ramadan

    def at(self, ms: float) -> datetime:
        return (_EPOCH + timedelta(milliseconds=ms)).astimezone(self.zone)


def _skipped(day: int, zone: tzinfo) -> bool:
    """A place that moved across the date line skipped a day, as Samoa did on 30 December 2011."""
    return _utc_offset(day + 1, zone) - _utc_offset(day, zone) >= 24


def _local_day(o: _Options, date: Any) -> int:
    """Days since 1970-01-01 of a local date."""
    if date is None:
        date = datetime.now(timezone.utc)
    if isinstance(date, datetime):
        if date.tzinfo is None:
            raise ValueError('a datetime must be aware (have a tzinfo); for a local date pass a date or YYYY-MM-DD')
        date = date.astimezone(o.zone).date()
    elif isinstance(date, str):
        if not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}', date):
            raise ValueError(f'invalid date {date!r}: expected YYYY-MM-DD')
        try:
            date = Date(int(date[:4]), int(date[5:7]), int(date[8:]))
        except ValueError as e:
            raise ValueError(f'invalid date {date!r}: {e}') from None
    elif not isinstance(date, Date):
        raise ValueError(f'invalid date {date!r}')
    return date.toordinal() - _EPOCH_ORDINAL


# --- A day of times -------------------------------------------------------------------------------------------------

def _civil(day: int) -> Date:
    return Date.fromordinal(day + _EPOCH_ORDINAL)


def _result(o: _Options, day: int, times: Dict[str, int]) -> PrayerTimes:
    at = lambda name: o.at(times[name]) if name in times else None
    return PrayerTimes(_civil(day).isoformat(), at('imsak'), at('suhoorEnd'), at('fajr'), at('sunrise'), at('dhuhr'), at('asr'),
                       at('sunset'), at('maghrib'), at('isha'))


def _utc_offset(day: int, zone: tzinfo) -> float:
    """UTC offset in hours at 12:00 local time."""
    def at(hours: float) -> float:
        offset = (_EPOCH + timedelta(days=day, hours=12 + hours)).astimezone(zone).utcoffset()
        assert offset is not None  # the zone was checked
        return offset / timedelta(hours=1)

    before, after = at(-16), at(14)  # before and after local noon in every zone
    # On a day the clocks change, the new offset applies only when noon is unambiguously after the change.
    return after if before != after and at(-after) == after and at(-before) != before else before


def _is_ramadan(day: int) -> bool:
    table = _RULES['ramadan']
    if not table[0][0] <= day < table[-1][0] + table[-1][1]:
        raise ValueError('no Ramadan dates are known for that year: pass the `ramadan` option')
    # A Hijri year is at least 354 days, so the entry sought is never far from this estimate.
    i = min(int((day - table[0][0]) / 354.3), len(table) - 1)
    while table[i][0] > day:
        i -= 1
    return day < table[i][0] + table[i][1]


def _settings(o: _Options, day: int) -> Tuple[Dict[str, Any], float, float]:
    """The settings in force on a date, and the place to calculate for."""
    if o.custom is not None:
        return o.custom, o.lat, o.lng
    date = _civil(day).isoformat()
    version = next((v for v in reversed(o.method['versions'])
                    if v.get('from', '') <= date and ('until' not in v or date < v['until'])), None)
    if version is None:
        raise ValueError(f'method {o.method_id!r} has no version in force on {date}')
    v = version.get(o.match) or version['cautious']
    town, least = None, _RULES['townRadiusKm']
    for t in v.get('towns', ()):
        km = hypot((t['lat'] - o.lat) * 111.2, (t['lng'] - o.lng) * 111.2 * cos(o.lat * _D2R))
        if km < least:
            town, least = t, km
    if town is None:
        return v, o.lat, o.lng
    merged = {**v, **town}
    return (merged, town['lat'], town['lng']) if v.get('atTown') else (merged, o.lat, o.lng)


def _steps(o: _Options, v: Dict[str, Any]) -> List[Dict[str, Any]]:
    rule = o.high_latitude
    if rule is None or rule == o.method.get('highLatitude'):
        return v.get('steps', [])
    return [] if rule == 'none' or 'seasonalRule' in v else _RULES['highLatitudeRules'][rule]


def _times_on(o: _Options, day: int) -> Dict[str, int]:
    """Milliseconds since 1970 of each time that exists."""
    times = _uncapped(o, day)
    dhuhr, isha = times.get('dhuhr'), times.get('isha')
    # On short nights both can fall near the middle of the night, and margins can push Isha past the next day's Fajr.
    if isha is not None and not (dhuhr is not None and isha - dhuhr < 9 * 3_600_000):
        fajr = _uncapped(o, day + 1).get('fajr')
        if fajr is not None and fajr < isha:
            evening = times.get('maghrib', times.get('sunset'))
            # No Isha is left where the next Fajr comes before this evening's Maghrib.
            if evening is not None and fajr > evening:
                times['isha'] = fajr
            else:
                del times['isha']
    return times


def _uncapped(o: _Options, day: int) -> Dict[str, Any]:
    v, lat, lng = _settings(o, day)
    offset = _utc_offset(day, o.zone)
    # The sun is solved on a UT date. Zones more than 12 h from local mean time (Kiritimati, Tonga, Samoa) need the
    # neighbouring one for the results to fall on the requested local date.
    solar_day = day - floor((12 - lng / 15 + offset) / 24)
    ramadan = ('ishaRamadanMinutes' in v or 'maghribRamadanMinutes' in v) and (
        o.ramadan if o.ramadan is not None else _is_ramadan(day))
    t = _compute(v, solar_day, lat, lng, offset, o.asr, ramadan, _steps(o, v), o.elevation, o.height, o.imsak_minutes)

    roundings = v.get('roundings', {})
    for name in t:
        t[name] = _round(t[name], name, 'down' if name == 'suhoorEnd' else roundings.get(name, v.get('rounding', 'nearest')))
    # Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next.
    # Such a time means nothing.
    if 'asr' in t and (t['asr'] <= t['dhuhr'] or t['asr'] >= min(t.get('maghrib', inf), t.get('sunset', inf))):
        del t['asr']
    if 'sunrise' in t:
        if 'fajr' in t and t['fajr'] >= t['sunrise']:
            for name in ('fajr', 'suhoorEnd', 'imsak'):
                t.pop(name, None)
        if t['dhuhr'] <= t['sunrise'] or t['dhuhr'] >= t['sunset']:
            del t['dhuhr']
        if 'isha' in t and t['isha'] <= t.get('maghrib', t['sunset']):
            del t['isha']

    midnight = solar_day * 86_400_000 - offset * 3_600_000
    out = {n: floor(midnight + (x + o.adjustments.get('fajr' if n == 'imsak' else n, 0)) * 60_000 + 0.5) for n, x in t.items()}
    for name in ('imsak', 'suhoorEnd'):
        if name in out:
            out[name] = min(out[name], out['fajr'])
    return out


def _round(x: float, name: str, how: str) -> float:
    if how == 'none':
        return x
    if how == 'safe':  # what starts a prayer is never early, what ends something never late
        how = 'down' if name in ('imsak', 'sunrise', 'sunset') else 'up'
    if how == 'up':
        return ceil(x - 1e-9)
    if how == 'down':
        return floor(x + 1e-9)
    return floor(x + 0.5)


# --- The sun --------------------------------------------------------------------------------------------------------

_Pair = Tuple[float, float]


def _standard_sun(j: float) -> _Pair:
    """NOAA's formulas: declination in degrees and equation of time in minutes at a Julian Day."""
    t = (j - 2451545.0) / 36525.0
    l0 = (280.46646 + t * (36000.76983 + t * 0.0003032)) % 360.0
    m = (357.52911 + t * (35999.05029 - 0.0001537 * t)) * _D2R
    e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
    c = (sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t)) + sin(2 * m) * (0.019993 - 0.000101 * t)
         + sin(3 * m) * 0.000289)
    omega = (125.04 - 1934.136 * t) * _D2R
    lam = (l0 + c - 0.00569 - 0.00478 * sin(omega)) * _D2R
    eps = (23.0 + (26.0 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60.0) / 60.0
           + 0.00256 * cos(omega)) * _D2R
    y = tan(eps / 2) ** 2
    l = l0 * _D2R
    eot = (4 / _D2R) * (y * sin(2 * l) - 2 * e * sin(m) + 4 * e * y * sin(m) * cos(2 * l) - 0.5 * y * y * sin(4 * l)
                        - 1.25 * e * e * sin(2 * m))
    return asin(sin(eps) * sin(lam)) / _D2R, eot


def _from_longitude(mean: float, apparent: float, obliquity: float) -> _Pair:
    l, e = apparent * _D2R, obliquity * _D2R
    turn = (mean - atan2(cos(e) * sin(l), cos(l)) / _D2R) / 360
    return asin(sin(e) * sin(l)) / _D2R, (turn - floor(turn + 0.5)) * 1440


def _brief_sun(j: float) -> _Pair:
    d = j - 2451545
    g = (357.529 + 0.98560028 * d) * _D2R
    q = 280.459 + 0.98564736 * d
    return _from_longitude(q, q + 1.915 * sin(g) + 0.02 * sin(2 * g), 23.439 - 0.00000036 * d)


def _exact_sun(j: float) -> _Pair:
    t = (j - 2415020) / 36525
    s = lambda x: sin(x * _D2R)
    c = lambda x: cos(x * _D2R)
    m = 358.47583 + 35999.04975 * t - 0.00015 * t * t
    l = 279.69668 + 36000.76892 * t + 0.0003025 * t * t + 0.00178 * s(231.19 + 20.2 * t)
    center = ((1.91946 - 0.004789 * t - 0.000014 * t * t) * s(m) + (0.020094 - 0.0001 * t) * s(2 * m)
              + 0.000293 * s(3 * m))
    pull = (0.00134 * c(153.23 + 22518.7541 * t) + 0.00154 * c(216.57 + 45037.5082 * t)
            + 0.002 * c(312.69 + 32964.3577 * t) + 0.00179 * s(350.74 + 445267.1142 * t - 0.00144 * t * t))
    node = 259.18 - 1934.142 * t
    moon = 270.4342 + 481267.8831 * t
    nutation = (-17.2 * s(node) - 1.27 * s(2 * l) - 0.23 * s(2 * moon) + 0.21 * s(2 * node)) / 3600
    obliquity = 23.452294 - 0.0130125 * t + (9.2 * c(node) + 0.55 * c(2 * l) + 0.1 * c(2 * moon)) / 3600
    return _from_longitude(l - 0.0057183 + nutation * c(obliquity), l + center + pull - 0.00569 + nutation, obliquity)


_FORMULAS = {'standard': _standard_sun, 'brief': _brief_sun, 'exact': _exact_sun}
_recent: Dict[Tuple[int, str], Callable[[float], _Pair]] = {}


def _sun_on(day: int, formula: str) -> Callable[[float], _Pair]:
    """The sun through one UT day: a cubic through four hours of the formula, good to 1e-6 minutes."""
    known = _recent.get((day, formula))
    if known:
        return known
    f, j = _FORMULAS[formula], day + 2440587.5
    points = f(j - 0.5), f(j + 1 / 6), f(j + 5 / 6), f(j + 1.5)
    cubics = []
    for i in (0, 1):
        a, b, c, d = (p[i] for p in points)
        cubics.append((a, b - a, (c - 2 * b + a) / 2, (d - 3 * c + 3 * b - a) / 6))
    (d0, d1, d2, d3), (e0, e1, e2, e3) = cubics

    def at(ut: float) -> _Pair:
        x = (ut + 12) / 16
        return d0 + x * (d1 + (x - 1) * (d2 + (x - 2) * d3)), e0 + x * (e1 + (x - 1) * (e2 + (x - 2) * e3))

    if len(_recent) >= 16:
        _recent.clear()
    _recent[day, formula] = at
    return at


def _wave_on(day: int, minutes: float, to: float, phase: float = 0, all: bool = False, **start: float) -> float:
    """Minutes the wave adds on a day, from the sun's longitude to about a hundredth of a degree."""
    n = day + 2440587.5 - 2451545 + 0.2
    longitude = (280.46 + 0.9856474 * n + 1.915 * sin((357.528 + 0.9856003 * n) * _D2R)) % 360
    return minutes * cos(2 * (longitude - phase) * _D2R) if start['from'] <= longitude < to else 0.0


class _Solver:
    """Solar transit and the hours (UT) at which the sun reaches an altitude, for one day at one place."""

    def __init__(self, day: int, lat: float, lng: float, at_midnight: bool, v: Dict[str, Any]):
        self.day, self.lat, self.lng, self.at_midnight = day, lat, lng, at_midnight
        self.sun_at, self.altitudes = v.get('sunAt', {}), v.get('altitudes', {})
        self.latitudes, self.second = v.get('latitudes', {}), v.get('second', {})
        self.asr_shadow, self.asr_hours = 'asrShadow' in v, v.get('asrHours')
        self.wave = _wave_on(day, **v['noonWave']) / 60 if 'noonWave' in v else 0.0
        self.wave_all = v.get('noonWave', {}).get('all', False)
        if at_midnight:
            fixed = _standard_sun(day + 2440587.5)
            self.sun = lambda ut: fixed
        else:
            self.sun = _sun_on(day, 'standard')
        self.noon = 12 - lng / 15
        hour, sun = self._hour('dhuhr'), self._sun('dhuhr')
        if hour is not None:
            self.transit = self.noon - sun(hour)[1] / 60
        else:
            self.transit = self.noon
            for _ in range(4):
                self.transit = self.noon - sun(self.transit)[1] / 60

    def _hour(self, event: Optional[str]) -> Optional[float]:
        s = self.sun_at.get(event, {})
        if 'utc' in s:
            return s['utc']
        return s['local'] - self.lng / 15 if 'local' in s else None

    def _sun(self, event: Optional[str]) -> Callable[[float], _Pair]:
        formula = self.sun_at.get(event, {}).get('formula')
        return _sun_on(self.day, formula) if formula else self.sun

    def _iterate(self, altitude, morning: bool, event: Optional[str], lat: float, tuned: bool) -> Optional[float]:
        """`altitude` is degrees, or the length of the Asr shadow as ('asr', factor)."""
        hours3 = self.asr_hours if tuned and event == 'asr' else None
        hour = hours3[1] if hours3 else self._hour(event) if tuned else None
        sun = self._sun(event) if tuned else self.sun
        added = (self.altitudes.get(event, 0) if tuned else 0) * _D2R
        t = self.transit if hour is None else hour
        shadow = altitude[1] if isinstance(altitude, tuple) else None
        angle = 0.0 if isinstance(altitude, tuple) else altitude
        noon_decl = sun(self.transit)[0] if event == 'asr' and self.asr_shadow else None
        noon_eot = sun(self.transit)[1] if tuned and self.sun_at.get(event, {}).get('equation') == 'noon' else None
        if hours3:
            noon_decl, noon_eot = sun(hours3[0])[0], sun(hours3[2])[1]
        sin_alt = sin(angle * _D2R + added) if shadow is None else 0.0
        for _ in range(1 if self.at_midnight or hour is not None else 4):
            decl, eot = sun(t)
            if shadow is not None:
                d = decl if noon_decl is None else noon_decl
                if abs(lat - d) >= 90:  # below the horizon at noon only refraction shows the sun, and nothing casts a shadow
                    return None
                sin_alt = sin(atan(1 / (shadow + tan(abs(lat - d) * _D2R))) + added)
            x = (sin_alt - sin(lat * _D2R) * sin(decl * _D2R)) / (cos(lat * _D2R) * cos(decl * _D2R))
            if not -1 <= x <= 1:
                return None
            hours = acos(x) / _D2R / 15
            t = self.noon - (eot if noon_eot is None else noon_eot) / 60 + (-hours if morning else hours)
        return t

    def _at(self, altitude, morning: bool, event: Optional[str], lat: float) -> Optional[float]:
        plain = self._iterate(altitude, morning, event, lat, False)
        fitted = event in self.sun_at or self.altitudes.get(event) or (event == 'asr' and self.asr_hours)
        if plain is None or event is None or not (fitted or self.wave_all):
            return plain
        tuned = self._iterate(altitude, morning, event, lat, True)
        if tuned is not None and self.wave_all:
            tuned += self.wave
        # Far from the authority's own country a fitted setting can move a time by hours: then it is left out.
        return tuned if tuned is not None and abs(tuned - plain) * 60 <= 5 else plain

    def solve(self, altitude, morning: bool, event: Optional[str] = None) -> Optional[float]:
        first = self._at(altitude, morning, event, self.latitudes.get(event, self.lat))
        other = self.second.get(event)
        if other is None or first is None:
            return first
        there = self._at(altitude, morning, event, other['latitude'])
        if there is None:
            return first
        return (max if other['keep'] == 'later' else min)(first, there + other['minutes'] / 60)


_MC_FAJR = ((75, 28.65), (75, 19.44), (75, 32.74), (75, 48.1))
_MC_ISHA = {
    'general': ((75, 25.6), (75, 2.05), (75, -9.21), (75, 6.14)),
    'ahmer': ((62, 17.4), (62, -7.16), (62, 5.12), (62, 19.44)),
    'abyad': ((75, 25.6), (75, 7.16), (75, 36.84), (75, 81.84)),
}


def _seasonal(coefficients, lat: float, day: int) -> float:
    """Moonsighting Committee twilight in minutes, by latitude and days since the winter solstice."""
    date = _civil(day)
    jan1 = Date(date.year, 1, 1).toordinal()
    length = 366 if date.year % 4 == 0 and (date.year % 100 or date.year % 400 == 0) else 365
    day_of_year = date.toordinal() - jan1 + 1
    n = (day_of_year + 10 if lat >= 0 else day_of_year - (length - 193)) % length
    a, b, c, e = (k + s / 55 * abs(lat) for k, s in coefficients)
    for low, span, x, y in ((0, 91, a, b), (91, 46, b, c), (137, 46, c, e), (183, 46, e, c), (229, 46, c, b)):
        if n < low + span:
            return x + (y - x) / span * (n - low)
    return b + (a - b) / 91 * (n - 275)


def _compute(v, day, *place) -> Dict[str, float]:
    """Unrounded minutes after local midnight. Empty on a polar day or night."""
    if 'monthly' in v:
        return _monthly_times(v, v['monthly'], day, *place)
    times = _compute_on(v, day, *place)
    if 'year' not in v or not times:
        return times
    # The authority prints the table of one year every year. Another year's sun may only move a time a little; where it
    # moves it further, far north, it is not the table's.
    date = _civil(day)
    table_day = Date(v['year'], date.month, 1).toordinal() + date.day - 1 - _EPOCH_ORDINAL
    printed = _compute_on(v, table_day, *place)
    return {n: printed[n] if n in printed and abs(printed[n] - x) <= 5 else x for n, x in times.items()}


def _month_middle(day: int) -> int:
    """The middle day of the lunar month a day is in, within a day of the calendar's."""
    month = floor((day - 7.9) / 29.530588861)
    return ceil(7.9 + month * 29.530588861) + 14


def _monthly_times(v, monthly, day, lat, lng, *rest) -> Dict[str, float]:
    """The table of another town plus whole minutes, set once per lunar month: the difference between two latitudes on its
    middle day. Those minutes were printed, so of the caller's options only Asr's shadow has a part in them."""
    base = monthly['lat'], monthly['lng']
    times = _compute({k: x for k, x in v.items() if k != 'monthly'}, day, *base, *rest)
    plain = {k: v[k] for k in ('fajrAngle', 'ishaAngle', 'ishaMinutes') if k in v}
    middle = _month_middle(day)
    printed: Tuple[Any, ...] = (*rest[:2], False, [], None, None, None)
    there = _compute_on(plain, middle, *base, *printed)
    here = _compute_on({**plain, 'latitudes': monthly['latitudes']}, middle, *base, *printed)
    own_day = _compute_on(plain, day, lat, lng, *rest)
    if not (times and there and here and own_day):
        return {}
    for name in list(times):
        own = 'fajr' if name in ('imsak', 'suhoorEnd') else name
        if own not in here or own not in there:
            del times[name]
            continue
        times[name] += floor(here[own] - there[own] + monthly['minutes'].get(own, 0) + 0.5)
    times['sunset'] = own_day['sunset']
    return times


def _compute_on(v, day, lat, lng, offset, asr, ramadan, steps, elevation, height, imsak_minutes) -> Dict[str, float]:
    at_midnight = v.get('sunPosition') == 'daily_0h_ut'
    solver = _Solver(day, lat, lng, at_midnight, v)
    local = lambda ut: None if ut is None else (ut + offset) * 60
    solve = lambda *a: local(solver.solve(*a))

    horizon = v.get('sunriseAltitude', -0.833)
    # From high up the sun is seen longer: whoever sees it has not reached sunset, whatever the ground below has.
    ground = max(0, (v.get('elevationCorrection') and elevation) or 0)
    dip = 0.0347 * sqrt(ground + (height or 0))
    horizon -= dip
    lower = dip - 0.0347 * sqrt(ground)  # a Maghrib set by an angle is lowered by the observer's part of it
    sunrise, sunset = solve(horizon, True, 'sunrise'), solve(horizon, False, 'sunset')
    if sunrise is None or sunset is None:
        # The sun sets for the ground below, but never for someone this high: Dhuhr and Asr are all they have.
        if lower > 0 and None not in (solve(horizon + lower, True, 'sunrise'), solve(horizon + lower, False, 'sunset')):
            below = _compute_on(v, day, lat, lng, offset, asr, ramadan, steps, elevation, 0, imsak_minutes)
            return {n: below[n] for n in ('dhuhr', 'asr') if n in below}
        # No day or no night to share out: the whole day is that of the nearest latitude, if the caller chose that rule.
        near = None if 'seasonalRule' in v else next((s for s in steps if s['kind'] == 'nearest_latitude'), None)
        if near is None:
            return {}
        there = near['latitude'] if lat > 0 else -near['latitude']
        return _compute_on(v, day, there, lng, offset, asr, ramadan, [], elevation, height, imsak_minutes)

    north = v.get('north')
    extra = north['minutes'] if north and lat >= north['latitude'] else 0
    plain = solve(horizon, False) if 'altitudes' in v or 'latitudes' in v else None
    r = {
        'sunrise': sunrise + v.get('sunriseSafetyMinutes', 0) - extra,
        'sunset': sunset if plain is None else plain,
        'dhuhr': (solver.transit + solver.wave + offset) * 60 + v.get('dhuhrSafetyMinutes', 0) + extra,
    }
    shadow = ('asr', 2 if asr == 'hanafi' else 1)
    x = solve(shadow, False, 'asr')
    if x is not None:
        r['asr'] = x + v.get('asrSafetyMinutes', 0) + extra
    x = solve(-v['maghribAngle'] - lower, False, 'maghrib') if 'maghribAngle' in v else sunset + v.get('maghribMinutes', 0)
    if x is not None:
        r['maghrib'] = x + v.get('maghribSafetyMinutes', 0) + extra + (v.get('maghribRamadanMinutes', 0) if ramadan else 0)

    fajr = solve(-v['fajrAngle'], True, 'fajr') if 'fajrAngle' in v else None
    isha = None
    if 'ishaAngle' in v:
        isha = solve(-v['ishaAngle'], False, 'isha')
    elif 'ishaMinutes' in v:
        isha = sunset + ((ramadan and v.get('ishaRamadanMinutes')) or v['ishaMinutes'])

    if 'seasonalRule' in v:
        fixed = 'ishaMinutes' in v
        if abs(lat) >= 55:  # a seventh of the night replaces the angle
            seventh = (sunrise + 1440 - sunset) / 7
            fajr = sunrise - seventh
            isha = isha if fixed else sunset + seventh
        limit = sunrise - _seasonal(_MC_FAJR, lat, day)
        fajr = limit if fajr is None else max(fajr, limit)
        if not fixed:
            limit = sunset + _seasonal(_MC_ISHA[v['shafaq']], lat, day)
            isha = limit if isha is None else min(isha, limit)

    for step in [] if 'seasonalRule' in v else steps:
        start, end = step.get('appliesFrom'), step.get('appliesUntil')
        if start and end:
            today = _civil(day).isoformat()[5:]
            if not (start <= today <= end if start <= end else today >= start or today <= end):
                continue
        for_fajr, for_isha = step['prayers'] in ('fajr', 'both'), step['prayers'] in ('isha', 'both')
        if step['kind'] == 'fixed_minutes':
            trigger = step.get('triggerAngle', v.get('fajrAngle'))
            # Fajr's night ends this morning, Isha's the next.
            night = _Solver(day + 1, lat, lng, at_midnight, {}) if for_isha else solver
            if trigger is not None and night.solve(-trigger, True) is None:
                if for_fajr:
                    fajr = sunrise + step['minutes']
                else:
                    isha = sunset + step['minutes']
            continue
        if step['kind'] == 'nearest_latitude':
            # Only a sign that never appears is replaced: by its share of the night where it does appear.
            there = _Solver(day, step['latitude'] if lat > 0 else -step['latitude'], lng, at_midnight, {})
            rise, set_ = there.solve(horizon, True), there.solve(horizon, False)
            if rise is None or set_ is None:
                continue
            scale = (sunrise + 1440 - sunset) / (rise + 24 - set_)
            if fajr is None and 'fajrAngle' in v:
                dawn = there.solve(-v['fajrAngle'], True)
                fajr = None if dawn is None else sunrise - (rise - dawn) * scale
            if isha is None and 'ishaAngle' in v:
                dusk = there.solve(-v['ishaAngle'], False)
                isha = None if dusk is None else sunset + (dusk - set_) * scale
            # Where the sun is too low for a shadow, or Asr would fall together with Dhuhr, Asr takes its usual share of the
            # afternoon.
            usual = there.solve(shadow, False) if r.get('asr', -inf) < r['dhuhr'] + 1 else None
            if usual is not None:
                noon = (solver.transit + offset) * 60
                share = (usual - there.transit) / (set_ - there.transit)
                r['asr'] = noon + share * (sunset - noon) + v.get('asrSafetyMinutes', 0) + extra
            continue
        # Twilight capped at a share of the night.
        following = None
        if step.get('night') == 'coming':
            following = local(_Solver(day + 1, lat, lng, at_midnight, v).solve(horizon, True, 'sunrise'))
        night_length = (sunrise if following is None else following) + 1440 - sunset
        portion = lambda angle: (angle / 60 if step['kind'] == 'angle_based' else step['fraction']) * night_length
        if for_fajr and (step['kind'] != 'angle_based' or 'fajrAngle' in v):
            part = portion(v.get('fajrAngle'))
            if fajr is None or sunrise - fajr > part:
                fajr = sunrise - part
        if for_isha and 'ishaAngle' in v:
            part = portion(v['ishaAngle'])
            if isha is None or isha - sunset > part:
                isha = sunset + part

    if fajr is not None:
        margin = v.get('fajrSafetyMinutes', 0)
        r['fajr'] = fajr + margin
        if imsak_minutes is not None:
            r['imsak'] = r['fajr'] - imsak_minutes
        r['suhoorEnd'] = min(r.get('imsak', inf), fajr + min(0, margin))
    if isha is not None:
        r['isha'] = isha + v.get('ishaSafetyMinutes', 0)
    return r


# BEGIN DATA (generated by scripts/build-drop-in.mjs)
_DATA = (
    r'{"version":"0.1.1","townRadiusKm":20,"methods":{"afghanistan":{"name":"Ministry of Guidance, Hajj and Awqaf (A'
    r'fghanistan)","country":"AF","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSaf'
    r'etyMinutes":3,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":3,"maghribSafetyMinutes":5,"'
    r'ishaSafetyMinutes":5,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAng'
    r'le":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":1.27,"sunriseSafetyMinutes":-0.65,"dhuhrSafetyMin'
    r'utes":0.97,"asrSafetyMinutes":-0.57,"maghribSafetyMinutes":3.76,"ishaSafetyMinutes":0.28,"rounding":"nearest",'
    r'"sunriseAltitude":-0.833,"roundings":{"sunset":"safe"},"steps":[]}}]},"algeria":{"name":"Ministry of Religious'
    r' Affairs and Wakfs (Algeria)","country":"DZ","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMi'
    r'nutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSa'
    r'fetyMinutes":4,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},'
    r'"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0.72,"sunriseSafetyMinutes":-0'
    r'.1,"dhuhrSafetyMinutes":0.63,"asrSafetyMinutes":1.01,"maghribSafetyMinutes":4.61,"ishaSafetyMinutes":0.62,"rou'
    r'nding":"nearest","sunriseAltitude":-0.833,"altitudes":{"sunrise":0.12,"sunset":0.185,"asr":0.065,"fajr":-0.03,'
    r'"isha":-0.02},"roundings":{},"steps":[],"towns":[{"lat":36.73225,"lng":3.08746,"fajrSafetyMinutes":-0.54,"sunr'
    r'iseSafetyMinutes":-0.46,"asrSafetyMinutes":0.99,"maghribSafetyMinutes":4.82,"ishaSafetyMinutes":1.83,"altitude'
    r's":{"sunrise":0.2,"sunset":0.222,"asr":0.06,"fajr":0.225,"isha":0.233},"latitudes":{"sunrise":36.777,"sunset":'
    r'36.77,"asr":36.736,"fajr":36.847,"isha":36.843}}],"atTown":true}}]},"awqaf-ae":{"name":"General Authority of I'
    r'slamic Affairs, Endowments and Zakat (UAE)","country":"AE","versions":[{"cautious":{"fajrAngle":18,"ishaAngle"'
    r':18,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-5,"dhuhrSafetyMinutes":3,"asrSafetyMinute'
    r's":2,"maghribSafetyMinutes":4,"ishaSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition'
    r'":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafety'
    r'Minutes":-0.94,"sunriseSafetyMinutes":-3.38,"dhuhrSafetyMinutes":2.25,"asrSafetyMinutes":0.62,"maghribSafetyMi'
    r'nutes":1.21,"ishaSafetyMinutes":0.29,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","su'
    r'nAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"formula":'
    r'"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact"}},"altitudes":{"sunset":-0.365,"asr":0.025},"asr'
    r'Shadow":"noon","roundings":{},"steps":[],"towns":[{"lat":24.45118,"lng":54.39696,"fajrSafetyMinutes":-1.01,"su'
    r'nriseSafetyMinutes":-0.96,"dhuhrSafetyMinutes":2.38,"asrSafetyMinutes":0.29,"maghribSafetyMinutes":0.52,"ishaS'
    r'afetyMinutes":0.28,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.044,"isha":-0.026},"latitudes":{"asr'
    r'":24.467}},{"lat":25.40177,"lng":55.47878,"fajrSafetyMinutes":-0.41,"sunriseSafetyMinutes":-0.59,"dhuhrSafetyM'
    r'inutes":2.18,"asrSafetyMinutes":0.11,"maghribSafetyMinutes":0.12,"ishaSafetyMinutes":-0.02,"altitudes":{"sunri'
    r'se":-0.549,"sunset":-0.559,"asr":-0.04,"fajr":-0.041,"isha":-0.045},"latitudes":{"asr":25.417}},{"lat":24.1916'
    r'7,"lng":55.76056,"fajrSafetyMinutes":-1.06,"sunriseSafetyMinutes":-2.23,"dhuhrSafetyMinutes":2.92,"asrSafetyMi'
    r'nutes":0.85,"maghribSafetyMinutes":1.12,"ishaSafetyMinutes":0.92,"altitudes":{"sunrise":-0.549,"sunset":-0.57,'
    r'"asr":-0.04,"fajr":-0.041},"latitudes":{"sunrise":24.207,"sunset":24.207,"asr":24.215,"fajr":24.207,"isha":24.'
    r'211}},{"lat":25.07725,"lng":55.30927,"fajrSafetyMinutes":-1.95,"sunriseSafetyMinutes":-0.92,"dhuhrSafetyMinute'
    r's":2.89,"asrSafetyMinutes":0.88,"maghribSafetyMinutes":2.87,"ishaSafetyMinutes":2.68,"altitudes":{"sunrise":-0'
    r'.549,"sunset":-0.14,"asr":-0.031,"isha":0.361},"latitudes":{"sunrise":25.085,"sunset":25.13,"asr":25.1,"fajr":'
    r'24.77,"isha":25.204},"second":{"fajr":{"latitude":25.19,"minutes":1,"keep":"later"}}},{"lat":25.11641,"lng":56'
    r'.34141,"fajrSafetyMinutes":0.13,"sunriseSafetyMinutes":0.15,"dhuhrSafetyMinutes":2.13,"asrSafetyMinutes":0.05,'
    r'"maghribSafetyMinutes":0.27,"ishaSafetyMinutes":0.13,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.04'
    r'},"latitudes":{"sunrise":25.494,"sunset":25.49,"asr":25.501,"fajr":25.501,"isha":25.501}},{"lat":25.78953,"lng'
    r'":55.9432,"fajrSafetyMinutes":-0.62,"sunriseSafetyMinutes":-0.74,"dhuhrSafetyMinutes":2.23,"asrSafetyMinutes":'
    r'0.16,"maghribSafetyMinutes":0.37,"ishaSafetyMinutes":0.3,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-'
    r'0.04,"fajr":-0.03,"isha":0.015},"latitudes":{"sunrise":25.735,"sunset":25.731,"asr":25.735,"fajr":25.735,"isha'
    r'":25.743}},{"lat":25.3342,"lng":55.41221,"sunriseSafetyMinutes":-0.92,"asrSafetyMinutes":0.18,"maghribSafetyMi'
    r'nutes":0.39,"ishaSafetyMinutes":0.25,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.04},"latitudes":{"'
    r'sunrise":25.308,"sunset":25.308,"asr":25.316,"fajr":25.316,"isha":25.316}}],"atTown":true}}]},"awqaf-quds":{"n'
    r'ame":"Islamic Awqaf Department, Jerusalem","country":"PS","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":'
    r'17.9,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":0,"asrSafetyMinut'
    r'es":0,"maghribSafetyMinutes":3,"ishaSafetyMinutes":1,"rounding":"up","sunriseAltitude":-1.6,"elevationCorrecti'
    r'on":false,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.9,"maghribMinutes":0,"fajrSafety'
    r'Minutes":-0.58,"sunriseSafetyMinutes":3.11,"dhuhrSafetyMinutes":-0.42,"asrSafetyMinutes":0.61,"maghribSafetyMi'
    r'nutes":6.06,"ishaSafetyMinutes":-0.01,"rounding":"nearest","sunriseAltitude":-1.6,"elevationCorrection":false,'
    r'"year":1972,"sunAt":{"sunrise":{"utc":21},"sunset":{"utc":21},"dhuhr":{"utc":0,"formula":"exact"},"asr":{"utc"'
    r':21},"fajr":{"utc":21},"isha":{"utc":21}},"altitudes":{"sunrise":-0.425,"sunset":0.745,"asr":0.165,"fajr":0.02'
    r'},"roundings":{"sunset":"up"},"steps":[],"towns":[{"lat":31.7761,"lng":35.2358,"fajrSafetyMinutes":-3.43,"sunr'
    r'iseSafetyMinutes":-1.04,"asrSafetyMinutes":0.78,"maghribSafetyMinutes":3.57,"ishaSafetyMinutes":3.29,"altitude'
    r's":{},"latitudes":{"sunrise":30.98,"sunset":31.19,"asr":31.29,"fajr":31.07,"isha":30.99},"second":{"sunrise":{'
    r'"latitude":32.03,"minutes":1.88,"keep":"later"},"sunset":{"latitude":31.99,"minutes":-1,"keep":"earlier"},"asr'
    r'":{"latitude":31.93,"minutes":-1,"keep":"earlier"},"fajr":{"latitude":32.02,"minutes":3,"keep":"later"},"isha"'
    r':{"latitude":32.1,"minutes":-3,"keep":"earlier"}}}],"atTown":true}}]},"bangladesh":{"name":"Islamic Foundation'
    r' Bangladesh","country":"BD","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSaf'
    r'etyMinutes":2,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMinutes":2,"i'
    r'shaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngl'
    r'e":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":2.82,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes"'
    r':0,"asrSafetyMinutes":0,"maghribSafetyMinutes":4.34,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitud'
    r'e":-0.833,"sunAt":{"sunset":{"utc":21,"formula":"brief"},"fajr":{"utc":21,"formula":"brief"}},"altitudes":{"su'
    r'nset":0.625},"roundings":{"sunrise":"safe","dhuhr":"safe","asr":"safe","sunset":"safe","isha":"safe"},"steps":'
    r'[]}}]},"bosnia":{"name":"Rijaset of the Islamic Community in Bosnia and Herzegovina","country":"BA","versions"'
    r':[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"sunriseSafetyMinutes":-7,"dhuhrSafetyMinutes"'
    r':1,"asrSafetyMinutes":1,"maghribSafetyMinutes":7,"ishaSafetyMinutes":1,"rounding":"safe","sunriseAltitude":-0.'
    r'833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"sunriseSafetyMinut'
    r'es":-4.1,"dhuhrSafetyMinutes":1.02,"asrSafetyMinutes":0.38,"maghribSafetyMinutes":7.19,"ishaSafetyMinutes":-0.'
    r'11,"rounding":"nearest","sunriseAltitude":-0.833,"year":1954,"sunAt":{"sunrise":{"formula":"brief"},"sunset":{'
    r'"utc":21,"formula":"brief"},"dhuhr":{"local":12},"asr":{"utc":21,"formula":"brief"},"fajr":{"utc":21,"formula"'
    r':"brief"}},"altitudes":{"sunrise":-0.34,"sunset":0.185,"asr":0.06,"fajr":0.07,"isha":-0.025},"fajrSafetyMinute'
    r's":-0.29,"roundings":{"sunset":"safe"},"steps":[],"towns":[{"lat":43.86667,"lng":18.43333,"sunriseSafetyMinute'
    r's":-7.03,"asrSafetyMinutes":1.95,"maghribSafetyMinutes":7.84,"ishaSafetyMinutes":0,"altitudes":{"sunrise":0.16'
    r'4,"sunset":0.304,"asr":0.289,"fajr":-0.085,"isha":-0.007},"fajrSafetyMinutes":0.46,"latitudes":{"sunrise":43.9'
    r'94,"sunset":43.898,"asr":43.675,"fajr":43.775,"isha":43.875}}],"atTown":true}}]},"brunei":{"name":"Ministry of'
    r' Religious Affairs (Brunei)","country":"BN","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"maghribMin'
    r'utes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":2,"asrSafetyMinutes":1,"maghribSa'
    r'fetyMinutes":1,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},'
    r'"closest":{"fajrAngle":20,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.'
    r'02,"dhuhrSafetyMinutes":1.09,"asrSafetyMinutes":0.02,"maghribSafetyMinutes":0.02,"ishaSafetyMinutes":-0.09,"ro'
    r'unding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"utc":0,"formula":"brief"},"sunset":{"utc":0,"f'
    r'ormula":"brief"},"dhuhr":{"utc":0,"formula":"brief"},"asr":{"utc":0,"formula":"brief"},"fajr":{"utc":0,"formul'
    r'a":"brief"},"isha":{"utc":0,"formula":"brief"}},"altitudes":{"isha":-0.025},"roundings":{},"steps":[]}}]},"diy'
    r'anet":{"name":"Diyanet \u0130\u015fleri Ba\u015fkanl\u0131\u011f\u0131","country":"TR","versions":[{"until":"1983-01-01","cautious":{"fajrAn'
    r'gle":19,"ishaAngle":17,"roundings":{},"steps":[]},"closest":{"fajrAngle":19,"ishaAngle":17,"rounding":"nearest'
    r'","roundings":{},"steps":[]}},{"from":"1983-01-01","cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":'
    r'0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-7,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":4,"maghribSafetyMi'
    r'nutes":7,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"sunPosition":"daily_0h_ut","roundin'
    r'gs":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":-0.18,"sunr'
    r'iseSafetyMinutes":-7.02,"dhuhrSafetyMinutes":5.07,"asrSafetyMinutes":4.02,"maghribSafetyMinutes":6.91,"ishaSaf'
    r'etyMinutes":-0.03,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"daily_0h_ut","sunAt":{"sunrise"'
    r':{"utc":0,"formula":"exact"},"sunset":{"utc":0,"formula":"exact"},"dhuhr":{"utc":0,"formula":"exact"},"asr":{"'
    r'utc":0,"formula":"exact"},"fajr":{"utc":0,"formula":"exact"},"isha":{"utc":0,"formula":"exact"}},"altitudes":{'
    r'"sunrise":0.03,"sunset":-0.04,"asr":-0.02,"fajr":0.05,"isha":-0.02},"roundings":{"sunset":"safe"},"steps":[],"'
    r'towns":[{"lat":39.91987,"lng":32.85427,"fajrSafetyMinutes":0.08,"sunriseSafetyMinutes":-7.01,"dhuhrSafetyMinut'
    r'es":5.03,"asrSafetyMinutes":4.11,"maghribSafetyMinutes":7.04,"ishaSafetyMinutes":0.02,"altitudes":{"sunrise":0'
    r'.011,"asr":0.007,"fajr":-0.007,"isha":-0.005},"latitudes":{"sunrise":39.939,"sunset":39.939,"asr":39.935,"fajr'
    r'":39.935,"isha":39.935}},{"lat":36.90812,"lng":30.69556,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":-6.79,'
    r'"dhuhrSafetyMinutes":5.08,"asrSafetyMinutes":4.13,"maghribSafetyMinutes":7.09,"ishaSafetyMinutes":0.06,"altitu'
    r'des":{"sunrise":-0.022,"asr":0.003,"fajr":0.015,"isha":-0.005},"latitudes":{"sunrise":36.878,"sunset":36.878,"'
    r'asr":36.878,"fajr":36.886,"isha":36.878}},{"lat":41.005,"lng":39.72694,"fajrSafetyMinutes":0.08,"sunriseSafety'
    r'Minutes":-6.84,"dhuhrSafetyMinutes":5.15,"asrSafetyMinutes":4.15,"maghribSafetyMinutes":7.16,"ishaSafetyMinute'
    r's":0.17,"altitudes":{"asr":-0.008,"fajr":0.015,"isha":-0.001},"latitudes":{"isha":40.998}}],"atTown":true}}]},'
    r'"dum-rf":{"name":"Spiritual Administration of Muslims of the Russian Federation","country":"RU","versions":[{"'
    r'cautious":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-5,"d'
    r'huhrSafetyMinutes":6,"maghribSafetyMinutes":6,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.'
    r'833,"sunPosition":"instant","asrSafetyMinutes":1,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAng'
    r'le":15,"maghribMinutes":0,"fajrSafetyMinutes":2.06,"sunriseSafetyMinutes":-3.82,"dhuhrSafetyMinutes":4.99,"mag'
    r'hribSafetyMinutes":4.96,"ishaSafetyMinutes":-0.03,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":'
    r'"instant","sunAt":{"sunrise":{"formula":"brief"},"sunset":{"utc":21,"formula":"exact"},"dhuhr":{"utc":21,"form'
    r'ula":"exact"},"asr":{"utc":21,"formula":"exact"},"fajr":{"local":5,"formula":"brief"},"isha":{"utc":21,"formul'
    r'a":"exact"}},"altitudes":{"sunrise":-0.095,"asr":0.025,"fajr":-0.235},"asrSafetyMinutes":0.61,"roundings":{},"'
    r'steps":[]}}]},"egypt":{"name":"Egyptian General Survey Authority","country":"EG","versions":[{"cautious":{"faj'
    r'rAngle":19.5,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"dhuhrSafetyMi'
    r'nutes":0,"asrSafetyMinutes":0,"maghribSafetyMinutes":0,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitud'
    r'e":-0.833,"sunPosition":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":19.5,"ishaAngle":17.5,"mag'
    r'hribMinutes":0,"fajrSafetyMinutes":0.21,"sunriseSafetyMinutes":0.34,"dhuhrSafetyMinutes":-0.08,"asrSafetyMinut'
    r'es":-0.05,"maghribSafetyMinutes":0.3,"ishaSafetyMinutes":-0.06,"rounding":"nearest","sunriseAltitude":-0.833,"'
    r'sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{"formula":'
    r'"exact"},"asr":{"formula":"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact"}},"altitudes":{"sunris'
    r'e":-0.095,"sunset":0.065,"asr":0.01,"fajr":-0.06},"asrShadow":"noon","roundings":{"sunset":"safe"},"steps":[],'
    r'"towns":[{"lat":30.06263,"lng":31.24967,"fajrSafetyMinutes":-0.13,"sunriseSafetyMinutes":-0.32,"dhuhrSafetyMin'
    r'utes":-0.1,"asrSafetyMinutes":-0.1,"maghribSafetyMinutes":-0.04,"ishaSafetyMinutes":-0.16,"altitudes":{"sunris'
    r'e":0.034,"fajr":0.003,"isha":-0.015},"latitudes":{"sunrise":30.074,"sunset":30.074,"asr":30.074,"fajr":30.074,'
    r'"isha":30.074}},{"lat":24.09082,"lng":32.89942,"fajrSafetyMinutes":-0.22,"sunriseSafetyMinutes":0.07,"dhuhrSaf'
    r'etyMinutes":-0.06,"asrSafetyMinutes":-0.06,"maghribSafetyMinutes":-0.02,"ishaSafetyMinutes":-0.01,"altitudes":'
    r'{"sunrise":-0.041,"fajr":0.033,"isha":0.015},"latitudes":{"sunrise":23.933,"sunset":23.94,"asr":23.94,"fajr":2'
    r'3.94,"isha":23.94}},{"lat":31.20176,"lng":29.91582,"fajrSafetyMinutes":-0.23,"sunriseSafetyMinutes":-0.25,"dhu'
    r'hrSafetyMinutes":-0.2,"asrSafetyMinutes":-0.2,"maghribSafetyMinutes":-0.15,"ishaSafetyMinutes":-0.29,"altitude'
    r's":{"fajr":0.003,"isha":-0.019},"latitudes":{"sunrise":31.228,"sunset":31.228,"asr":31.228,"fajr":31.228,"isha'
    r'":31.228}},{"lat":22.22273,"lng":36.64679,"fajrSafetyMinutes":-0.25,"sunriseSafetyMinutes":-0.08,"dhuhrSafetyM'
    r'inutes":-0.01,"asrSafetyMinutes":0,"maghribSafetyMinutes":0.05,"ishaSafetyMinutes":-0.01,"altitudes":{"fajr":0'
    r'.052}},{"lat":31.55371,"lng":25.15793,"fajrSafetyMinutes":-0.15,"sunriseSafetyMinutes":-0.09,"dhuhrSafetyMinut'
    r'es":-0.03,"asrSafetyMinutes":-0.03,"maghribSafetyMinutes":-0.07,"ishaSafetyMinutes":-0.03,"altitudes":{"sunset'
    r'":-0.019,"fajr":0.022},"latitudes":{"sunrise":31.524,"sunset":31.539,"asr":31.539,"fajr":31.539,"isha":31.539}'
    r'}],"atTown":true}}]},"grande-mosquee-paris":{"name":"Grande Mosqu\u00e9e de Paris","country":"FR","versions":[{"cau'
    r'tious":{"ishaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinute'
    r's":5,"asrSafetyMinutes":1,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"up","seasonalRule":"moons'
    r'ighting_committee","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"ishaMinutes":90,"maghribMin'
    r'utes":0,"fajrSafetyMinutes":-0.01,"sunriseSafetyMinutes":0.01,"dhuhrSafetyMinutes":4.96,"asrSafetyMinutes":-1.'
    r'94,"maghribSafetyMinutes":2.95,"ishaSafetyMinutes":-0.05,"rounding":"nearest","seasonalRule":"moonsighting_com'
    r'mittee","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{'
    r'"formula":"exact"},"asr":{"utc":24,"formula":"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact"}},"'
    r'altitudes":{"asr":-0.31},"asrShadow":"noon","roundings":{"sunset":"up"},"steps":[]}}]},"iraq":{"name":"Sunni E'
    r'ndowment Diwan (Iraq)","country":"IQ","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":'
    r'0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":3,"maghribSafetyMi'
    r'nutes":3,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest"'
    r':{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.01,"dhuhr'
    r'SafetyMinutes":5.03,"asrSafetyMinutes":3.11,"maghribSafetyMinutes":2.25,"ishaSafetyMinutes":0.11,"rounding":"n'
    r'earest","sunriseAltitude":-0.833,"year":2021,"sunAt":{"sunrise":{"formula":"brief"},"sunset":{"formula":"brief'
    r'"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"formula":"brief"},"isha":{"formula":"brief"}'
    r'},"altitudes":{"sunrise":-0.175,"sunset":-0.135,"asr":-0.02,"isha":0.015},"asrShadow":"noon","roundings":{"sun'
    r'set":"safe"},"steps":[]}}]},"isna":{"name":"Islamic Society of North America (ISNA)","country":null,"versions"'
    r':[{"until":"2011-09-25","cautious":{"fajrAngle":15,"ishaAngle":15,"maghribMinutes":0,"roundings":{},"steps":[]'
    r'}},{"from":"2011-09-25","until":"2017-10-27","cautious":{"fajrAngle":17.5,"ishaAngle":15,"maghribMinutes":0,"r'
    r'oundings":{},"steps":[]}},{"from":"2017-10-27","cautious":{"fajrAngle":15,"ishaAngle":15,"maghribMinutes":0,"r'
    r'oundings":{},"steps":[]}}]},"jakim":{"name":"JAKIM (Department of Islamic Development Malaysia)","country":"MY'
    r'","versions":[{"until":"2020-04-24","cautious":{"fajrAngle":20,"ishaAngle":18,"roundings":{},"steps":[]},"clos'
    r'est":{"fajrAngle":20,"ishaAngle":18,"rounding":"nearest","roundings":{},"steps":[]}},{"from":"2020-04-24","cau'
    r'tious":{"fajrAngle":18,"ishaAngle":18,"fajrSafetyMinutes":5,"sunriseSafetyMinutes":-4,"dhuhrSafetyMinutes":5,"'
    r'asrSafetyMinutes":5,"maghribSafetyMinutes":5,"ishaSafetyMinutes":5,"rounding":"nearest","roundings":{},"steps"'
    r':[],"towns":[{"lat":4.4155,"lng":101.3836,"sunriseSafetyMinutes":-7,"maghribSafetyMinutes":7}]},"closest":{"fa'
    r'jrAngle":18,"ishaAngle":18,"fajrSafetyMinutes":1.09,"sunriseSafetyMinutes":-0.46,"dhuhrSafetyMinutes":2.2,"asr'
    r'SafetyMinutes":1.19,"maghribSafetyMinutes":1.3,"ishaSafetyMinutes":1.19,"rounding":"nearest","sunAt":{"sunrise'
    r'":{"local":6,"formula":"exact"},"sunset":{"local":18,"formula":"exact"},"dhuhr":{"local":12,"formula":"exact"}'
    r',"asr":{"local":13,"formula":"exact"},"fajr":{"local":5,"formula":"exact"},"isha":{"local":18,"formula":"exact'
    r'"}},"roundings":{},"steps":[],"towns":[{"lat":1.4655,"lng":103.7578,"fajrSafetyMinutes":1.59,"sunriseSafetyMin'
    r'utes":0.19,"dhuhrSafetyMinutes":2.48,"asrSafetyMinutes":2.14,"maghribSafetyMinutes":1.61,"ishaSafetyMinutes":1'
    r'.02,"altitudes":{"sunrise":0.052,"sunset":0.055,"asr":0.156,"fajr":-0.047,"isha":-0.086},"latitudes":{"sunrise'
    r'":1.715,"sunset":1.715,"asr":1.715,"fajr":1.719,"isha":1.704}},{"lat":6.4414,"lng":100.19862,"fajrSafetyMinute'
    r's":2.71,"sunriseSafetyMinutes":-3.55,"dhuhrSafetyMinutes":1.88,"asrSafetyMinutes":0.81,"maghribSafetyMinutes":'
    r'3.08,"ishaSafetyMinutes":2.37,"altitudes":{"sunrise":0.798,"sunset":0.54,"fajr":-0.511,"isha":0.37},"latitudes'
    r'":{"sunrise":6.475,"sunset":6.449,"asr":6.457,"fajr":6.66,"isha":6.449}},{"lat":5.9749,"lng":116.0724,"fajrSaf'
    r'etyMinutes":-1.52,"sunriseSafetyMinutes":-1.68,"dhuhrSafetyMinutes":2.14,"asrSafetyMinutes":1.46,"maghribSafet'
    r'yMinutes":2.45,"ishaSafetyMinutes":2.39,"altitudes":{"sunrise":0.415,"sunset":0.325,"asr":0.087,"fajr":0.616,"'
    r'isha":0.314},"latitudes":{"sunrise":5.76,"sunset":5.738,"asr":5.692,"fajr":5.786,"isha":5.76}},{"lat":1.55,"ln'
    r'g":110.33333,"fajrSafetyMinutes":1.01,"sunriseSafetyMinutes":0.28,"dhuhrSafetyMinutes":3.84,"asrSafetyMinutes"'
    r':2.85,"maghribSafetyMinutes":4.33,"ishaSafetyMinutes":3.46,"altitudes":{"sunrise":0.36,"sunset":0.374,"asr":0.'
    r'021,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":1.828,"sunset":1.828,"asr":1.798,"fajr":1.828,"isha":1.8'
    r'4}},{"lat":3.1412,"lng":101.68653,"fajrSafetyMinutes":-1.04,"sunriseSafetyMinutes":-2.3,"dhuhrSafetyMinutes":2'
    r'.77,"asrSafetyMinutes":0.7,"maghribSafetyMinutes":1.03,"ishaSafetyMinutes":1.42,"altitudes":{"sunrise":0.36,"s'
    r'unset":0.055,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":3.205,"sunset":2.69,"asr":2.58,"fajr":2.62,"ish'
    r'a":2.64},"second":{"sunset":{"latitude":3.67,"minutes":1,"keep":"later"},"asr":{"latitude":3.75,"minutes":1,"k'
    r'eep":"later"},"fajr":{"latitude":3.75,"minutes":1,"keep":"later"},"isha":{"latitude":3.74,"minutes":1,"keep":"'
    r'later"}}},{"lat":2.03046,"lng":103.31689,"fajrSafetyMinutes":1.07,"sunriseSafetyMinutes":-0.17,"dhuhrSafetyMin'
    r'utes":2.06,"asrSafetyMinutes":0.98,"maghribSafetyMinutes":1.21,"ishaSafetyMinutes":1.09,"altitudes":{"sunrise"'
    r':0.035,"sunset":0.062,"fajr":-0.025,"isha":0.036},"latitudes":{"sunrise":1.653,"sunset":1.653,"asr":1.653,"faj'
    r'r":1.653,"isha":1.653}},{"lat":2.0442,"lng":102.5689,"fajrSafetyMinutes":0.56,"sunriseSafetyMinutes":-0.33,"dh'
    r'uhrSafetyMinutes":1.72,"asrSafetyMinutes":1.72,"maghribSafetyMinutes":0.62,"ishaSafetyMinutes":0.54,"altitudes'
    r'":{"sunrise":-0.006,"asr":0.23,"fajr":0.019,"isha":-0.019},"latitudes":{"sunrise":2.267,"sunset":2.267,"asr":2'
    r'.267,"fajr":2.267,"isha":2.267}},{"lat":6.12104,"lng":100.36014,"fajrSafetyMinutes":-1.96,"sunriseSafetyMinute'
    r's":-3.22,"dhuhrSafetyMinutes":2.29,"asrSafetyMinutes":-0.41,"maghribSafetyMinutes":1.36,"ishaSafetyMinutes":0.'
    r'86,"altitudes":{"sunrise":0.36,"sunset":0.026,"asr":-0.362,"fajr":0.757,"isha":-0.079},"latitudes":{"sunrise":'
    r'6.31,"sunset":6.195,"asr":6.21,"fajr":6.34,"isha":6.21}},{"lat":5.58822,"lng":100.37085,"fajrSafetyMinutes":-1'
    r'.26,"sunriseSafetyMinutes":-3.11,"dhuhrSafetyMinutes":1.34,"asrSafetyMinutes":0.06,"maghribSafetyMinutes":0.65'
    r',"ishaSafetyMinutes":-1.14,"altitudes":{"sunrise":0.36,"sunset":0.055,"asr":-0.242,"fajr":0.419,"isha":-0.49},'
    r'"latitudes":{"sunrise":5.56,"sunset":5.09,"asr":5.658,"fajr":5.35,"isha":5.807},"second":{"sunrise":{"latitude'
    r'":6.35,"minutes":0,"keep":"earlier"},"sunset":{"latitude":6.19,"minutes":-0.12,"keep":"later"},"fajr":{"latitu'
    r'de":6.26,"minutes":-0.06,"keep":"later"}}},{"lat":5.83333,"lng":100.75,"fajrSafetyMinutes":-1.53,"sunriseSafet'
    r'yMinutes":-3.65,"dhuhrSafetyMinutes":2.85,"asrSafetyMinutes":0.4,"maghribSafetyMinutes":2.04,"ishaSafetyMinute'
    r's":1.43,"altitudes":{"sunrise":0.36,"sunset":0.055,"asr":-0.311,"fajr":0.791,"isha":-0.068},"latitudes":{"sunr'
    r'ise":6.303,"sunset":6.192,"asr":6.233,"fajr":6.352,"isha":6.233}},{"lat":5.6,"lng":100.65,"fajrSafetyMinutes":'
    r'-0.75,"sunriseSafetyMinutes":-5.66,"dhuhrSafetyMinutes":1.45,"asrSafetyMinutes":0.76,"maghribSafetyMinutes":2.'
    r'2,"ishaSafetyMinutes":3.65,"altitudes":{"sunrise":0.36,"sunset":0.31,"asr":-0.06,"fajr":0.419,"isha":0.674},"l'
    r'atitudes":{"sunrise":4.8,"sunset":5.378,"asr":5.404,"fajr":5.593,"isha":5.578},"second":{"sunrise":{"latitude"'
    r':6.32,"minutes":1.59,"keep":"later"}}},{"lat":5.36499,"lng":100.56177,"fajrSafetyMinutes":-0.66,"sunriseSafety'
    r'Minutes":-4.44,"dhuhrSafetyMinutes":2.1,"asrSafetyMinutes":2.01,"maghribSafetyMinutes":-1.36,"ishaSafetyMinute'
    r's":1.95,"altitudes":{"sunrise":0.36,"sunset":-0.62,"asr":0.193,"fajr":0.419,"isha":0.166},"latitudes":{"sunris'
    r'e":4.56,"sunset":5.235,"asr":5.028,"fajr":5.27,"isha":5.127},"second":{"sunrise":{"latitude":5.82,"minutes":0.'
    r'88,"keep":"later"},"fajr":{"latitude":6.16,"minutes":-0.94,"keep":"later"}}},{"lat":6.32649,"lng":99.8432,"faj'
    r'rSafetyMinutes":-0.7,"sunriseSafetyMinutes":-2.35,"dhuhrSafetyMinutes":2.22,"asrSafetyMinutes":1.03,"maghribSa'
    r'fetyMinutes":1.09,"ishaSafetyMinutes":1.56,"altitudes":{"sunrise":0.377,"sunset":0.055,"fajr":0.419,"isha":0.1'
    r'66},"latitudes":{"sunrise":6.307,"sunset":5.94,"asr":5.73,"fajr":6.25,"isha":5.96},"second":{"sunset":{"latitu'
    r'de":7.02,"minutes":0,"keep":"later"},"asr":{"latitude":7.01,"minutes":0,"keep":"later"},"fajr":{"latitude":7.1'
    r'3,"minutes":0,"keep":"later"},"isha":{"latitude":6.92,"minutes":0,"keep":"later"}}},{"lat":6.12361,"lng":102.2'
    r'4333,"fajrSafetyMinutes":-0.22,"sunriseSafetyMinutes":-1.38,"dhuhrSafetyMinutes":2.61,"asrSafetyMinutes":1.53,'
    r'"maghribSafetyMinutes":3.44,"ishaSafetyMinutes":-1.6,"altitudes":{"sunrise":0.46,"sunset":0.451,"fajr":0.419,"'
    r'isha":0.166},"latitudes":{"sunrise":6.035,"sunset":6.035,"asr":6.009,"fajr":6.061,"isha":5.7},"second":{"isha"'
    r':{"latitude":6.37,"minutes":0,"keep":"earlier"}}},{"lat":4.88441,"lng":101.96857,"fajrSafetyMinutes":0.5,"sunr'
    r'iseSafetyMinutes":-0.13,"dhuhrSafetyMinutes":3.44,"asrSafetyMinutes":2.38,"maghribSafetyMinutes":4.2,"ishaSafe'
    r'tyMinutes":-0.72,"altitudes":{"sunrise":0.36,"sunset":0.435,"fajr":0.449,"isha":0.166},"latitudes":{"sunrise":'
    r'4.955,"sunset":4.974,"asr":4.94,"fajr":4.978,"isha":4.62},"second":{"isha":{"latitude":5.3,"minutes":0,"keep":'
    r'"earlier"}}},{"lat":2.196,"lng":102.2405,"fajrSafetyMinutes":-0.18,"sunriseSafetyMinutes":-1.19,"dhuhrSafetyMi'
    r'nutes":2.65,"asrSafetyMinutes":1.89,"maghribSafetyMinutes":3.28,"ishaSafetyMinutes":3.4,"altitudes":{"sunrise"'
    r':0.426,"sunset":0.41,"asr":0.07,"fajr":0.419,"isha":0.432},"latitudes":{"sunrise":2.407,"sunset":2.407,"asr":2'
    r'.407,"fajr":2.407,"isha":2.407}},{"lat":2.7083,"lng":102.5047,"fajrSafetyMinutes":0.09,"sunriseSafetyMinutes":'
    r'0.3,"dhuhrSafetyMinutes":2.76,"asrSafetyMinutes":-1.72,"maghribSafetyMinutes":1.89,"ishaSafetyMinutes":2.3,"al'
    r'titudes":{"sunrise":-0.398,"sunset":0.055,"asr":-0.799,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":2.742'
    r',"sunset":2.45,"fajr":2.61,"isha":2.42},"second":{"sunset":{"latitude":3.02,"minutes":-0.12,"keep":"later"},"f'
    r'ajr":{"latitude":3.5,"minutes":-1,"keep":"later"},"isha":{"latitude":3.02,"minutes":-0.03,"keep":"later"}}},{"'
    r'lat":2.5897,"lng":102.0913,"fajrSafetyMinutes":-1.5,"sunriseSafetyMinutes":-0.03,"dhuhrSafetyMinutes":2.23,"as'
    r'rSafetyMinutes":-2.23,"maghribSafetyMinutes":-1.69,"ishaSafetyMinutes":-2.05,"altitudes":{"sunrise":-0.416,"su'
    r'nset":-0.71,"asr":-0.799,"fajr":0.419,"isha":-0.798},"latitudes":{"sunrise":2.787,"sunset":2.943,"asr":2.843,"'
    r'fajr":2.22,"isha":2.92},"second":{"fajr":{"latitude":3,"minutes":1,"keep":"later"}}},{"lat":2.7297,"lng":101.9'
    r'381,"fajrSafetyMinutes":0.06,"sunriseSafetyMinutes":1.75,"dhuhrSafetyMinutes":2.5,"asrSafetyMinutes":-1.43,"ma'
    r'ghribSafetyMinutes":-0.25,"ishaSafetyMinutes":-0.58,"altitudes":{"sunrise":-0.694,"sunset":-0.415,"asr":-0.668'
    r',"fajr":0.345,"isha":-0.498},"latitudes":{"sunrise":2.682,"sunset":2.656,"asr":2.581,"fajr":2.656,"isha":2.656'
    r'}},{"lat":2.8147,"lng":104.1592,"fajrSafetyMinutes":0.55,"sunriseSafetyMinutes":-0.37,"dhuhrSafetyMinutes":1.6'
    r'1,"asrSafetyMinutes":-1.02,"maghribSafetyMinutes":0.49,"ishaSafetyMinutes":0.51,"altitudes":{"sunrise":-0.021,'
    r'"sunset":-0.008,"asr":-0.344,"fajr":-0.004},"latitudes":{"sunrise":2.804,"sunset":2.804,"asr":2.857,"fajr":2.8'
    r'04,"isha":2.804}},{"lat":3.8077,"lng":103.326,"fajrSafetyMinutes":2.39,"sunriseSafetyMinutes":1.83,"dhuhrSafet'
    r'yMinutes":3.75,"asrSafetyMinutes":1.44,"maghribSafetyMinutes":2.88,"ishaSafetyMinutes":2.39,"altitudes":{"sunr'
    r'ise":-0.036,"sunset":0.055,"asr":-0.256,"fajr":0.064,"isha":-0.06},"latitudes":{"sunrise":3.084,"sunset":3.08,'
    r'"asr":3.084,"fajr":3.084,"isha":3.084}},{"lat":3.586,"lng":102.773,"fajrSafetyMinutes":2.33,"sunriseSafetyMinu'
    r'tes":2.09,"dhuhrSafetyMinutes":4.2,"asrSafetyMinutes":3.14,"maghribSafetyMinutes":3.33,"ishaSafetyMinutes":2.7'
    r'1,"altitudes":{"sunrise":0.009,"sunset":0.055,"fajr":0.189,"isha":-0.094},"latitudes":{"sunrise":3.472,"sunset'
    r'":3.464,"asr":3.402,"fajr":3.464,"isha":3.464}},{"lat":3.52229,"lng":101.90866,"fajrSafetyMinutes":1.2,"sunris'
    r'eSafetyMinutes":0.28,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":0.97,"maghribSafetyMinutes":1.33,"ishaSafety'
    r'Minutes":0.94,"altitudes":{"sunrise":-0.018,"sunset":0.036,"asr":-0.067,"isha":-0.06},"latitudes":{"sunrise":3'
    r'.981,"sunset":3.981,"asr":3.981,"fajr":3.981,"isha":3.974}},{"lat":4.4155,"lng":101.3836,"fajrSafetyMinutes":0'
    r'.49,"sunriseSafetyMinutes":-7.45,"dhuhrSafetyMinutes":1.51,"asrSafetyMinutes":-0.73,"maghribSafetyMinutes":6.1'
    r'5,"ishaSafetyMinutes":0.18,"altitudes":{"sunrise":0.36,"sunset":0.055,"asr":-0.252,"fajr":-0.014,"isha":-0.056'
    r'},"latitudes":{"sunrise":4.12,"sunset":4.21,"asr":4.501,"fajr":4.501,"isha":4.501},"second":{"sunrise":{"latit'
    r'ude":4.91,"minutes":0,"keep":"earlier"},"sunset":{"latitude":4.78,"minutes":0,"keep":"later"}}},{"lat":2.81667'
    r',"lng":103.48333,"fajrSafetyMinutes":1.57,"sunriseSafetyMinutes":0.31,"dhuhrSafetyMinutes":2.6,"asrSafetyMinut'
    r'es":0.66,"maghribSafetyMinutes":1.4,"ishaSafetyMinutes":1.27,"altitudes":{"sunrise":0.052,"sunset":-0.026,"asr'
    r'":-0.189,"fajr":-0.01,"isha":-0.056},"latitudes":{"sunrise":2.887,"sunset":2.887,"asr":2.887,"fajr":2.895,"ish'
    r'a":2.887}},{"lat":5.37278,"lng":100.27972,"fajrSafetyMinutes":-0.4,"sunriseSafetyMinutes":1.31,"dhuhrSafetyMin'
    r'utes":1.97,"asrSafetyMinutes":-1.24,"maghribSafetyMinutes":-0.62,"ishaSafetyMinutes":-0.78,"altitudes":{"sunri'
    r'se":-0.731,"sunset":-0.382,"asr":-0.53,"fajr":0.336,"isha":-0.423},"latitudes":{"sunrise":5.311,"sunset":5.362'
    r',"asr":5.258,"fajr":5.377,"isha":5.366}},{"lat":3.681,"lng":101.5198,"fajrSafetyMinutes":0.57,"sunriseSafetyMi'
    r'nutes":0.58,"dhuhrSafetyMinutes":3.34,"asrSafetyMinutes":-1.17,"maghribSafetyMinutes":2.31,"ishaSafetyMinutes"'
    r':1.14,"altitudes":{"sunrise":-0.38,"sunset":0.009,"asr":-0.799,"fajr":0.419,"isha":-0.276},"latitudes":{"sunri'
    r'se":3.84,"sunset":4.223,"asr":4.193,"fajr":4.193,"isha":4.193}},{"lat":4.5841,"lng":101.0829,"fajrSafetyMinute'
    r's":1.6,"sunriseSafetyMinutes":0.89,"dhuhrSafetyMinutes":3.04,"asrSafetyMinutes":-1.31,"maghribSafetyMinutes":0'
    r'.75,"ishaSafetyMinutes":0.63,"altitudes":{"sunrise":-0.698,"sunset":-0.301,"asr":-0.78,"fajr":0.093,"isha":-0.'
    r'326},"latitudes":{"sunrise":4.762,"sunset":4.543,"asr":4.543,"fajr":4.536,"isha":4.543}},{"lat":5.41667,"lng":'
    r'101.13333,"fajrSafetyMinutes":-0.15,"sunriseSafetyMinutes":-1.44,"dhuhrSafetyMinutes":2.61,"asrSafetyMinutes":'
    r'-1.65,"maghribSafetyMinutes":1.72,"ishaSafetyMinutes":2.13,"altitudes":{"sunrise":-0.084,"sunset":0.055,"asr":'
    r'-0.773,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":5.018,"sunset":4.94,"asr":5.208,"fajr":5.05,"isha":4.'
    r'9},"second":{"sunset":{"latitude":5.63,"minutes":-0.06,"keep":"later"},"fajr":{"latitude":5.5,"minutes":0,"kee'
    r'p":"later"},"isha":{"latitude":5.67,"minutes":0,"keep":"later"}}},{"lat":4.02219,"lng":101.02083,"fajrSafetyMi'
    r'nutes":1.37,"sunriseSafetyMinutes":1.03,"dhuhrSafetyMinutes":3.51,"asrSafetyMinutes":-0.95,"maghribSafetyMinut'
    r'es":1.6,"ishaSafetyMinutes":1.36,"altitudes":{"sunrise":-0.637,"sunset":-0.204,"asr":-0.799,"fajr":0.27,"isha"'
    r':-0.265},"latitudes":{"sunrise":3.8,"sunset":4.211,"asr":4.059,"fajr":4.211,"isha":4.238}},{"lat":4.85,"lng":1'
    r'00.73333,"fajrSafetyMinutes":1.55,"sunriseSafetyMinutes":-0.93,"dhuhrSafetyMinutes":3.01,"asrSafetyMinutes":-0'
    r'.8,"maghribSafetyMinutes":2.17,"ishaSafetyMinutes":1.51,"altitudes":{"sunrise":-0.11,"sunset":0.055,"asr":-0.6'
    r'52,"fajr":0.096,"isha":-0.097},"latitudes":{"sunrise":5.203,"sunset":5.073,"asr":5.045,"fajr":5.073,"isha":5.0'
    r'73}},{"lat":5.8402,"lng":118.1179,"fajrSafetyMinutes":0.01,"sunriseSafetyMinutes":-1.17,"dhuhrSafetyMinutes":2'
    r'.84,"asrSafetyMinutes":1.76,"maghribSafetyMinutes":3.91,"ishaSafetyMinutes":3.42,"altitudes":{"sunrise":0.464,'
    r'"sunset":0.509,"fajr":0.419,"isha":0.392},"latitudes":{"sunrise":5.529,"sunset":5.514,"asr":5.529,"fajr":5.537'
    r',"isha":5.529}},{"lat":5.8956,"lng":117.5557,"fajrSafetyMinutes":1.56,"sunriseSafetyMinutes":0.95,"dhuhrSafety'
    r'Minutes":4.53,"asrSafetyMinutes":3.57,"maghribSafetyMinutes":5.58,"ishaSafetyMinutes":5.17,"altitudes":{"sunri'
    r'se":0.36,"sunset":0.506,"asr":0.026,"fajr":0.453,"isha":0.407},"latitudes":{"sunrise":5.228,"sunset":5.228,"as'
    r'r":5.247,"fajr":5.247,"isha":5.247}},{"lat":5.02298,"lng":118.32897,"fajrSafetyMinutes":-1.15,"sunriseSafetyMi'
    r'nutes":-1.9,"dhuhrSafetyMinutes":1.68,"asrSafetyMinutes":0.62,"maghribSafetyMinutes":2.69,"ishaSafetyMinutes":'
    r'2.45,"altitudes":{"sunrise":0.36,"sunset":0.493,"fajr":0.419,"isha":0.438},"latitudes":{"sunrise":5.038,"sunse'
    r't":5.038,"asr":5.038,"fajr":5.049,"isha":5.049}},{"lat":4.24482,"lng":117.89115,"fajrSafetyMinutes":0.01,"sunr'
    r'iseSafetyMinutes":-0.44,"dhuhrSafetyMinutes":3.13,"asrSafetyMinutes":2.06,"maghribSafetyMinutes":3.89,"ishaSaf'
    r'etyMinutes":3.41,"altitudes":{"sunrise":0.36,"sunset":0.437,"fajr":0.489,"isha":0.321},"latitudes":{"sunrise":'
    r'4.438,"sunset":4.438,"asr":4.419,"fajr":4.453,"isha":4.438}},{"lat":6.88732,"lng":116.82364,"fajrSafetyMinutes'
    r'":-1.59,"sunriseSafetyMinutes":-2.97,"dhuhrSafetyMinutes":1.54,"asrSafetyMinutes":0.48,"maghribSafetyMinutes":'
    r'1.9,"ishaSafetyMinutes":1.2,"altitudes":{"sunrise":0.575,"sunset":0.34,"fajr":0.49,"isha":0.166},"latitudes":{'
    r'"sunrise":6.902,"sunset":6.902,"asr":6.902,"fajr":6.928,"isha":6.902}},{"lat":5.3378,"lng":116.1602,"fajrSafet'
    r'yMinutes":-1.86,"sunriseSafetyMinutes":-3.59,"dhuhrSafetyMinutes":1.57,"asrSafetyMinutes":0.49,"maghribSafetyM'
    r'inutes":1.94,"ishaSafetyMinutes":1.69,"altitudes":{"sunrise":0.73,"sunset":0.344,"fajr":0.56,"isha":0.277}},{"'
    r'lat":5.07903,"lng":115.54964,"fajrSafetyMinutes":-1.65,"sunriseSafetyMinutes":-2.3,"dhuhrSafetyMinutes":1.57,"'
    r'asrSafetyMinutes":0.51,"maghribSafetyMinutes":2.07,"ishaSafetyMinutes":2.22,"altitudes":{"sunrise":0.43,"sunse'
    r't":0.374,"fajr":0.511,"isha":0.403},"latitudes":{"sunrise":5.109,"sunset":5.102,"asr":5.124,"fajr":5.124,"isha'
    r'":5.124}},{"lat":3.15,"lng":101.53333,"fajrSafetyMinutes":-1.68,"sunriseSafetyMinutes":-3.76,"dhuhrSafetyMinut'
    r'es":2.16,"asrSafetyMinutes":0.08,"maghribSafetyMinutes":0.43,"ishaSafetyMinutes":0.82,"altitudes":{"sunrise":0'
    r'.43,"sunset":0.055,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":2.961,"sunset":2.71,"asr":2.59,"fajr":2.6'
    r'1,"isha":2.65},"second":{"sunset":{"latitude":3.65,"minutes":1,"keep":"later"},"asr":{"latitude":3.74,"minutes'
    r'":1,"keep":"later"},"fajr":{"latitude":3.78,"minutes":1,"keep":"later"},"isha":{"latitude":3.72,"minutes":1.03'
    r',"keep":"later"}}},{"lat":3.31667,"lng":101.4,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-2.53,"dhuhrSafetyM'
    r'inutes":3.96,"asrSafetyMinutes":2.89,"maghribSafetyMinutes":4.94,"ishaSafetyMinutes":4.62,"altitudes":{"sunris'
    r'e":0.405,"sunset":0.489,"fajr":0.453,"isha":0.411},"latitudes":{"sunrise":3.22,"sunset":3.843,"asr":3.843,"faj'
    r'r":3.843,"isha":3.843}},{"lat":3.13333,"lng":101.38333,"fajrSafetyMinutes":-0.88,"sunriseSafetyMinutes":-3.48,'
    r'"dhuhrSafetyMinutes":2.1,"asrSafetyMinutes":0.99,"maghribSafetyMinutes":1.38,"ishaSafetyMinutes":1.86,"altitud'
    r'es":{"sunrise":0.457,"sunset":0.055,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":2.824,"sunset":3.13,"asr'
    r'":2.96,"fajr":2.95,"isha":3.14},"second":{"sunset":{"latitude":3.34,"minutes":-0.06,"keep":"later"},"asr":{"la'
    r'titude":3.4,"minutes":-0.03,"keep":"later"},"fajr":{"latitude":3.55,"minutes":-0.09,"keep":"later"},"isha":{"l'
    r'atitude":3.93,"minutes":-1,"keep":"later"}}},{"lat":4.75477,"lng":115.01011,"fajrSafetyMinutes":-0.57,"sunrise'
    r'SafetyMinutes":-1.28,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":1.44,"maghribSafetyMinutes":2.68,"ishaSafety'
    r'Minutes":2.85,"altitudes":{"sunrise":0.36,"sunset":0.355,"asr":0.053,"fajr":0.419,"isha":0.396},"latitudes":{"'
    r'sunrise":4.796,"sunset":4.796,"asr":4.796,"fajr":4.826,"isha":4.796}},{"lat":4.39928,"lng":113.99163,"fajrSafe'
    r'tyMinutes":-0.16,"sunriseSafetyMinutes":-0.91,"dhuhrSafetyMinutes":2.68,"asrSafetyMinutes":1.6,"maghribSafetyM'
    r'inutes":3.58,"ishaSafetyMinutes":2.72,"altitudes":{"sunrise":0.36,"sunset":0.474,"fajr":0.419,"isha":0.266},"l'
    r'atitudes":{"sunrise":3.895,"sunset":3.895,"asr":3.88,"fajr":3.903,"isha":3.91}},{"lat":3.16667,"lng":113.03333'
    r',"fajrSafetyMinutes":-0.6,"sunriseSafetyMinutes":-1.33,"dhuhrSafetyMinutes":2.23,"asrSafetyMinutes":1.17,"magh'
    r'ribSafetyMinutes":3.09,"ishaSafetyMinutes":2.81,"altitudes":{"sunrise":0.36,"sunset":0.459,"fajr":0.419,"isha"'
    r':0.394},"latitudes":{"sunrise":2.897,"sunset":2.897,"asr":2.874,"fajr":2.908,"isha":2.919}},{"lat":2.3,"lng":1'
    r'11.81667,"fajrSafetyMinutes":-1.04,"sunriseSafetyMinutes":-1.84,"dhuhrSafetyMinutes":2.03,"asrSafetyMinutes":1'
    r'.16,"maghribSafetyMinutes":3,"ishaSafetyMinutes":2.42,"altitudes":{"sunrise":0.435,"sunset":0.485,"asr":0.044,'
    r'"fajr":0.485,"isha":0.347},"latitudes":{"sunrise":2.83,"sunset":2.845,"asr":2.845,"fajr":2.849,"isha":2.845}},'
    r'{"lat":2.11667,"lng":111.51667,"fajrSafetyMinutes":-0.43,"sunriseSafetyMinutes":-1.07,"dhuhrSafetyMinutes":2.7'
    r'8,"asrSafetyMinutes":1.71,"maghribSafetyMinutes":3.24,"ishaSafetyMinutes":3.31,"altitudes":{"sunrise":0.426,"s'
    r'unset":0.37,"fajr":0.507,"isha":0.381},"latitudes":{"sunrise":2.247,"sunset":2.247,"asr":2.232,"fajr":2.255,"i'
    r'sha":2.277}},{"lat":1.24722,"lng":111.45278,"fajrSafetyMinutes":-0.04,"sunriseSafetyMinutes":-1.46,"dhuhrSafet'
    r'yMinutes":2.91,"asrSafetyMinutes":2.37,"maghribSafetyMinutes":3.8,"ishaSafetyMinutes":3.67,"altitudes":{"sunri'
    r'se":0.556,"sunset":0.47,"asr":0.123,"fajr":0.451,"isha":0.434},"latitudes":{"sunrise":1.796,"sunset":1.796,"as'
    r'r":1.796,"fajr":1.804,"isha":1.811}},{"lat":1.16667,"lng":110.56667,"fajrSafetyMinutes":-0.94,"sunriseSafetyMi'
    r'nutes":-2.22,"dhuhrSafetyMinutes":1.91,"asrSafetyMinutes":0.83,"maghribSafetyMinutes":2.63,"ishaSafetyMinutes"'
    r':2.18,"altitudes":{"sunrise":0.494,"sunset":0.429,"fajr":0.419,"isha":0.321},"latitudes":{"sunrise":1.475,"sun'
    r'set":1.482,"asr":1.482,"fajr":1.482,"isha":1.482}},{"lat":5.3302,"lng":103.1408,"fajrSafetyMinutes":-0.58,"sun'
    r'riseSafetyMinutes":-1.64,"dhuhrSafetyMinutes":2.26,"asrSafetyMinutes":1.21,"maghribSafetyMinutes":2.39,"ishaSa'
    r'fetyMinutes":2.76,"altitudes":{"sunrise":0.437,"sunset":0.281,"fajr":0.423,"isha":0.374},"latitudes":{"sunrise'
    r'":5.268,"sunset":5.268,"asr":5.268,"fajr":5.283,"isha":5.279}},{"lat":5.7336,"lng":102.4897,"fajrSafetyMinutes'
    r'":-0.96,"sunriseSafetyMinutes":-1.71,"dhuhrSafetyMinutes":1.85,"asrSafetyMinutes":0.91,"maghribSafetyMinutes":'
    r'2.51,"ishaSafetyMinutes":2.33,"altitudes":{"sunrise":0.36,"sunset":0.41,"asr":0.026,"fajr":0.419,"isha":0.366}'
    r',"latitudes":{"sunrise":5.441,"sunset":5.441,"asr":5.441,"fajr":5.46,"isha":5.441}},{"lat":5.0829,"lng":103.08'
    r'57,"fajrSafetyMinutes":0.95,"sunriseSafetyMinutes":0.2,"dhuhrSafetyMinutes":3.78,"asrSafetyMinutes":3.02,"magh'
    r'ribSafetyMinutes":4.47,"ishaSafetyMinutes":4.56,"altitudes":{"sunrise":0.36,"sunset":0.421,"asr":0.068,"fajr":'
    r'0.419,"isha":0.441},"latitudes":{"sunrise":5.021,"sunset":5.021,"asr":5.021,"fajr":5.036,"isha":5.032}},{"lat"'
    r':4.25,"lng":103.41667,"fajrSafetyMinutes":0.61,"sunriseSafetyMinutes":-0.22,"dhuhrSafetyMinutes":3.76,"asrSafe'
    r'tyMinutes":2.69,"maghribSafetyMinutes":4.52,"ishaSafetyMinutes":4.3,"altitudes":{"sunrise":0.456,"sunset":0.43'
    r'6,"fajr":0.498,"isha":0.381},"latitudes":{"sunrise":4.516,"sunset":4.516,"asr":4.516,"fajr":4.539,"isha":4.524'
    r'}},{"lat":5.28028,"lng":115.2475,"fajrSafetyMinutes":-0.84,"sunriseSafetyMinutes":-2.73,"dhuhrSafetyMinutes":2'
    r',"asrSafetyMinutes":1.33,"maghribSafetyMinutes":2.79,"ishaSafetyMinutes":2.43,"altitudes":{"sunrise":0.439,"su'
    r'nset":0.444,"asr":0.094,"fajr":0.419,"isha":0.355},"latitudes":{"sunrise":5.31,"sunset":5.269,"asr":5.209}}],"'
    r'atTown":true}}]},"jordan":{"name":"Ministry of Awqaf, Islamic Affairs and Holy Places (Jordan)","country":"JO"'
    r',"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"sunriseSafetyMinutes":-2,"asrSafetyMinutes":1,"maghri'
    r'bSafetyMinutes":2,"ishaSafetyMinutes":1,"rounding":"safe","elevationCorrection":true,"roundings":{},"steps":[]'
    r'},"closest":{"fajrAngle":18,"ishaAngle":18,"sunriseSafetyMinutes":-1.61,"asrSafetyMinutes":1.02,"maghribSafety'
    r'Minutes":1.77,"ishaSafetyMinutes":-0.6,"rounding":"nearest","elevationCorrection":true,"sunAt":{"sunrise":{"fo'
    r'rmula":"brief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"fo'
    r'rmula":"brief"},"isha":{"formula":"brief"}},"dhuhrSafetyMinutes":0.4,"altitudes":{"asr":0.08,"fajr":-0.155,"is'
    r'ha":-0.205},"asrShadow":"noon","fajrSafetyMinutes":0.41,"roundings":{"sunset":"safe"},"steps":[],"towns":[{"la'
    r't":31.95,"lng":35.93,"sunriseSafetyMinutes":-0.28,"asrSafetyMinutes":0.31,"maghribSafetyMinutes":0.01,"ishaSaf'
    r'etyMinutes":0.39,"altitudes":{"sunrise":-0.281,"sunset":-0.36,"asr":-0.041},"fajrSafetyMinutes":-0.28,"latitud'
    r'es":{"sunrise":32.02,"sunset":32.013,"asr":32.02,"fajr":32.02,"isha":32.02}}],"atTown":true}}]},"karachi":{"na'
    r'me":"University of Islamic Sciences, Karachi","country":null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngl'
    r'e":18,"maghribMinutes":0,"roundings":{},"steps":[]}}]},"kazakhstan":{"name":"Spiritual Administration of Musli'
    r'ms of Kazakhstan","country":"KZ","highLatitude":"angle-based","versions":[{"cautious":{"fajrAngle":15,"ishaAng'
    r'le":15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-5,"dhuhrSafetyMinutes":5,"asrSafetyMin'
    r'utes":5,"maghribSafetyMinutes":5,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":'
    r'{},"steps":[{"kind":"angle_based","prayers":"both"}]},"closest":{"fajrAngle":15,"ishaAngle":15,"maghribMinutes'
    r'":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-3,"dhuhrSafetyMinutes":3,"asrSafetyMinutes":3,"maghribSafety'
    r'Minutes":3,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,"north":{"latitude":48,"minutes'
    r'":2},"sunAt":{"sunrise":{"local":6,"formula":"brief"},"sunset":{"local":18,"formula":"brief"},"dhuhr":{"local"'
    r':12,"formula":"brief"},"asr":{"local":13,"formula":"brief"},"fajr":{"local":5,"formula":"brief"},"isha":{"loca'
    r'l":18,"formula":"brief"}},"roundings":{"sunset":"safe"},"steps":[{"kind":"angle_based","prayers":"both"}]}}]},'
    r'"kemenag":{"name":"Kementerian Agama Republik Indonesia","country":"ID","versions":[{"cautious":{"fajrAngle":2'
    r'0,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":3,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":4,"as'
    r'rSafetyMinutes":3,"maghribSafetyMinutes":2,"ishaSafetyMinutes":3,"rounding":"safe","sunriseAltitude":-1,"round'
    r'ings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":2.54,"sun'
    r'riseSafetyMinutes":-2.46,"dhuhrSafetyMinutes":3.45,"asrSafetyMinutes":2.4,"maghribSafetyMinutes":2.34,"ishaSaf'
    r'etyMinutes":2.37,"rounding":"nearest","sunriseAltitude":-1,"sunAt":{"sunrise":{"utc":0},"sunset":{"utc":0},"dh'
    r'uhr":{"utc":0},"asr":{"utc":0},"fajr":{"utc":0},"isha":{"utc":0}},"roundings":{"sunset":"safe"},"steps":[]}}]}'
    r',"kuwait":{"name":"Ministry of Awqaf and Islamic Affairs (Kuwait)","country":"KW","versions":[{"cautious":{"fa'
    r'jrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"maghribSafety'
    r'Minutes":1,"ishaSafetyMinutes":1,"rounding":"safe","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaA'
    r'ngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":-0.9,"sunriseSafetyMinutes":-0.55,"maghribSafetyMinutes":-1.'
    r'05,"ishaSafetyMinutes":-0.1,"rounding":"nearest","year":2007,"sunAt":{"sunrise":{"utc":0},"sunset":{"utc":0},"'
    r'dhuhr":{"utc":0},"asr":{"utc":0},"fajr":{"utc":0},"isha":{"utc":0}},"altitudes":{"sunrise":0.07,"sunset":-0.16'
    r',"asr":-0.23,"fajr":0.16},"dhuhrSafetyMinutes":-0.06,"asrSafetyMinutes":-1.35,"roundings":{"sunset":"safe"},"s'
    r'teps":[]}}]},"libya-awqaf":{"name":"General Authority of Awqaf and Islamic Affairs (Libya)","country":"LY","ve'
    r'rsions":[{"cautious":{"fajrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":-2,"sunriseSafety'
    r'Minutes":-2,"dhuhrSafetyMinutes":4,"maghribSafetyMinutes":5,"ishaSafetyMinutes":5,"rounding":"nearest","roundi'
    r'ngs":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":-3.24,"s'
    r'unriseSafetyMinutes":0.89,"dhuhrSafetyMinutes":3.06,"maghribSafetyMinutes":6.01,"ishaSafetyMinutes":3.1,"round'
    r'ing":"nearest","year":1998,"sunAt":{"sunrise":{"local":6},"sunset":{"local":18},"dhuhr":{"local":12},"asr":{"l'
    r'ocal":13},"fajr":{"local":5},"isha":{"local":18}},"altitudes":{"sunrise":-0.335,"sunset":0.555,"asr":-0.16,"fa'
    r'jr":0.185,"isha":-0.07},"asrSafetyMinutes":-1.81,"roundings":{},"steps":[]}}]},"mjc":{"name":"Muslim Judicial '
    r'Council (Cape Town)","country":"ZA","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,'
    r'"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMinut'
    r'es":0,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":false,"sunPosi'
    r'tion":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSa'
    r'fetyMinutes":0.02,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0.04,"asrSafetyMinutes":-0.49,"maghribSafetyMi'
    r'nutes":-0.04,"ishaSafetyMinutes":-0.12,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":fal'
    r'se,"sunPosition":"instant","roundings":{},"steps":[]}}]},"moonsighting-committee":{"name":"Moonsighting Commit'
    r'tee Worldwide","country":null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"dhuhr'
    r'SafetyMinutes":5,"maghribSafetyMinutes":3,"rounding":"safe","seasonalRule":"moonsighting_committee","shafaq":"'
    r'general","sunriseAltitude":-0.833,"elevationCorrection":false,"roundings":{},"steps":[]},"closest":{"fajrAngle'
    r'":18,"ishaAngle":18,"maghribMinutes":0,"dhuhrSafetyMinutes":4.98,"maghribSafetyMinutes":3,"rounding":"nearest"'
    r',"seasonalRule":"moonsighting_committee","shafaq":"general","sunriseAltitude":-0.833,"elevationCorrection":fal'
    r'se,"sunAt":{"sunrise":{"local":6,"formula":"brief"},"sunset":{"local":18,"formula":"brief"},"dhuhr":{"local":1'
    r'2,"formula":"brief"},"asr":{"local":13,"formula":"brief"},"fajr":{"local":5,"formula":"brief"},"isha":{"local"'
    r':18,"formula":"brief"}},"sunriseSafetyMinutes":0,"asrSafetyMinutes":0,"fajrSafetyMinutes":0,"ishaSafetyMinutes'
    r'":0,"roundings":{"sunset":"safe"},"steps":[]}}]},"morocco":{"name":"Ministry of Habous and Islamic Affairs (Mo'
    r'rocco)","country":"MA","versions":[{"cautious":{"fajrAngle":19,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMi'
    r'nutes":0,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":6,"asrSafetyMinutes":1,"maghribSafetyMinutes":3,"ishaS'
    r'afetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":true,"roundings":{},"steps'
    r'":[]},"closest":{"fajrAngle":19,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":-0.24,"sunriseSafetyMinu'
    r'tes":0.19,"dhuhrSafetyMinutes":5.1,"asrSafetyMinutes":-0.03,"maghribSafetyMinutes":-0.46,"ishaSafetyMinutes":0'
    r'.08,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":true,"sunAt":{"sunrise":{"formula":"br'
    r'ief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"formula":"br'
    r'ief"},"isha":{"formula":"brief"}},"altitudes":{"sunrise":-0.375,"sunset":-0.6,"asr":-0.035,"fajr":-0.03},"roun'
    r'dings":{},"steps":[],"towns":[{"lat":34.01325,"lng":-6.83255,"fajrSafetyMinutes":-0.22,"sunriseSafetyMinutes":'
    r'-0.96,"dhuhrSafetyMinutes":5.08,"asrSafetyMinutes":-0.11,"maghribSafetyMinutes":1.91,"ishaSafetyMinutes":-0.03'
    r',"altitudes":{"sunrise":-0.151,"sunset":-0.175,"asr":-0.045,"fajr":-0.034,"isha":-0.019}},{"lat":31.63416,"lng'
    r'":-7.99994,"fajrSafetyMinutes":-0.34,"sunriseSafetyMinutes":0.01,"dhuhrSafetyMinutes":5.14,"asrSafetyMinutes":'
    r'-0.08,"maghribSafetyMinutes":1.88,"ishaSafetyMinutes":0.14,"altitudes":{"sunrise":-0.27,"sunset":-0.083,"asr":'
    r'-0.045}},{"lat":23.68477,"lng":-15.95798,"fajrSafetyMinutes":-0.37,"sunriseSafetyMinutes":-1.29,"asrSafetyMinu'
    r'tes":-0.09,"maghribSafetyMinutes":1.27,"ishaSafetyMinutes":0.09,"altitudes":{"sunrise":0.396,"sunset":0.136,"a'
    r'sr":-0.045}},{"lat":27.1418,"lng":-13.18797,"fajrSafetyMinutes":-0.32,"sunriseSafetyMinutes":-0.08,"dhuhrSafet'
    r'yMinutes":5.18,"asrSafetyMinutes":-0.43,"maghribSafetyMinutes":2.26,"ishaSafetyMinutes":0.18,"altitudes":{"sun'
    r'rise":0.229,"sunset":0.406,"asr":-0.115}},{"lat":35.76727,"lng":-5.79975,"fajrSafetyMinutes":-0.42,"sunriseSaf'
    r'etyMinutes":-0.2,"dhuhrSafetyMinutes":5.06,"asrSafetyMinutes":-0.12,"maghribSafetyMinutes":1.89,"ishaSafetyMin'
    r'utes":0.06,"altitudes":{"sunset":0.136,"asr":-0.045}}],"atTown":true}}]},"muftiyat-kg":{"name":"Spiritual Admi'
    r'nistration of Muslims of Kyrgyzstan (Muftiyat)","country":"KG","versions":[{"cautious":{"fajrAngle":18,"ishaAn'
    r'gle":16,"maghribMinutes":7,"sunriseSafetyMinutes":-1,"asrSafetyMinutes":2,"rounding":"nearest","sunriseAltitud'
    r'e":-0.833,"roundings":{},"steps":[]}}]},"muhammadiyah":{"name":"Muhammadiyah","country":"ID","versions":[{"unt'
    r'il":"2021-03-24","cautious":{"fajrAngle":20,"ishaAngle":18,"roundings":{},"steps":[]}},{"from":"2021-03-24","c'
    r'autious":{"fajrAngle":18,"ishaAngle":18,"roundings":{},"steps":[]}}]},"muis":{"name":"Majlis Ugama Islam Singa'
    r'pura (MUIS)","country":"SG","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"fajrSafetyMinutes":1,"dhuh'
    r'rSafetyMinutes":2,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding":"safe","round'
    r'ings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngle":18,"fajrSafetyMinutes":1.17,"dhuhrSafetyMinutes":1.'
    r'7,"asrSafetyMinutes":0.64,"maghribSafetyMinutes":0.65,"ishaSafetyMinutes":0.64,"rounding":"nearest","maghribRa'
    r'madanMinutes":1,"sunAt":{"sunrise":{"utc":30,"formula":"brief"},"sunset":{"utc":30,"formula":"brief"},"dhuhr":'
    r'{"utc":30,"formula":"brief"},"asr":{"utc":30,"formula":"brief"},"fajr":{"utc":30,"formula":"brief"},"isha":{"u'
    r'tc":30,"formula":"brief"}},"altitudes":{"sunrise":0.055,"fajr":-0.135},"sunriseSafetyMinutes":0.43,"roundings"'
    r':{"sunset":"safe"},"steps":[],"towns":[{"lat":1.28967,"lng":103.85007,"fajrSafetyMinutes":0.63,"maghribSafetyM'
    r'inutes":0.63,"altitudes":{"sunrise":-0.041},"sunriseSafetyMinutes":0.8,"latitudes":{"sunrise":1.264,"sunset":1'
    r'.264,"asr":1.279,"fajr":1.264,"isha":1.275}}],"atTown":true}}]},"mwl":{"name":"Muslim World League","country":'
    r'null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"roundings":{},"steps":[]}}]},"'
    r'oman-mara":{"name":"Ministry of Endowments and Religious Affairs (Oman)","country":"OM","versions":[{"cautious'
    r'":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":1,"dhuhrSafetyMinutes":6,"asrSafetyMin'
    r'utes":6,"maghribSafetyMinutes":6,"ishaSafetyMinutes":1,"rounding":"nearest","roundings":{},"steps":[]},"closes'
    r't":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":0.43,"dhuhrSafetyMinutes":5.41,"asrSa'
    r'fetyMinutes":5.39,"maghribSafetyMinutes":5.4,"ishaSafetyMinutes":0.4,"rounding":"nearest","sunAt":{"sunrise":{'
    r'"utc":0,"formula":"brief"},"sunset":{"utc":0,"formula":"brief"},"dhuhr":{"utc":0,"formula":"brief"},"asr":{"ut'
    r'c":0,"formula":"brief"},"fajr":{"utc":0,"formula":"brief"},"isha":{"utc":0,"formula":"brief"}},"sunriseSafetyM'
    r'inutes":0.41,"roundings":{},"steps":[]}}]},"qatar":{"name":"Qatar Calendar House","country":"QA","versions":[{'
    r'"cautious":{"fajrAngle":18,"ishaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":-1,"sunriseSafetyMinutes":0'
    r',"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSafetyMinutes":2,"ishaSafetyMinutes":2,"rounding":"safe",'
    r'"sunPosition":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaMinutes":90,"maghribMinutes"'
    r':0,"fajrSafetyMinutes":-1.14,"sunriseSafetyMinutes":-0.08,"dhuhrSafetyMinutes":0.96,"asrSafetyMinutes":0.24,"m'
    r'aghribSafetyMinutes":5.46,"ishaSafetyMinutes":5.46,"rounding":"nearest","sunPosition":"instant","altitudes":{"'
    r'sunset":0.725,"asr":-0.145},"roundings":{"sunset":"safe"},"steps":[]}}]},"qmi-azerbaijan":{"name":"Caucasus Mu'
    r'slims Board (Azerbaijan)","country":"AZ","versions":[{"cautious":{"fajrAngle":16,"ishaAngle":15,"maghribAngle"'
    r':3.5,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSafet'
    r'yMinutes":1,"ishaSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"cl'
    r'osest":{"fajrAngle":16,"ishaAngle":15,"maghribAngle":3.5,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.55,'
    r'"dhuhrSafetyMinutes":0.12,"asrSafetyMinutes":0.92,"maghribSafetyMinutes":-1.54,"ishaSafetyMinutes":-0.74,"roun'
    r'ding":"nearest","sunriseAltitude":-0.833,"year":1956,"sunAt":{"sunrise":{"utc":21,"formula":"brief"},"maghrib"'
    r':{"utc":30},"dhuhr":{"utc":21},"asr":{"utc":30},"fajr":{"utc":21,"formula":"brief"},"isha":{"utc":30}},"altitu'
    r'des":{"sunrise":-0.09,"maghrib":-0.285,"asr":0.14,"fajr":-0.015,"isha":-0.135},"roundings":{},"steps":[],"town'
    r's":[{"lat":40.37767,"lng":49.89201,"fajrSafetyMinutes":0.01,"sunriseSafetyMinutes":0.32,"asrSafetyMinutes":-0.'
    r'26,"maghribSafetyMinutes":-0.11,"ishaSafetyMinutes":-0.37,"altitudes":{"sunrise":-0.045,"maghrib":-0.028,"asr"'
    r':-0.062,"fajr":-0.015,"isha":-0.066},"latitudes":{"sunrise":40.356,"maghrib":40.445,"asr":40.489,"fajr":40.374'
    r',"isha":40.408}}],"atTown":true}}]},"tatarstan":{"name":"Spiritual Administration of Muslims of the Republic o'
    r'f Tatarstan","country":"RU","highLatitude":"tatarstan","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":15,'
    r'"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":2'
    r',"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"i'
    r'nstant","roundings":{},"steps":[{"kind":"fixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"},{"'
    r'kind":"fixed_minutes","anchor":"sunset","minutes":90,"triggerAngle":18,"prayers":"isha"}]},"closest":{"fajrAng'
    r'le":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":-0.58,"sunriseSafetyMinutes":0.39,"dhuhrSafetyMin'
    r'utes":0.5,"asrSafetyMinutes":0.14,"maghribSafetyMinutes":0.51,"ishaSafetyMinutes":0.49,"rounding":"nearest","s'
    r'unriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exa'
    r'ct"},"dhuhr":{"formula":"exact"},"asr":{"formula":"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact'
    r'"}},"altitudes":{"sunset":-0.01,"asr":-0.09,"fajr":0.01},"asrShadow":"noon","roundings":{},"steps":[{"kind":"f'
    r'ixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"},{"kind":"fixed_minutes","anchor":"sunset","m'
    r'inutes":90,"triggerAngle":17.9,"prayers":"isha"}],"towns":[{"lat":55.78874,"lng":49.12214,"sunriseSafetyMinute'
    r's":0.43,"dhuhrSafetyMinutes":0.48,"asrSafetyMinutes":0.2,"maghribSafetyMinutes":0.42,"ishaSafetyMinutes":0.43,'
    r'"altitudes":{"sunrise":-0.011,"sunset":-0.026,"asr":-0.081,"fajr":0.011,"isha":-0.007},"latitudes":{"sunrise":'
    r'55.778,"sunset":55.778,"asr":55.778,"fajr":55.786,"isha":55.778}},{"lat":54.85821,"lng":53.08006,"fajrSafetyMi'
    r'nutes":-0.49,"sunriseSafetyMinutes":0.51,"ishaSafetyMinutes":0.51,"altitudes":{"sunrise":-0.011,"sunset":-0.01'
    r'1,"isha":0.004},"latitudes":{"sunset":54.854,"fajr":54.862,"isha":54.869}},{"lat":54.5378,"lng":52.7985,"fajrS'
    r'afetyMinutes":-0.43,"sunriseSafetyMinutes":0.56,"dhuhrSafetyMinutes":0.51,"maghribSafetyMinutes":0.45,"ishaSaf'
    r'etyMinutes":0.44,"altitudes":{"sunrise":-0.011,"sunset":-0.011,"fajr":-0.007,"isha":-0.007},"latitudes":{"sunr'
    r'ise":54.534,"sunset":54.53,"fajr":54.534,"isha":54.534}},{"lat":55.72792,"lng":53.1022,"fajrSafetyMinutes":-0.'
    r'57,"sunriseSafetyMinutes":0.43,"dhuhrSafetyMinutes":0.47,"ishaSafetyMinutes":0.51,"altitudes":{"sunrise":-0.01'
    r'1,"sunset":-0.011,"fajr":0.008,"isha":0.008},"latitudes":{"sunrise":55.721,"sunset":55.721,"fajr":55.729,"isha'
    r'":55.725}}],"atTown":true}}]},"tunisia":{"name":"Institut National de la M\u00e9t\u00e9orologie (Tunisia)","country":"TN'
    r'","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"dhuhrSafetyMinutes":8,"asrSafetyMinutes":1,"maghribS'
    r'afetyMinutes":5,"ishaSafetyMinutes":4,"rounding":"nearest","roundings":{},"steps":[]},"closest":{"fajrAngle":1'
    r'8,"ishaAngle":18,"dhuhrSafetyMinutes":7,"asrSafetyMinutes":0,"maghribSafetyMinutes":2.53,"ishaSafetyMinutes":0'
    r'.21,"rounding":"nearest","altitudes":{"sunset":-0.07,"fajr":-0.115,"isha":-0.13},"sunAt":{"dhuhr":{"utc":0},"a'
    r'sr":{"utc":0}},"fajrSafetyMinutes":-0.29,"roundings":{},"steps":[],"towns":[{"lat":36.8,"lng":10.183,"maghribS'
    r'afetyMinutes":1.61,"ishaSafetyMinutes":-0.01,"altitudes":{"sunset":-0.164,"fajr":-0.097,"isha":-0.1},"fajrSafe'
    r'tyMinutes":0.03,"latitudes":{"sunset":36.796}},{"lat":33.924,"lng":8.131,"maghribSafetyMinutes":1.88,"ishaSafe'
    r'tyMinutes":0.03,"altitudes":{"sunset":-0.235,"fajr":-0.245,"isha":-0.211},"fajrSafetyMinutes":0.17},{"lat":37.'
    r'276,"lng":9.873,"maghribSafetyMinutes":2.02,"ishaSafetyMinutes":0.01,"altitudes":{"sunset":-0.164,"fajr":-0.15'
    r'6,"isha":-0.166},"fajrSafetyMinutes":-0.05},{"lat":32.933,"lng":10.45,"dhuhrSafetyMinutes":7.01,"maghribSafety'
    r'Minutes":1.94,"ishaSafetyMinutes":0.06,"altitudes":{"sunset":-0.505,"fajr":-0.482,"isha":-0.485},"fajrSafetyMi'
    r'nutes":-0.06,"latitudes":{"fajr":32.941}}],"atTown":true}}]},"umm-al-qura":{"name":"Umm al-Qura (Saudi Arabia)'
    r'","country":"SA","versions":[{"until":"2008-12-29","cautious":{"fajrAngle":19,"roundings":{},"steps":[]},"clos'
    r'est":{"fajrAngle":19,"rounding":"nearest","roundings":{},"steps":[]}},{"from":"2008-12-29","cautious":{"fajrAn'
    r'gle":18.5,"ishaMinutes":90,"ishaRamadanMinutes":120,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMin'
    r'utes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding"'
    r':"safe","sunriseAltitude":-0.833,"sunPosition":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":18.'
    r'5,"ishaMinutes":90,"ishaRamadanMinutes":120,"maghribMinutes":0,"fajrSafetyMinutes":0.79,"sunriseSafetyMinutes"'
    r':-0.55,"dhuhrSafetyMinutes":0.51,"asrSafetyMinutes":0.97,"maghribSafetyMinutes":0.51,"ishaSafetyMinutes":0.51,'
    r'"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact"},"'
    r'sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"utc":21,"formula":"exact"},"fajr":{"utc":21,"f'
    r'ormula":"exact"},"isha":{"formula":"exact"}},"altitudes":{"sunrise":0.015,"asr":0.09,"fajr":-0.05},"roundings"'
    r':{"sunset":"safe"},"steps":[],"towns":[{"lat":21.4225,"lng":39.8262,"fajrSafetyMinutes":2.72,"sunriseSafetyMin'
    r'utes":-0.47,"asrSafetyMinutes":1.55,"maghribSafetyMinutes":0.65,"ishaSafetyMinutes":0.65,"altitudes":{"sunset"'
    r':0.03,"asr":0.215,"fajr":-0.492},"latitudes":{"fajr":21.322}},{"lat":24.7136,"lng":46.6753,"fajrSafetyMinutes"'
    r':3.2,"sunriseSafetyMinutes":-0.48,"asrSafetyMinutes":2.34,"altitudes":{"asr":0.36,"fajr":-0.589},"latitudes":{'
    r'"sunrise":24.71,"sunset":24.71,"asr":24.621,"fajr":24.572}},{"lat":28.3835,"lng":36.5662,"fajrSafetyMinutes":2'
    r'.48,"sunriseSafetyMinutes":-0.61,"dhuhrSafetyMinutes":0.5,"asrSafetyMinutes":2.44,"maghribSafetyMinutes":0.52,'
    r'"ishaSafetyMinutes":0.52,"altitudes":{"sunrise":0.026,"asr":0.364,"fajr":-0.418},"latitudes":{"asr":28.254,"fa'
    r'jr":28.269}},{"lat":30.9753,"lng":41.0381,"fajrSafetyMinutes":2.63,"sunriseSafetyMinutes":-0.47,"asrSafetyMinu'
    r'tes":2.26,"altitudes":{"asr":0.32,"fajr":-0.444},"latitudes":{"asr":30.845,"fajr":30.835}},{"lat":16.8892,"lng'
    r'":42.5511,"fajrSafetyMinutes":3.44,"sunriseSafetyMinutes":-0.48,"dhuhrSafetyMinutes":0.49,"asrSafetyMinutes":1'
    r'.28,"altitudes":{"asr":0.173,"fajr":-0.671},"latitudes":{"asr":16.938,"fajr":16.774}}],"atTown":true}}]},"uoif'
    r'":{"name":"UOIF (Musulmans de France)","country":"FR","versions":[{"cautious":{"fajrAngle":12,"ishaAngle":12,"'
    r'maghribMinutes":0,"fajrSafetyMinutes":-5,"dhuhrSafetyMinutes":5,"maghribSafetyMinutes":5,"roundings":{},"steps'
    r'":[]}}]},"uzbekistan":{"name":"Muslims Board of Uzbekistan","country":"UZ","versions":[{"until":"2025-06-26","'
    r'cautious":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-'
    r'1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":0,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"neare'
    r'st","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribM'
    r'inutes":0,"fajrSafetyMinutes":0.54,"sunriseSafetyMinutes":0.44,"dhuhrSafetyMinutes":4.92,"asrSafetyMinutes":-0'
    r'.05,"maghribSafetyMinutes":2.39,"ishaSafetyMinutes":-0.56,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt'
    r'":{"sunrise":{"local":6},"sunset":{"local":18},"dhuhr":{"local":12},"asr":{"local":13},"fajr":{"local":5},"ish'
    r'a":{"local":18}},"altitudes":{"sunrise":-0.11,"sunset":-0.09,"asr":0.02,"fajr":0.04},"roundings":{},"steps":[]'
    r'}},{"from":"2025-06-26","cautious":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":1'
    r',"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":0,"maghribSafetyMinutes":4,"ishaSafetyMin'
    r'utes":0,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":15.6,"'
    r'ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":0.31,"sunriseSafetyMinutes":0.73,"dhuhrSafetyMinutes":4'
    r'.9,"asrSafetyMinutes":-0.17,"maghribSafetyMinutes":3.79,"ishaSafetyMinutes":-0.43,"rounding":"nearest","sunris'
    r'eAltitude":-0.833,"sunAt":{"sunrise":{"local":6},"sunset":{"local":18},"dhuhr":{"local":12},"asr":{"local":13}'
    r',"fajr":{"local":5},"isha":{"local":18}},"altitudes":{"sunrise":-0.14,"fajr":0.075,"isha":0.03},"roundings":{}'
    r',"steps":[]}}]},"wifaq-ul-ulama":{"name":"Wifaq ul Ulama","country":"GB","highLatitude":"wifaq-ul-ulama","vers'
    r'ions":[{"cautious":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinut'
    r'es":0,"dhuhrSafetyMinutes":4,"asrSafetyMinutes":1,"maghribSafetyMinutes":5,"ishaSafetyMinutes":0,"rounding":"s'
    r'afe","sunriseAltitude":-0.833,"roundings":{},"steps":[{"kind":"night_fraction","fraction":0.14285714285714285,'
    r'"prayers":"isha"},{"kind":"night_fraction","fraction":0.496,"prayers":"fajr"}]},"closest":{"fajrAngle":18,"ish'
    r'aAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":-0.07,"sunriseSafetyMinutes":-0.1,"dhuhrSafetyMinutes":3.9,"'
    r'asrSafetyMinutes":-0.06,"maghribSafetyMinutes":4.9,"ishaSafetyMinutes":-0.09,"rounding":"nearest","sunriseAlti'
    r'tude":-0.833,"sunAt":{"sunrise":{"formula":"brief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"'
    r'asr":{"utc":24,"formula":"exact"},"fajr":{"formula":"brief"},"isha":{"formula":"brief"}},"roundings":{"sunset"'
    r':"safe"},"steps":[{"kind":"night_fraction","fraction":0.14285714285714285,"night":"coming","prayers":"isha"},{'
    r'"kind":"night_fraction","fraction":0.5,"prayers":"fajr"}],"towns":[{"lat":51.50853,"lng":-0.12574,"asrSafetyMi'
    r'nutes":0.7,"ishaSafetyMinutes":-0.1,"altitudes":{"asr":0.105,"isha":0.011},"latitudes":{"asr":51.442,"isha":51'
    r'.468}}],"atTown":true}}]},"yemen-awqaf":{"name":"General Authority for Awqaf and Guidance (Yemen)","country":"'
    r'YE","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"dhuhrSafetyMinutes":10,"maghrib'
    r'SafetyMinutes":10,"rounding":"nearest","roundings":{},"steps":[]}}]}},"highLatitudeRules":{"angle-based":[{"ki'
    r'nd":"angle_based","prayers":"both"}],"one-seventh":[{"kind":"night_fraction","fraction":0.14285714285714285,"p'
    r'rayers":"both"}],"middle-of-night":[{"kind":"night_fraction","fraction":0.5,"prayers":"both"}],"one-seventh-is'
    r'ha-summer":[{"kind":"night_fraction","fraction":0.14285714285714285,"prayers":"isha","appliesFrom":"05-15","ap'
    r'pliesUntil":"07-31"}],"tatarstan":[{"kind":"fixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"}'
    r',{"kind":"fixed_minutes","anchor":"sunset","minutes":90,"triggerAngle":18,"prayers":"isha"}],"wifaq-ul-ulama":'
    r'[{"kind":"night_fraction","fraction":0.14285714285714285,"prayers":"isha"},{"kind":"night_fraction","fraction"'
    r':0.496,"prayers":"fajr"}],"nearest-latitude":[{"kind":"nearest_latitude","latitude":45,"prayers":"both"}]},"ra'
    r'madan":[[-31590,30],[-31235,29],[-30881,30],[-30526,29],[-30172,30],[-29818,30],[-29464,30],[-29109,29],[-2875'
    r'5,30],[-28400,29],[-28046,30],[-27691,29],[-27337,30],[-26983,30],[-26629,30],[-26274,29],[-25920,30],[-25565,'
    r'29],[-25211,30],[-24857,30],[-24503,30],[-24149,30],[-23794,29],[-23440,30],[-23085,29],[-22730,29],[-22376,29'
    r'],[-22022,30],[-21668,30],[-21314,30],[-20959,29],[-20604,29],[-20250,30],[-19895,29],[-19541,30],[-19187,30],'
    r'[-18833,30],[-18478,29],[-18124,30],[-17769,30],[-17414,29],[-17060,29],[-16706,29],[-16352,29],[-15998,30],[-'
    r'15643,29],[-15288,29],[-14934,30],[-14580,30],[-14226,30],[-13872,30],[-13517,29],[-13162,29],[-12808,29],[-12'
    r'453,29],[-12099,29],[-11745,29],[-11391,29],[-11037,30],[-10682,29],[-10327,29],[-9973,29],[-9619,30],[-9265,3'
    r'0],[-8911,30],[-8556,29],[-8202,30],[-7847,29],[-7493,30],[-7138,29],[-6784,29],[-6430,30],[-6076,30],[-5721,2'
    r'9],[-5366,29],[-5012,30],[-4657,29],[-4303,29],[-3949,29],[-3595,30],[-3240,29],[-2886,30],[-2531,29],[-2177,3'
    r'0],[-1823,30],[-1469,30],[-1114,29],[-760,30],[-405,29],[-50,29],[304,29],[658,30],[1012,30],[1366,30],[1721,2'
    r'9],[2075,30],[2430,29],[2785,29],[3139,29],[3493,29],[3847,29],[4201,29],[4556,29],[4910,30],[5265,29],[5619,3'
    r'0],[5973,30],[6327,30],[6682,29],[7036,30],[7391,29],[7746,29],[8100,30],[8454,30],[8808,30],[9162,30],[9517,2'
    r'9],[9871,30],[10226,29],[10580,30],[10934,30],[11288,30],[11642,30],[11997,29],[12351,30],[12706,30],[13060,30'
    r'],[13415,29],[13769,30],[14123,30],[14478,29],[14832,30],[15187,29],[15541,30],[15895,30],[16249,30],[16604,29'
    r'],[16958,30],[17313,29],[17667,30],[18022,29],[18376,30],[18730,30],[19084,30],[19439,29],[19793,30],[20148,29'
    r'],[20502,30],[20857,29],[21211,29],[21565,29],[21919,30],[22274,29],[22629,29],[22983,30],[23337,30],[23691,30'
    r'],[24045,30],[24400,29],[24754,30],[25109,29],[25463,30],[25818,29],[26172,30],[26526,30],[26880,30],[27235,29'
    r'],[27590,29],[27944,30],[28299,29],[28653,30],[29007,30],[29361,30],[29716,29],[30070,30],[30425,29],[30779,30'
    r'],[31134,29],[31488,29],[31842,29],[32196,30],[32551,29],[32906,29],[33260,30],[33614,30],[33968,30],[34322,30'
    r'],[34677,29],[35031,30],[35386,29],[35741,29],[36095,29],[36449,29],[36803,29],[37157,29],[37512,29],[37866,30'
    r'],[38221,29],[38575,30],[38929,30],[39283,30],[39637,30],[39992,29],[40347,29],[40701,30],[41056,29],[41410,30'
    r'],[41764,30],[42118,30],[42473,29],[42828,29],[43182,30],[43537,29],[43891,29],[44245,29],[44599,30],[44953,30'
    r'],[45308,29],[45663,29],[46017,30],[46371,30],[46725,30],[47080,29],[47434,29],[47789,29],[48143,30],[48498,29'
    r'],[48852,30],[49206,30],[49560,30],[49915,29],[50269,30],[50624,29],[50978,30],[51333,29],[51687,29],[52041,29'
    r'],[52395,29],[52750,29],[53104,30],[53459,29],[53813,30],[54167,30],[54521,30],[54876,29],[55230,30],[55585,29'
    r'],[55939,30],[56294,29],[56648,30],[57002,30],[57356,30],[57710,30],[58065,30],[58420,29],[58774,30],[59128,30'
    r'],[59482,30],[59836,30],[60191,30],[60546,29],[60901,29],[61255,30],[61609,30],[61963,30],[62317,30],[62672,29'
    r'],[63027,29],[63381,30],[63736,29],[64090,30],[64444,30],[64798,30],[65152,30],[65507,29],[65862,29],[66216,30'
    r'],[66570,30],[66924,30],[67279,29],[67633,29],[67987,30],[68342,30],[68697,29],[69051,30],[69405,30],[69759,30'
    r'],[70113,30],[70468,29],[70822,30],[71177,29],[71531,30],[71885,30],[72239,30],[72593,30],[72948,29],[73303,29'
    r'],[73657,30],[74012,29],[74366,30],[74720,30]]}'
)
# END DATA

_RULES = json.loads(_DATA)
VERSION: str = _RULES['version']


if __name__ == '__main__':
    import sys

    if len(sys.argv) not in (5, 6):
        sys.exit('usage: python3 prayer_times.py LAT LNG TIME_ZONE METHOD [YYYY-MM-DD]\nmethods: ' + ', '.join(methods()))
    try:
        result = prayer_times(lat=float(sys.argv[1]), lng=float(sys.argv[2]), time_zone=sys.argv[3], method=sys.argv[4],
                              date=sys.argv[5] if len(sys.argv) > 5 else None)
    except ValueError as e:
        sys.exit(f'error: {e}')
    print(result.date)
    for name in ('fajr', 'sunrise', 'dhuhr', 'asr', 'maghrib', 'isha'):
        value = getattr(result, name)
        print(f"{name.capitalize():8} {value.strftime('%H:%M') if value else '-'}")
