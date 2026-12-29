"""Islamic prayer times 0.1.1 in one file. Python 3.9 or later, no dependencies.

Copy this file into your project:

    from prayer_times import prayer_times, prayer_at, night_parts, day_parts, qibla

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
from math import acos, asin, atan, atan2, ceil, cos, floor, hypot, inf, nan, pi, sin, sqrt, tan
from typing import Any, Callable, Dict, FrozenSet, List, Optional, Tuple, Union

__all__ = ['prayer_times', 'prayer_at', 'night_parts', 'day_parts', 'qibla', 'methods', 'PrayerTimes', 'PrayerNow', 'NightParts', 'DayParts', 'VERSION']

PRAYERS = ('fajr', 'dhuhr', 'asr', 'maghrib', 'isha')
_D2R = pi / 180
_SETTLED = 1e-6  # hours between two steps of the solver that count as the same time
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
    """The night from sunset to the next Fajr: the end of its first third and its middle, rounded down; the beginning of its
    last third and of its last sixth, rounded up."""

    midnight: Optional[datetime]
    last_third: Optional[datetime]
    first_third: Optional[datetime]
    last_sixth: Optional[datetime]


@dataclass(frozen=True)
class DayParts:
    """The day from Fajr to sunset: `quarter` is when a quarter of it has passed, rounded up; `middle` is halfway, rounded down."""

    quarter: Optional[datetime]
    middle: Optional[datetime]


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
    isha_room: Optional[float] = None,
) -> PrayerTimes:
    """Prayer times of one place on one local date.

    time_zone      IANA name ('Asia/Riyadh'), an offset ('+03:00') or a tzinfo. On Windows, names need `pip install tzdata`.
    method         a method id (see `methods()`), or your own parameters: {'fajr_angle': 18, 'isha_angle': 17}
    date           the place's local date 'YYYY-MM-DD', a date, or an aware datetime; default now
    asr            'standard' or 'hanafi'; the method never decides this for you
    high_latitude  'none', 'one-seventh', 'one-seventh-isha-summer', 'middle-of-night', 'angle-based',
                   'nearest-latitude', 'nearest-latitude-minutes', 'tatarstan', 'wifaq-ul-ulama'; default: the method's own rule if it has one,
                   else 'none'
    match          'cautious': never before the authority's published time; 'closest': nearest to it
    elevation      metres; used only by methods that correct for it
    height         metres above the surrounding horizon, for someone up a tower or a mountain or in an aircraft: moves
                   sunrise, sunset, Maghrib and the end of suhoor, and what a method counts from them
    imsak_minutes  imsak as minutes before Fajr, rounded down by most methods; without it `imsak` is None
    ramadan        override Ramadan detection (Umm al-Qura calendar)
    adjustments    minutes to add per time: {'dhuhr': 2}
    isha_room      minutes needed to pray Isha before the next Fajr, 0 to 120. With a nearest-latitude rule, an Isha
                   angle that leaves no more is replaced as if twilight lasted all night; default 0: only one that leaves nothing

    A wrong value raises ValueError.
    """
    o = _Options(lat, lng, time_zone, method, asr, high_latitude, match, elevation, height, imsak_minutes, ramadan, adjustments, isha_room)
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
    """Parts of the night that begins at this date's sunset. Options as for `prayer_times`.

    All are None where the date has no sunset or the night no Fajr.
    """
    if date is None:
        date = datetime.now(timezone.utc)
    sunset = prayer_times(date=date, **options).sunset
    if sunset is None:
        return NightParts(None, None, None, None)
    o = _Options(**options)
    try:
        tomorrow = _local_day(o, date) + 1
        end = _uncapped(o, tomorrow + 1 if _skipped(tomorrow, o.zone) else tomorrow).get('fajr')
    except OverflowError as e:
        raise ValueError(f'date {date!r} is at the edge of what Python can represent') from e
    start = (sunset - _EPOCH) / timedelta(milliseconds=1)
    if end is None or end <= start:
        return NightParts(None, None, None, None)
    night = end - start
    return NightParts(
        midnight=o.at(floor((start + night / 2) / 60_000) * 60_000),
        last_third=o.at(ceil((end - night / 3) / 60_000) * 60_000),
        first_third=o.at(floor((start + night / 3) / 60_000) * 60_000),
        last_sixth=o.at(ceil((end - night / 6) / 60_000) * 60_000))


def day_parts(*, date: Union[str, Date, datetime, None] = None, **options: Any) -> DayParts:
    """Parts of the day from this date's Fajr to its sunset. Options as for `prayer_times`.

    Both are None where the date has no Fajr or no sunset.
    """
    t = prayer_times(date=date, **options)
    if t.fajr is None or t.sunset is None or t.sunset <= t.fajr:
        return DayParts(None, None)
    start, end = ((x - _EPOCH) / timedelta(milliseconds=1) for x in (t.fajr, t.sunset))
    o, day = _Options(**options), end - start
    return DayParts(o.at(ceil((start + day / 4) / 60_000) * 60_000), o.at(floor((start + day / 2) / 60_000) * 60_000))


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
                 elevation=None, height=None, imsak_minutes=None, ramadan=None, adjustments=None, isha_room=None):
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
        if isha_room is not None:
            _number('isha_room', isha_room, 0, 120)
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
        self.imsak_minutes, self.ramadan, self.isha_room = imsak_minutes, ramadan, isha_room or 0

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
        if fajr is not None and fajr - isha <= o.isha_room * 60_000:
            # Too little is left to pray it in: a rule that borrows a twilight borrows this one too.
            isha = _uncapped(o, day, o.isha_room).get('isha')
            if isha is None:
                del times['isha']
            else:
                times['isha'] = isha
        if fajr is not None and isha is not None and fajr < isha:
            evening = times.get('maghrib', times.get('sunset'))
            # No Isha is left where the next Fajr comes before this evening's Maghrib.
            if evening is not None and fajr > evening:
                times['isha'] = fajr
            else:
                del times['isha']
    return times


def _uncapped(o: _Options, day: int, borrow_isha: Optional[float] = None) -> Dict[str, Any]:
    v, lat, lng = _settings(o, day)
    if o.high_latitude is None or o.high_latitude == o.method.get('highLatitude'):
        v = {k: x for k, x in v.items() if k != 'ruleMargins'}
    offset = _utc_offset(day, o.zone)
    # The sun is solved on a UT date. Zones more than 12 h from local mean time (Kiritimati, Tonga, Samoa) need the
    # neighbouring one for the results to fall on the requested local date.
    solar_day = day - floor((12 - lng / 15 + offset) / 24)
    ramadan = ('ishaRamadanMinutes' in v or 'maghribRamadanMinutes' in v) and (
        o.ramadan if o.ramadan is not None else _is_ramadan(day))
    t = _compute(v, solar_day, lat, lng, offset, o.asr, ramadan, _steps(o, v), o.elevation, o.height, o.imsak_minutes,
                 borrow_isha)

    late = t.get('maghrib', -inf) >= t.get('sunset', inf)
    roundings = v.get('roundings', {})
    for name in t:
        t[name] = _round(t[name], name, 'down' if name == 'suhoorEnd' else roundings.get(name, v.get('rounding', 'nearest')))
    # Sunset rounds up, and Maghrib may not.
    if late and t['maghrib'] < t['sunset']:
        t['sunset'] = t['maghrib']
    # Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next.
    # Such a time means nothing.
    if 'asr' in t and (t['asr'] <= t['dhuhr'] or t['asr'] >= min(t.get('maghrib', inf), t.get('sunset', inf))):
        del t['asr']
    if 'sunrise' in t:
        if 'fajr' in t and t['fajr'] >= t['sunrise']:
            for name in ('fajr', 'suhoorEnd', 'imsak'):
                t.pop(name, None)
        if t['dhuhr'] <= t['sunrise'] or t['dhuhr'] >= t.get('sunset', inf):
            del t['dhuhr']
        if 'isha' in t and t['isha'] <= t.get('maghrib', t.get('sunset', -inf)):
            del t['isha']
        if t['sunrise'] >= t.get('sunset', inf):
            del t['sunrise']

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
        equation = 0.0

        def cos_hour(moment: float) -> float:
            """Cosine of the hour angle at which the sun of this moment is at the altitude."""
            nonlocal sin_alt, equation
            decl, eot = sun(moment)
            equation = (eot if noon_eot is None else noon_eot) / 60
            if shadow is not None:
                d = decl if noon_decl is None else noon_decl
                if abs(lat - d) >= 90:  # below the horizon at noon only refraction shows the sun, and nothing casts a shadow
                    return nan
                sin_alt = sin(atan(1 / (shadow + tan(abs(lat - d) * _D2R))) + added)
            return (sin_alt - sin(lat * _D2R) * sin(decl * _D2R)) / (cos(lat * _D2R) * cos(decl * _D2R))

        once = self.at_midnight or hour is not None
        step = inf
        for _ in range(1 if once else 4):
            x = cos_hour(t)
            if not -1 <= x <= 1:
                if once:
                    return None
                step = inf
                break
            hours = acos(x) / _D2R / 15
            following = self.noon - equation + (-hours if morning else hours)
            step = abs(following - t)
            t = following
        if once or step < _SETTLED:
            return t
        # On the first and last days of an event the sun of noon does not get there, but that of the event itself may: it is
        # looked for between noon, when the sun is above the altitude, and midnight, when it is below.
        above, below = self.transit, self.transit + (-12 if morning else 12)
        if not (cos_hour(above) <= 1 and cos_hour(below) >= -1):
            return None
        for _ in range(30):
            middle = (above + below) / 2
            x = cos_hour(middle)
            if cos((middle - self.noon + equation) * 15 * _D2R) > x:
                above = middle
            else:
                below = middle
        return (above + below) / 2

    def _at(self, altitude, morning: bool, event: Optional[str], lat: float) -> Optional[float]:
        plain = self._iterate(altitude, morning, event, lat, False)
        fitted = event in self.sun_at or self.altitudes.get(event) or (event == 'asr' and self.asr_hours)
        if plain is None or event is None or not (fitted or self.wave_all):
            return plain
        tuned = self._iterate(altitude, morning, event, lat, True)
        if tuned is not None and self.wave_all:
            tuned += self.wave
        if tuned is None:
            # The sun never gets to the fitted altitude: the event is past the last moment it could be, which is outside the
            # day's middle, or towards noon for a sun that is hardly up.
            tuned = -inf if (abs(plain - self.transit) > 6) == morning else inf
        # Far from the authority's own country a fitted setting can move a time by hours: it is held at 5 minutes.
        return min(max(tuned, plain - 5 / 60), plain + 5 / 60)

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


def _keep_sunset(v, r: Dict[str, float]) -> Dict[str, float]:
    """Some authorities' own Maghrib is up to 0.7 minutes before the sunset calculated here. Far from its authority a fitted
    one could fall well before: it may not. Sunset is never shown after Maghrib."""
    maghrib, sunset = r.get('maghrib', inf), r.get('sunset', -inf)
    if maghrib >= sunset:
        return r
    if sunset - maghrib > 0.7:
        # A caller's own margin may do that; a fitted setting may not.
        if not any(key in v for key in ('altitudes', 'latitudes', 'year')):
            return r
        r['maghrib'] = sunset - 0.7
    r['sunset'] = r['maghrib']
    return r


def _compute(v, day, *place) -> Dict[str, float]:
    """Unrounded minutes after local midnight. Empty on a polar day or night."""
    if 'monthly' in v:
        return _monthly_times(v, v['monthly'], day, *place)
    times = _compute_on(v, day, *place)
    if 'year' not in v or not times:
        return times
    # The authority prints the table of one year every year. Another year's sun may only move a time a little, also far
    # north, where it would move it further.
    date = _civil(day)
    table_day = Date(v['year'], date.month, 1).toordinal() + date.day - 1 - _EPOCH_ORDINAL
    printed = _compute_on(v, table_day, *place)
    return _keep_sunset(v, {n: x + min(max(printed.get(n, x) - x, -5), 5) for n, x in times.items()})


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
    printed: Tuple[Any, ...] = (*rest[:2], False, [], None, None, None, False)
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
    times.pop('sunset', None)
    if 'sunset' in own_day:  # not for someone so high up that the sun never sets
        times['sunset'] = own_day['sunset']
    return _keep_sunset(v, times)


def _compute_on(v, day, lat, lng, offset, asr, ramadan, steps, elevation, height, imsak_minutes,
                borrow_isha) -> Dict[str, float]:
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
            below = _compute_on(v, day, lat, lng, offset, asr, ramadan, steps, elevation, 0, imsak_minutes, borrow_isha)
            return {n: below[n] for n in ('dhuhr', 'asr') if n in below}
        # No day or no night to share out: the whole day is that of the nearest latitude, if the caller chose that rule.
        near = None if 'seasonalRule' in v else next((s for s in steps if s['kind'] == 'nearest_latitude'), None)
        if near is None:
            return {}
        there = near['latitude'] if lat > 0 else -near['latitude']
        return _compute_on(v, day, there, lng, offset, asr, ramadan, [], elevation, height, imsak_minutes, borrow_isha)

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
    dawn = fajr
    isha = None
    if 'ishaAngle' in v:
        isha = solve(-v['ishaAngle'], False, 'isha')
    elif 'ishaMinutes' in v:
        isha = sunset + (v.get('ishaRamadanMinutes', v['ishaMinutes']) if ramadan else v['ishaMinutes'])

    _keep_sunset(v, r)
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

    by_angle = fajr, isha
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
            night = sunrise + 1440 - sunset
            first = there.solve(-v['fajrAngle'], True) if 'fajrAngle' in v else None
            last = there.solve(-v['ishaAngle'], False) if 'ishaAngle' in v else None
            morning, evening = 0 if first is None else rise - first, 0 if last is None else last - set_
            # As many minutes as there, or the same share of the night: also where the minutes do not fit beside the other sign.
            borrow = isha is None or borrow_isha is not None
            taken = (evening * 60 if borrow else isha - sunset) + (morning * 60 if fajr is None else sunrise - fajr)
            fits = step.get('take') == 'minutes' and taken + (borrow_isha or 0) < night
            scale = 60 if fits else night / (rise + 24 - set_)
            if fajr is None and first is not None:
                fajr = sunrise - morning * scale
            if borrow and last is not None:
                isha = sunset + evening * scale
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

    # A rule the caller chose takes the authority's own margins: the fitted ones belong to a twilight not used then.
    margins = v.get('ruleMargins')
    if fajr is not None:
        margin = v.get('fajrSafetyMinutes', 0) if margins is None or fajr == by_angle[0] else margins.get('fajr', 0)
        r['fajr'] = fajr + margin
        if imsak_minutes is not None:
            r['imsak'] = r['fajr'] - imsak_minutes
        # Whoever is high up sees the dawn earlier too. Only the end of eating follows it: Fajr is the dawn on the ground.
        # Where no night is dark enough for that, eating ends when the sun is lowest.
        seen = fajr
        if lower > 0 and fajr == dawn:
            seen = solve(-v['fajrAngle'] - lower, True, 'fajr')
            if seen is None:
                seen = (solver.transit + offset) * 60 - 720
        r['suhoorEnd'] = min(r.get('imsak', inf), seen + min(0, margin))
    if isha is not None:
        r['isha'] = isha + (v.get('ishaSafetyMinutes', 0) if margins is None or isha == by_angle[1] else margins.get('isha', 0))
    return r


# BEGIN DATA (generated by scripts/build-drop-in.mjs)
_DATA = (
    r'{"version":"0.1.1","townRadiusKm":20,"methods":{"afghanistan":{"name":"Ministry of Guidance, Hajj and Awqaf (A'
    r'fghanistan)","country":"AF","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSaf'
    r'etyMinutes":3,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":3,"maghribSafetyMinutes":5,"'
    r'ishaSafetyMinutes":5,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAng'
    r'le":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":1.27,"sunriseSafetyMinutes":-0.65,"dhuhrSafetyMin'
    r'utes":0.97,"asrSafetyMinutes":-0.57,"maghribSafetyMinutes":3.76,"ishaSafetyMinutes":0.28,"rounding":"nearest",'
    r'"sunriseAltitude":-0.833,"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":3,"isha":5}}}]},"alger'
    r'ia":{"name":"Ministry of Religious Affairs and Wakfs (Algeria)","country":"DZ","versions":[{"cautious":{"fajrA'
    r'ngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes"'
    r':1,"asrSafetyMinutes":1,"maghribSafetyMinutes":4,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":'
    r'-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinut'
    r'es":0.99,"sunriseSafetyMinutes":1,"dhuhrSafetyMinutes":0.63,"asrSafetyMinutes":0.88,"maghribSafetyMinutes":3.8'
    r'4,"ishaSafetyMinutes":0.19,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"equation":"noon"'
    r'},"sunset":{"equation":"noon"},"dhuhr":{},"asr":{"equation":"noon"},"fajr":{"equation":"noon"},"isha":{"equati'
    r'on":"noon"}},"altitudes":{"sunrise":-0.08,"sunset":0.045,"asr":0.045,"fajr":-0.075,"isha":-0.085},"roundings":'
    r'{},"steps":[],"ruleMargins":{"fajr":1,"isha":1},"towns":[{"lat":36.73225,"lng":3.08746,"fajrSafetyMinutes":0.7'
    r'2,"sunriseSafetyMinutes":0.62,"asrSafetyMinutes":0.54,"maghribSafetyMinutes":3.63,"ishaSafetyMinutes":0.63,"al'
    r'titudes":{"asr":-0.015,"fajr":-0.019},"latitudes":{"sunrise":36.762,"sunset":36.758,"asr":36.78,"fajr":36.758,'
    r'"isha":36.766}}],"atTown":true}}]},"awqaf-ae":{"name":"General Authority of Islamic Affairs, Endowments and Za'
    r'kat (UAE)","country":"AE","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafet'
    r'yMinutes":1,"sunriseSafetyMinutes":-5,"dhuhrSafetyMinutes":3,"asrSafetyMinutes":2,"maghribSafetyMinutes":4,"is'
    r'haSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","roundings":{},"steps'
    r'":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":-0.94,"sunriseSafetyMinu'
    r'tes":-3.38,"dhuhrSafetyMinutes":2.25,"asrSafetyMinutes":0.62,"maghribSafetyMinutes":1.21,"ishaSafetyMinutes":0'
    r'.29,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact'
    r'"},"sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"formula":"exact"},"fajr":{"formula":"exact'
    r'"},"isha":{"formula":"exact"}},"altitudes":{"sunset":-0.365,"asr":0.025},"asrShadow":"noon","roundings":{},"st'
    r'eps":[],"ruleMargins":{"fajr":1,"isha":2},"towns":[{"lat":24.45118,"lng":54.39696,"fajrSafetyMinutes":-1.01,"s'
    r'unriseSafetyMinutes":-0.96,"dhuhrSafetyMinutes":2.38,"asrSafetyMinutes":0.29,"maghribSafetyMinutes":0.52,"isha'
    r'SafetyMinutes":0.28,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.044,"isha":-0.026},"latitudes":{"as'
    r'r":24.467}},{"lat":25.40177,"lng":55.47878,"fajrSafetyMinutes":-0.41,"sunriseSafetyMinutes":-0.59,"dhuhrSafety'
    r'Minutes":2.18,"asrSafetyMinutes":0.11,"maghribSafetyMinutes":0.12,"ishaSafetyMinutes":-0.02,"altitudes":{"sunr'
    r'ise":-0.549,"sunset":-0.559,"asr":-0.04,"fajr":-0.041,"isha":-0.045},"latitudes":{"asr":25.417}},{"lat":24.191'
    r'67,"lng":55.76056,"fajrSafetyMinutes":-1.06,"sunriseSafetyMinutes":-2.23,"dhuhrSafetyMinutes":2.92,"asrSafetyM'
    r'inutes":0.85,"maghribSafetyMinutes":1.12,"ishaSafetyMinutes":0.92,"altitudes":{"sunrise":-0.549,"sunset":-0.57'
    r',"asr":-0.04,"fajr":-0.041},"latitudes":{"sunrise":24.207,"sunset":24.207,"asr":24.215,"fajr":24.207,"isha":24'
    r'.211}},{"lat":25.07725,"lng":55.30927,"fajrSafetyMinutes":-1.95,"sunriseSafetyMinutes":-0.92,"dhuhrSafetyMinut'
    r'es":2.89,"asrSafetyMinutes":0.88,"maghribSafetyMinutes":2.87,"ishaSafetyMinutes":2.68,"altitudes":{"sunrise":-'
    r'0.549,"sunset":-0.14,"asr":-0.031,"isha":0.361},"latitudes":{"sunrise":25.085,"sunset":25.13,"asr":25.1,"fajr"'
    r':24.77,"isha":25.204},"second":{"fajr":{"latitude":25.19,"minutes":1,"keep":"later"}}},{"lat":25.11641,"lng":5'
    r'6.34141,"fajrSafetyMinutes":0.13,"sunriseSafetyMinutes":0.15,"dhuhrSafetyMinutes":2.13,"asrSafetyMinutes":0.05'
    r',"maghribSafetyMinutes":0.27,"ishaSafetyMinutes":0.13,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.0'
    r'4},"latitudes":{"sunrise":25.494,"sunset":25.49,"asr":25.501,"fajr":25.501,"isha":25.501}},{"lat":25.78953,"ln'
    r'g":55.9432,"fajrSafetyMinutes":-0.62,"sunriseSafetyMinutes":-0.74,"dhuhrSafetyMinutes":2.23,"asrSafetyMinutes"'
    r':0.16,"maghribSafetyMinutes":0.37,"ishaSafetyMinutes":0.3,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":'
    r'-0.04,"fajr":-0.03,"isha":0.015},"latitudes":{"sunrise":25.735,"sunset":25.731,"asr":25.735,"fajr":25.735,"ish'
    r'a":25.743}},{"lat":25.3342,"lng":55.41221,"sunriseSafetyMinutes":-0.92,"asrSafetyMinutes":0.18,"maghribSafetyM'
    r'inutes":0.39,"ishaSafetyMinutes":0.25,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.04},"latitudes":{'
    r'"sunrise":25.308,"sunset":25.308,"asr":25.316,"fajr":25.316,"isha":25.316}}],"atTown":true}}]},"awqaf-quds":{"'
    r'name":"Islamic Awqaf Department, Jerusalem","country":"PS","versions":[{"cautious":{"fajrAngle":18,"ishaAngle"'
    r':17.9,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":0,"asrSafetyMinu'
    r'tes":0,"maghribSafetyMinutes":3,"ishaSafetyMinutes":1,"rounding":"up","sunriseAltitude":-1.6,"elevationCorrect'
    r'ion":false,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.9,"maghribMinutes":0,"fajrSafet'
    r'yMinutes":0.54,"sunriseSafetyMinutes":0.91,"dhuhrSafetyMinutes":-0.42,"asrSafetyMinutes":-0.09,"maghribSafetyM'
    r'inutes":2.31,"ishaSafetyMinutes":0.1,"rounding":"nearest","sunriseAltitude":-1.6,"elevationCorrection":false,"'
    r'year":1972,"sunAt":{"sunrise":{"utc":21,"equation":"noon"},"sunset":{"utc":21,"equation":"noon"},"dhuhr":{"utc'
    r'":0,"formula":"exact"},"asr":{"utc":21,"equation":"noon"},"fajr":{"utc":18,"formula":"exact","equation":"noon"'
    r'},"isha":{"utc":21,"equation":"noon"}},"altitudes":{"asr":0.035,"fajr":-0.205},"roundings":{"sunset":"up"},"st'
    r'eps":[],"ruleMargins":{"fajr":0,"isha":1},"towns":[{"lat":31.7761,"lng":35.2358,"fajrSafetyMinutes":-3.66,"sun'
    r'riseSafetyMinutes":-0.31,"asrSafetyMinutes":-1.39,"maghribSafetyMinutes":3.67,"ishaSafetyMinutes":3.31,"altitu'
    r'des":{"asr":-0.208},"latitudes":{"sunrise":31.31,"sunset":31.16,"asr":31.97,"fajr":30.98,"isha":30.99},"second'
    r'":{"sunrise":{"latitude":32.11,"minutes":1.13,"keep":"later"},"sunset":{"latitude":31.97,"minutes":-1,"keep":"'
    r'earlier"},"fajr":{"latitude":32.01,"minutes":3,"keep":"later"},"isha":{"latitude":32.01,"minutes":-3,"keep":"e'
    r'arlier"}}}],"atTown":true}}]},"bangladesh":{"name":"Islamic Foundation Bangladesh","country":"BD","versions":['
    r'{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":2,"sunriseSafetyMinutes":0,"'
    r'dhuhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMinutes":2,"ishaSafetyMinutes":0,"rounding":"safe","s'
    r'unriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,'
    r'"fajrSafetyMinutes":2.44,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMi'
    r'nutes":4.39,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunset":{"utc":0,"eq'
    r'uation":"noon"},"fajr":{"utc":0,"equation":"noon"}},"altitudes":{"sunset":0.575,"fajr":-0.09},"roundings":{"su'
    r'nrise":"safe","dhuhr":"safe","asr":"safe","sunset":"safe","isha":"safe"},"steps":[],"ruleMargins":{"fajr":2,"i'
    r'sha":0},"towns":[{"lat":22.3384,"lng":91.83168,"fajrSafetyMinutes":2.17,"maghribSafetyMinutes":2.15,"altitudes'
    r'":{}},{"lat":24.374,"lng":88.60114,"fajrSafetyMinutes":1.74,"maghribSafetyMinutes":1.79,"altitudes":{}}],"atTo'
    r'wn":true}}]},"bosnia":{"name":"Rijaset of the Islamic Community in Bosnia and Herzegovina","country":"BA","ver'
    r'sions":[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"sunriseSafetyMinutes":-7,"dhuhrSafetyMi'
    r'nutes":1,"asrSafetyMinutes":1,"maghribSafetyMinutes":7,"ishaSafetyMinutes":1,"rounding":"safe","sunriseAltitud'
    r'e":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"sunriseSafet'
    r'yMinutes":-3.54,"dhuhrSafetyMinutes":1.03,"asrSafetyMinutes":0.64,"maghribSafetyMinutes":6.43,"ishaSafetyMinut'
    r'es":-0.11,"rounding":"nearest","sunriseAltitude":-0.833,"year":1954,"sunAt":{"sunrise":{"equation":"noon"},"su'
    r'nset":{"utc":18},"dhuhr":{"utc":11},"asr":{"utc":18},"fajr":{"utc":18,"formula":"exact","equation":"noon"}},"a'
    r'ltitudes":{"sunrise":-0.43,"sunset":0.065,"asr":0.09,"fajr":0.085,"isha":-0.025},"fajrSafetyMinutes":-0.41,"ro'
    r'undings":{"sunset":"safe"},"steps":[],"ruleMargins":{"isha":1},"towns":[{"lat":43.86667,"lng":18.43333,"sunris'
    r'eSafetyMinutes":-5.99,"asrSafetyMinutes":-0.02,"maghribSafetyMinutes":6.52,"ishaSafetyMinutes":0,"altitudes":{'
    r'"sunset":0.081,"fajr":0.1,"isha":-0.007},"fajrSafetyMinutes":-0.49,"latitudes":{"sunrise":43.98,"sunset":43.87'
    r'5,"asr":43.845,"fajr":43.875,"isha":43.875},"second":{"sunrise":{"latitude":44.63,"minutes":2.13,"keep":"earli'
    r'er"}},"asrHours":[0,11,0]}],"atTown":true}}]},"brunei":{"name":"Ministry of Religious Affairs (Brunei)","count'
    r'ry":"BN","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunr'
    r'iseSafetyMinutes":-1,"dhuhrSafetyMinutes":2,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyMinutes":'
    r'1,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngl'
    r'e":18,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.02,"dhuhrSafetyMinutes":1.09,"asrSa'
    r'fetyMinutes":0.02,"maghribSafetyMinutes":0.02,"ishaSafetyMinutes":-0.09,"rounding":"nearest","sunriseAltitude"'
    r':-0.833,"sunAt":{"sunrise":{"utc":0,"formula":"brief"},"sunset":{"utc":0,"formula":"brief"},"dhuhr":{"utc":0,"'
    r'formula":"brief"},"asr":{"utc":0,"formula":"brief"},"fajr":{"utc":0,"formula":"brief"},"isha":{"utc":0,"formul'
    r'a":"brief"}},"altitudes":{"isha":-0.025},"roundings":{},"steps":[],"ruleMargins":{"fajr":1,"isha":1}}}]},"diya'
    r'net":{"name":"Diyanet \u0130\u015fleri Ba\u015fkanl\u0131\u011f\u0131","country":"TR","versions":[{"until":"1983-01-01","cautious":{"fajrAng'
    r'le":19,"ishaAngle":17,"roundings":{},"steps":[]},"closest":{"fajrAngle":19,"ishaAngle":17,"rounding":"nearest"'
    r',"roundings":{},"steps":[],"ruleMargins":{}}},{"from":"1983-01-01","cautious":{"fajrAngle":18,"ishaAngle":17,"'
    r'maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-7,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":4,'
    r'"maghribSafetyMinutes":7,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"sunPosition":"daily'
    r'_0h_ut","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinu'
    r'tes":-0.18,"sunriseSafetyMinutes":-7.02,"dhuhrSafetyMinutes":5.07,"asrSafetyMinutes":4.02,"maghribSafetyMinute'
    r's":6.91,"ishaSafetyMinutes":-0.03,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"daily_0h_ut","s'
    r'unAt":{"sunrise":{"utc":0,"formula":"exact"},"sunset":{"utc":0,"formula":"exact"},"dhuhr":{"utc":0,"formula":"'
    r'exact"},"asr":{"utc":0,"formula":"exact"},"fajr":{"utc":0,"formula":"exact"},"isha":{"utc":0,"formula":"exact"'
    r'}},"altitudes":{"sunrise":0.03,"sunset":-0.04,"asr":-0.02,"fajr":0.05,"isha":-0.02},"roundings":{"sunset":"saf'
    r'e"},"steps":[],"ruleMargins":{"fajr":0,"isha":0},"towns":[{"lat":39.91987,"lng":32.85427,"fajrSafetyMinutes":0'
    r'.08,"sunriseSafetyMinutes":-7.01,"dhuhrSafetyMinutes":5.03,"asrSafetyMinutes":4.11,"maghribSafetyMinutes":7.04'
    r',"ishaSafetyMinutes":0.02,"altitudes":{"sunrise":0.011,"asr":0.007,"fajr":-0.007,"isha":-0.005},"latitudes":{"'
    r'sunrise":39.939,"sunset":39.939,"asr":39.935,"fajr":39.935,"isha":39.935}},{"lat":36.90812,"lng":30.69556,"faj'
    r'rSafetyMinutes":0.02,"sunriseSafetyMinutes":-6.79,"dhuhrSafetyMinutes":5.08,"asrSafetyMinutes":4.13,"maghribSa'
    r'fetyMinutes":7.09,"ishaSafetyMinutes":0.06,"altitudes":{"sunrise":-0.022,"asr":0.003,"fajr":0.015,"isha":-0.00'
    r'5},"latitudes":{"sunrise":36.878,"sunset":36.878,"asr":36.878,"fajr":36.886,"isha":36.878}},{"lat":41.005,"lng'
    r'":39.72694,"fajrSafetyMinutes":0.08,"sunriseSafetyMinutes":-6.84,"dhuhrSafetyMinutes":5.15,"asrSafetyMinutes":'
    r'4.15,"maghribSafetyMinutes":7.16,"ishaSafetyMinutes":0.17,"altitudes":{"asr":-0.008,"fajr":0.015,"isha":-0.001'
    r'},"latitudes":{"isha":40.998}}],"atTown":true}}]},"dum-rf":{"name":"Spiritual Administration of Muslims of the'
    r' Russian Federation","country":"RU","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,'
    r'"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-5,"dhuhrSafetyMinutes":6,"maghribSafetyMinutes":6,"ishaSafetyMin'
    r'utes":0,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","asrSafetyMinutes":1,"roundings"'
    r':{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":-0.06,"sunrise'
    r'SafetyMinutes":-5.22,"dhuhrSafetyMinutes":4.99,"maghribSafetyMinutes":5.01,"ishaSafetyMinutes":0,"rounding":"n'
    r'earest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"local":12,"formula":"exact"},"su'
    r'nset":{"local":24,"formula":"exact"},"dhuhr":{"local":24,"formula":"exact"},"asr":{"local":24,"formula":"exact'
    r'"},"fajr":{"utc":9,"equation":"noon"},"isha":{"local":24,"formula":"exact"}},"altitudes":{"sunrise":0.025},"as'
    r'rHours":[12,12,24],"asrSafetyMinutes":-0.31,"roundings":{},"steps":[],"ruleMargins":{"fajr":1,"isha":0}}}]},"e'
    r'gypt":{"name":"Egyptian General Survey Authority","country":"EG","versions":[{"cautious":{"fajrAngle":19.5,"is'
    r'haAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0,"asrSaf'
    r'etyMinutes":0,"maghribSafetyMinutes":0,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"sunPo'
    r'sition":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":19.5,"ishaAngle":17.5,"maghribMinutes":0,"'
    r'fajrSafetyMinutes":0.21,"sunriseSafetyMinutes":0.34,"dhuhrSafetyMinutes":-0.08,"asrSafetyMinutes":-0.05,"maghr'
    r'ibSafetyMinutes":0.3,"ishaSafetyMinutes":-0.06,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"in'
    r'stant","sunAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{'
    r'"formula":"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact"}},"altitudes":{"sunrise":-0.095,"sunse'
    r't":0.065,"asr":0.01,"fajr":-0.06},"asrShadow":"noon","roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"'
    r'fajr":0,"isha":0},"towns":[{"lat":30.06263,"lng":31.24967,"fajrSafetyMinutes":-0.13,"sunriseSafetyMinutes":-0.'
    r'32,"dhuhrSafetyMinutes":-0.1,"asrSafetyMinutes":-0.1,"maghribSafetyMinutes":-0.04,"ishaSafetyMinutes":-0.16,"a'
    r'ltitudes":{"sunrise":0.034,"fajr":0.003,"isha":-0.015},"latitudes":{"sunrise":30.074,"sunset":30.074,"asr":30.'
    r'074,"fajr":30.074,"isha":30.074}},{"lat":24.09082,"lng":32.89942,"fajrSafetyMinutes":-0.22,"sunriseSafetyMinut'
    r'es":0.07,"dhuhrSafetyMinutes":-0.06,"asrSafetyMinutes":-0.06,"maghribSafetyMinutes":-0.02,"ishaSafetyMinutes":'
    r'-0.01,"altitudes":{"sunrise":-0.041,"fajr":0.033,"isha":0.015},"latitudes":{"sunrise":23.933,"sunset":23.94,"a'
    r'sr":23.94,"fajr":23.94,"isha":23.94}},{"lat":31.20176,"lng":29.91582,"fajrSafetyMinutes":-0.23,"sunriseSafetyM'
    r'inutes":-0.25,"dhuhrSafetyMinutes":-0.2,"asrSafetyMinutes":-0.2,"maghribSafetyMinutes":-0.15,"ishaSafetyMinute'
    r's":-0.29,"altitudes":{"fajr":0.003,"isha":-0.019},"latitudes":{"sunrise":31.228,"sunset":31.228,"asr":31.228,"'
    r'fajr":31.228,"isha":31.228}},{"lat":22.22273,"lng":36.64679,"fajrSafetyMinutes":-0.25,"sunriseSafetyMinutes":-'
    r'0.08,"dhuhrSafetyMinutes":-0.01,"asrSafetyMinutes":0,"maghribSafetyMinutes":0.05,"ishaSafetyMinutes":-0.01,"al'
    r'titudes":{"fajr":0.052}},{"lat":31.55371,"lng":25.15793,"fajrSafetyMinutes":-0.15,"sunriseSafetyMinutes":-0.09'
    r',"dhuhrSafetyMinutes":-0.03,"asrSafetyMinutes":-0.03,"maghribSafetyMinutes":-0.07,"ishaSafetyMinutes":-0.03,"a'
    r'ltitudes":{"sunset":-0.019,"fajr":0.022},"latitudes":{"sunrise":31.524,"sunset":31.539,"asr":31.539,"fajr":31.'
    r'539,"isha":31.539}}],"atTown":true}}]},"grande-mosquee-paris":{"name":"Grande Mosqu\u00e9e de Paris","country":"FR"'
    r',"versions":[{"cautious":{"ishaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-1,'
    r'"dhuhrSafetyMinutes":5,"asrSafetyMinutes":1,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"up","se'
    r'asonalRule":"moonsighting_committee","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"ishaMinut'
    r'es":90,"maghribMinutes":0,"fajrSafetyMinutes":0.07,"sunriseSafetyMinutes":0.09,"dhuhrSafetyMinutes":4.96,"asrS'
    r'afetyMinutes":-0.08,"maghribSafetyMinutes":2.91,"ishaSafetyMinutes":-0.09,"rounding":"nearest","seasonalRule":'
    r'"moonsighting_committee","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"equation":"noon"},"sunset":{"equation":'
    r'"noon"},"dhuhr":{},"asr":{"utc":24,"equation":"noon"},"fajr":{"equation":"noon"},"isha":{"equation":"noon"}},"'
    r'asrShadow":"noon","roundings":{"sunset":"up"},"steps":[],"ruleMargins":{"fajr":0,"isha":0}}}]},"iraq":{"name":'
    r'"Sunni Endowment Diwan (Iraq)","country":"IQ","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribM'
    r'inutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":3,"maghrib'
    r'SafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"'
    r'closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.0'
    r'1,"dhuhrSafetyMinutes":5.03,"asrSafetyMinutes":3.11,"maghribSafetyMinutes":2.25,"ishaSafetyMinutes":0.11,"roun'
    r'ding":"nearest","sunriseAltitude":-0.833,"year":2021,"sunAt":{"sunrise":{"formula":"brief"},"sunset":{"formula'
    r'":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"formula":"brief"},"isha":{"formula":'
    r'"brief"}},"altitudes":{"sunrise":-0.175,"sunset":-0.135,"asr":-0.02,"isha":0.015},"asrShadow":"noon","rounding'
    r's":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":0,"isha":0}}}]},"isna":{"name":"Islamic Society of North'
    r' America (ISNA)","country":null,"versions":[{"until":"2011-09-25","cautious":{"fajrAngle":15,"ishaAngle":15,"m'
    r'aghribMinutes":0,"roundings":{},"steps":[]}},{"from":"2011-09-25","until":"2017-10-27","cautious":{"fajrAngle"'
    r':17.5,"ishaAngle":15,"maghribMinutes":0,"roundings":{},"steps":[]}},{"from":"2017-10-27","cautious":{"fajrAngl'
    r'e":15,"ishaAngle":15,"maghribMinutes":0,"roundings":{},"steps":[]}}]},"jakim":{"name":"JAKIM (Department of Is'
    r'lamic Development Malaysia)","country":"MY","versions":[{"until":"2020-04-24","cautious":{"fajrAngle":20,"isha'
    r'Angle":18,"roundings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngle":18,"rounding":"nearest","roundings"'
    r':{},"steps":[],"ruleMargins":{}}},{"from":"2020-04-24","cautious":{"fajrAngle":18,"ishaAngle":18,"fajrSafetyMi'
    r'nutes":5,"sunriseSafetyMinutes":-4,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":5,"maghribSafetyMinutes":5,"ishaS'
    r'afetyMinutes":5,"rounding":"nearest","roundings":{},"steps":[],"towns":[{"lat":4.4155,"lng":101.3836,"sunriseS'
    r'afetyMinutes":-7,"maghribSafetyMinutes":7}]},"closest":{"fajrAngle":18,"ishaAngle":18,"fajrSafetyMinutes":1.14'
    r',"sunriseSafetyMinutes":-0.44,"dhuhrSafetyMinutes":2.21,"asrSafetyMinutes":1.21,"maghribSafetyMinutes":1.28,"i'
    r'shaSafetyMinutes":1.23,"rounding":"nearest","sunAt":{"sunrise":{"local":6,"formula":"exact"},"sunset":{"local"'
    r':18,"formula":"exact"},"dhuhr":{"local":12,"formula":"exact"},"asr":{"local":13,"formula":"exact"},"fajr":{"lo'
    r'cal":5,"formula":"exact"},"isha":{"local":18,"formula":"exact"}},"roundings":{},"steps":[],"ruleMargins":{"faj'
    r'r":4,"isha":4},"towns":[{"lat":1.4655,"lng":103.7578,"fajrSafetyMinutes":1.45,"sunriseSafetyMinutes":0.29,"dhu'
    r'hrSafetyMinutes":2.47,"asrSafetyMinutes":1.38,"maghribSafetyMinutes":1.43,"ishaSafetyMinutes":1.04,"altitudes"'
    r':{"sunrise":0.029,"sunset":0.013,"fajr":-0.011,"isha":-0.08},"latitudes":{"sunrise":1.715,"sunset":1.715,"asr"'
    r':1.715,"fajr":1.715,"isha":1.708},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8,8]},{"lat":5.9'
    r'749,"lng":116.0724,"fajrSafetyMinutes":-0.85,"sunriseSafetyMinutes":-1.89,"dhuhrSafetyMinutes":2.14,"asrSafety'
    r'Minutes":0.87,"maghribSafetyMinutes":2.88,"ishaSafetyMinutes":2.61,"altitudes":{"sunrise":0.466,"sunset":0.432'
    r',"asr":-0.045,"fajr":0.453,"isha":0.366},"latitudes":{"sunrise":5.749,"sunset":5.749,"asr":5.742,"fajr":5.764,'
    r'"isha":5.764},"asrHours":[7,4,4]},{"lat":1.55,"lng":110.33333,"fajrSafetyMinutes":0.89,"sunriseSafetyMinutes":'
    r'-0.03,"dhuhrSafetyMinutes":3.83,"asrSafetyMinutes":2.92,"maghribSafetyMinutes":4.53,"ishaSafetyMinutes":4.17,"'
    r'altitudes":{"sunrise":0.434,"sunset":0.424,"asr":0.038,"fajr":0.446,"isha":0.337},"latitudes":{"sunrise":1.824'
    r',"sunset":1.824,"asr":1.806,"fajr":1.839,"isha":1.843}},{"lat":2.03046,"lng":103.31689,"fajrSafetyMinutes":0.9'
    r'8,"sunriseSafetyMinutes":-0.17,"dhuhrSafetyMinutes":2.05,"asrSafetyMinutes":0.95,"maghribSafetyMinutes":1,"ish'
    r'aSafetyMinutes":0.79,"altitudes":{"sunrise":0.034,"sunset":0.013,"fajr":-0.003,"isha":-0.038},"latitudes":{"su'
    r'nrise":1.649,"sunset":1.649,"asr":1.649,"fajr":1.649,"isha":1.642},"noonWave":{"minutes":0.28,"from":0,"to":18'
    r'0},"asrHours":[0,8,8]},{"lat":2.0442,"lng":102.5689,"fajrSafetyMinutes":0.72,"sunriseSafetyMinutes":-0.32,"dhu'
    r'hrSafetyMinutes":1.72,"asrSafetyMinutes":0.51,"maghribSafetyMinutes":0.68,"ishaSafetyMinutes":0.44,"altitudes"'
    r':{"sunrise":-0.007,"sunset":0.013,"asr":-0.026,"fajr":-0.018,"isha":-0.042},"latitudes":{"sunrise":2.263,"suns'
    r'et":2.263,"asr":2.263,"fajr":2.263,"isha":2.263},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8'
    r',8]},{"lat":6.12104,"lng":100.36014,"fajrSafetyMinutes":-1.83,"sunriseSafetyMinutes":-3.04,"dhuhrSafetyMinutes'
    r'":2.27,"asrSafetyMinutes":1.07,"maghribSafetyMinutes":1.59,"noonWave":{"minutes":-0.3,"from":180,"to":272,"all'
    r'":true},"altitudes":{"sunrise":0.303,"sunset":0.087,"asr":-0.03,"fajr":0.725,"isha":0.007},"latitudes":{"sunri'
    r'se":6.261,"sunset":6.21,"asr":6.21,"fajr":6.34,"isha":6.225},"asrHours":[0,0,8]},{"lat":5.83333,"lng":100.75,"'
    r'fajrSafetyMinutes":-1.33,"sunriseSafetyMinutes":-3.46,"dhuhrSafetyMinutes":2.83,"asrSafetyMinutes":1.34,"maghr'
    r'ibSafetyMinutes":2.2,"ishaSafetyMinutes":2.13,"noonWave":{"minutes":-0.3,"from":180,"to":272,"all":true},"alti'
    r'tudes":{"sunrise":0.299,"sunset":0.098,"asr":-0.1,"fajr":0.74,"isha":0.086},"latitudes":{"sunrise":6.262,"suns'
    r'et":6.207,"asr":6.207,"fajr":6.337,"isha":6.23},"asrHours":[0,0,8]},{"lat":6.12361,"lng":102.24333,"fajrSafety'
    r'Minutes":-0.13,"sunriseSafetyMinutes":-1.09,"dhuhrSafetyMinutes":2.6,"asrSafetyMinutes":1.62,"maghribSafetyMin'
    r'utes":3.64,"ishaSafetyMinutes":-2.02,"altitudes":{"sunrise":0.389,"sunset":0.498,"asr":0.02,"fajr":0.397,"isha'
    r'":0.062},"latitudes":{"sunrise":6.035,"sunset":6.035,"asr":6.017,"fajr":6.05,"isha":5.69},"second":{"isha":{"l'
    r'atitude":6.37,"minutes":-0.03,"keep":"earlier"}}},{"lat":4.88441,"lng":101.96857,"fajrSafetyMinutes":0.26,"sun'
    r'riseSafetyMinutes":-0.25,"dhuhrSafetyMinutes":3.44,"asrSafetyMinutes":2.38,"maghribSafetyMinutes":4.11,"ishaSa'
    r'fetyMinutes":-1.22,"altitudes":{"sunrise":0.389,"sunset":0.417,"fajr":0.506,"isha":0.062},"latitudes":{"sunris'
    r'e":4.965,"sunset":4.969,"asr":4.965,"fajr":4.976,"isha":4.66},"second":{"isha":{"latitude":5.27,"minutes":0,"k'
    r'eep":"earlier"}}},{"lat":2.196,"lng":102.2405,"fajrSafetyMinutes":-0.1,"sunriseSafetyMinutes":-1.18,"dhuhrSafe'
    r'tyMinutes":2.64,"asrSafetyMinutes":1.73,"maghribSafetyMinutes":3.21,"ishaSafetyMinutes":3.5,"altitudes":{"sunr'
    r'ise":0.419,"sunset":0.394,"asr":0.038,"fajr":0.397,"isha":0.462},"latitudes":{"sunrise":2.404,"sunset":2.404,"'
    r'asr":2.404,"fajr":2.404,"isha":2.404}},{"lat":2.7083,"lng":102.5047,"fajrSafetyMinutes":0.19,"sunriseSafetyMin'
    r'utes":0.48,"dhuhrSafetyMinutes":2.76,"asrSafetyMinutes":1.69,"maghribSafetyMinutes":-1.42,"ishaSafetyMinutes":'
    r'1.88,"altitudes":{"sunrise":-0.44,"sunset":-0.797,"fajr":0.397,"isha":0.062},"latitudes":{"sunrise":2.745,"sun'
    r'set":2.686,"asr":2.47,"fajr":2.62,"isha":2.43},"asrHours":[18,29,29],"second":{"asr":{"latitude":2.91,"minutes'
    r'":-0.06,"keep":"later"},"fajr":{"latitude":3.42,"minutes":-1,"keep":"later"},"isha":{"latitude":3.02,"minutes"'
    r':-0.06,"keep":"later"}}},{"lat":2.5897,"lng":102.0913,"fajrSafetyMinutes":-2,"sunriseSafetyMinutes":0.02,"dhuh'
    r'rSafetyMinutes":2.23,"asrSafetyMinutes":1.69,"maghribSafetyMinutes":-2.04,"ishaSafetyMinutes":-2.03,"altitudes'
    r'":{"sunrise":-0.429,"sunset":-0.797,"asr":0.111,"fajr":0.797,"isha":-0.797},"latitudes":{"sunrise":2.786,"suns'
    r'et":2.916,"asr":2.92,"fajr":2.894,"isha":2.905},"asrHours":[18,29,29]},{"lat":2.7297,"lng":101.9381,"fajrSafet'
    r'yMinutes":-0.01,"sunriseSafetyMinutes":1.81,"dhuhrSafetyMinutes":2.5,"asrSafetyMinutes":1.43,"maghribSafetyMin'
    r'utes":0.07,"ishaSafetyMinutes":-0.36,"altitudes":{"sunrise":-0.71,"sunset":-0.338,"fajr":0.36,"isha":-0.442},"'
    r'latitudes":{"sunrise":2.679,"sunset":2.664,"asr":2.664,"fajr":2.664,"isha":2.664},"asrHours":[18,29,29]},{"lat'
    r'":2.8147,"lng":104.1592,"fajrSafetyMinutes":0.56,"sunriseSafetyMinutes":-0.62,"dhuhrSafetyMinutes":1.61,"asrSa'
    r'fetyMinutes":0.52,"maghribSafetyMinutes":0.57,"ishaSafetyMinutes":0.28,"altitudes":{"sunrise":0.038,"sunset":0'
    r'.013,"fajr":-0.007,"isha":-0.056},"latitudes":{"sunrise":2.804,"sunset":2.8,"asr":2.804,"fajr":2.804,"isha":2.'
    r'793},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8,8]},{"lat":3.8077,"lng":103.326,"fajrSafety'
    r'Minutes":2.51,"sunriseSafetyMinutes":1.47,"dhuhrSafetyMinutes":3.75,"asrSafetyMinutes":2.65,"maghribSafetyMinu'
    r'tes":2.7,"ishaSafetyMinutes":2.33,"altitudes":{"sunrise":0.049,"sunset":0.013,"fajr":0.038,"isha":-0.076},"lat'
    r'itudes":{"sunrise":3.088,"sunset":3.08,"asr":3.08,"fajr":3.08,"isha":3.08},"noonWave":{"minutes":0.28,"from":0'
    r',"to":180},"asrHours":[0,8,8]},{"lat":3.586,"lng":102.773,"fajrSafetyMinutes":3.07,"sunriseSafetyMinutes":2.01'
    r',"dhuhrSafetyMinutes":4.22,"asrSafetyMinutes":2.98,"maghribSafetyMinutes":3.16,"ishaSafetyMinutes":2.87,"altit'
    r'udes":{"sunrise":0.03,"sunset":0.013,"asr":-0.03,"fajr":0.012,"isha":-0.056},"latitudes":{"sunrise":3.467,"sun'
    r'set":3.467,"asr":3.467,"fajr":3.467,"isha":3.46},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8'
    r',8]},{"lat":3.52229,"lng":101.90866,"fajrSafetyMinutes":1.4,"sunriseSafetyMinutes":0.04,"dhuhrSafetyMinutes":2'
    r'.28,"asrSafetyMinutes":1.18,"maghribSafetyMinutes":1.24,"ishaSafetyMinutes":0.93,"altitudes":{"sunrise":0.04,"'
    r'sunset":0.013,"fajr":-0.048,"isha":-0.061},"latitudes":{"sunrise":3.981,"sunset":3.981,"asr":3.977,"fajr":3.97'
    r'7,"isha":3.977},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8,8]},{"lat":4.4155,"lng":101.3836'
    r',"fajrSafetyMinutes":0.49,"sunriseSafetyMinutes":-7.56,"dhuhrSafetyMinutes":1.51,"asrSafetyMinutes":0.42,"magh'
    r'ribSafetyMinutes":5.94,"ishaSafetyMinutes":0.04,"altitudes":{"sunrise":0.389,"sunset":0.013,"fajr":-0.014,"ish'
    r'a":-0.089},"latitudes":{"sunrise":4.09,"sunset":4.18,"asr":4.494,"fajr":4.501,"isha":4.494},"second":{"sunrise'
    r'":{"latitude":4.93,"minutes":0,"keep":"earlier"},"sunset":{"latitude":4.82,"minutes":0,"keep":"later"}},"noonW'
    r'ave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8,8]},{"lat":2.81667,"lng":103.48333,"fajrSafetyMinutes"'
    r':1.6,"sunriseSafetyMinutes":0.33,"dhuhrSafetyMinutes":2.61,"asrSafetyMinutes":1.52,"maghribSafetyMinutes":1.57'
    r',"ishaSafetyMinutes":1.2,"altitudes":{"sunrise":0.049,"sunset":0.013,"fajr":-0.018,"isha":-0.072},"latitudes":'
    r'{"sunrise":2.891,"sunset":2.891,"asr":2.891,"fajr":2.891,"isha":2.884},"noonWave":{"minutes":0.28,"from":0,"to'
    r'":180},"asrHours":[0,8,8]},{"lat":5.37278,"lng":100.27972,"fajrSafetyMinutes":-0.57,"sunriseSafetyMinutes":1.4'
    r'2,"dhuhrSafetyMinutes":1.97,"asrSafetyMinutes":0.94,"maghribSafetyMinutes":-0.48,"ishaSafetyMinutes":-0.76,"al'
    r'titudes":{"sunrise":-0.755,"sunset":-0.349,"fajr":0.375,"isha":-0.416},"latitudes":{"sunrise":5.321,"sunset":5'
    r'.359,"asr":5.396,"fajr":5.377,"isha":5.366},"asrHours":[18,29,29]},{"lat":3.681,"lng":101.5198,"fajrSafetyMinu'
    r'tes":1.35,"sunriseSafetyMinutes":0.69,"dhuhrSafetyMinutes":3.34,"asrSafetyMinutes":1.72,"maghribSafetyMinutes"'
    r':1.84,"ishaSafetyMinutes":1.51,"altitudes":{"sunrise":-0.406,"sunset":-0.106,"asr":-0.13,"fajr":0.231,"isha":-'
    r'0.183},"latitudes":{"sunrise":3.852,"sunset":4.211,"asr":4.226,"fajr":4.211,"isha":4.211},"asrHours":[18,29,29'
    r']},{"lat":4.5841,"lng":101.0829,"fajrSafetyMinutes":1.73,"sunriseSafetyMinutes":0.89,"dhuhrSafetyMinutes":3.04'
    r',"asrSafetyMinutes":1.27,"maghribSafetyMinutes":1.77,"ishaSafetyMinutes":1.24,"altitudes":{"sunrise":-0.699,"s'
    r'unset":-0.049,"asr":-0.163,"fajr":0.061,"isha":-0.176},"latitudes":{"sunrise":4.764,"sunset":4.517,"asr":4.524'
    r',"fajr":4.524,"isha":4.524},"asrHours":[18,29,29]},{"lat":5.41667,"lng":101.13333,"fajrSafetyMinutes":-0.05,"s'
    r'unriseSafetyMinutes":-0.69,"dhuhrSafetyMinutes":2.6,"asrSafetyMinutes":1.63,"maghribSafetyMinutes":-1.54,"isha'
    r'SafetyMinutes":1.72,"altitudes":{"sunrise":-0.264,"sunset":-0.797,"fajr":0.397,"isha":0.062},"latitudes":{"sun'
    r'rise":5.039,"sunset":5.213,"asr":5.12,"fajr":5.06,"isha":4.92},"asrHours":[18,29,24],"second":{"asr":{"latitud'
    r'e":6.05,"minutes":-0.97,"keep":"later"},"fajr":{"latitude":5.5,"minutes":0,"keep":"later"},"isha":{"latitude":'
    r'5.63,"minutes":0,"keep":"later"}}},{"lat":4.02219,"lng":101.02083,"fajrSafetyMinutes":1.7,"sunriseSafetyMinute'
    r's":-0.22,"dhuhrSafetyMinutes":3.51,"asrSafetyMinutes":2.09,"maghribSafetyMinutes":2,"ishaSafetyMinutes":1.01,"'
    r'altitudes":{"sunrise":-0.329,"sunset":-0.106,"asr":-0.085,"fajr":0.185,"isha":-0.35},"latitudes":{"sunrise":3.'
    r'76,"sunset":4.2,"asr":4.2,"fajr":4.23,"isha":4.245},"asrHours":[18,29,29]},{"lat":4.85,"lng":100.73333,"fajrSa'
    r'fetyMinutes":1.77,"sunriseSafetyMinutes":-0.75,"dhuhrSafetyMinutes":3.01,"asrSafetyMinutes":1.14,"maghribSafet'
    r'yMinutes":1.99,"ishaSafetyMinutes":1.66,"altitudes":{"sunrise":-0.151,"sunset":0.013,"asr":-0.182,"fajr":0.041'
    r',"isha":-0.064},"latitudes":{"sunrise":5.206,"sunset":5.076,"asr":5.095,"fajr":5.087,"isha":5.076},"asrHours":'
    r'[18,29,29]},{"lat":5.8402,"lng":118.1179,"fajrSafetyMinutes":-0.17,"sunriseSafetyMinutes":-0.99,"dhuhrSafetyMi'
    r'nutes":2.84,"asrSafetyMinutes":1.67,"maghribSafetyMinutes":3.78,"ishaSafetyMinutes":3.31,"altitudes":{"sunrise'
    r'":0.419,"sunset":0.479,"asr":-0.022,"fajr":0.461,"isha":0.366},"latitudes":{"sunrise":5.525,"sunset":5.514,"as'
    r'r":5.514,"fajr":5.54,"isha":5.525},"asrHours":[7,7,4]},{"lat":5.8956,"lng":117.5557,"fajrSafetyMinutes":1.8,"s'
    r'unriseSafetyMinutes":0.83,"dhuhrSafetyMinutes":4.53,"asrSafetyMinutes":3.46,"maghribSafetyMinutes":5.47,"ishaS'
    r'afetyMinutes":5.37,"altitudes":{"sunrise":0.389,"sunset":0.479,"fajr":0.397,"isha":0.454},"latitudes":{"sunris'
    r'e":5.236,"sunset":5.236,"asr":5.221,"fajr":5.262,"isha":5.247},"asrHours":[7,7,4]},{"lat":5.02298,"lng":118.32'
    r'897,"fajrSafetyMinutes":-1.07,"sunriseSafetyMinutes":-2.02,"dhuhrSafetyMinutes":1.69,"asrSafetyMinutes":0.72,"'
    r'maghribSafetyMinutes":2.68,"ishaSafetyMinutes":2.68,"altitudes":{"sunrise":0.389,"sunset":0.491,"asr":0.023,"f'
    r'ajr":0.397,"isha":0.49},"latitudes":{"sunrise":5.035,"sunset":5.027,"asr":5.05,"fajr":5.027,"isha":5.053}},{"l'
    r'at":4.24482,"lng":117.89115,"fajrSafetyMinutes":0.13,"sunriseSafetyMinutes":-0.69,"dhuhrSafetyMinutes":3.13,"a'
    r'srSafetyMinutes":1.99,"maghribSafetyMinutes":3.96,"ishaSafetyMinutes":3.63,"altitudes":{"sunrise":0.419,"sunse'
    r't":0.455,"asr":-0.015,"fajr":0.461,"isha":0.373},"latitudes":{"sunrise":4.438,"sunset":4.438,"asr":4.416,"fajr'
    r'":4.453,"isha":4.446},"asrHours":[7,7,4]},{"lat":6.88732,"lng":116.82364,"fajrSafetyMinutes":-1.64,"sunriseSaf'
    r'etyMinutes":-2.35,"dhuhrSafetyMinutes":1.54,"asrSafetyMinutes":0.29,"maghribSafetyMinutes":2.45,"ishaSafetyMin'
    r'utes":1.87,"altitudes":{"sunrise":0.433,"sunset":0.469,"asr":-0.041,"fajr":0.502,"isha":0.33},"latitudes":{"su'
    r'nrise":6.902,"sunset":6.902,"asr":6.895,"fajr":6.928,"isha":6.917},"asrHours":[7,7,4]},{"lat":5.3378,"lng":116'
    r'.1602,"fajrSafetyMinutes":-1.67,"sunriseSafetyMinutes":-2.53,"dhuhrSafetyMinutes":1.57,"asrSafetyMinutes":0.5,'
    r'"maghribSafetyMinutes":2.4,"ishaSafetyMinutes":2.07,"altitudes":{"sunrise":0.483,"sunset":0.454,"fajr":0.516,"'
    r'isha":0.37},"latitudes":{"sunrise":5.324,"sunset":5.324,"asr":5.305,"isha":5.331},"asrHours":[7,7,4]},{"lat":5'
    r'.07903,"lng":115.54964,"fajrSafetyMinutes":-1.55,"sunriseSafetyMinutes":-2.48,"dhuhrSafetyMinutes":1.57,"asrSa'
    r'fetyMinutes":0.41,"maghribSafetyMinutes":2.33,"ishaSafetyMinutes":2.34,"altitudes":{"sunrise":0.47,"sunset":0.'
    r'436,"asr":-0.022,"fajr":0.487,"isha":0.44},"latitudes":{"sunrise":5.105,"sunset":5.105,"asr":5.098,"fajr":5.12'
    r'3,"isha":5.116},"asrHours":[7,7,4]},{"lat":4.75477,"lng":115.01011,"fajrSafetyMinutes":-0.8,"sunriseSafetyMinu'
    r'tes":-1.41,"dhuhrSafetyMinutes":2.28,"asrSafetyMinutes":1.44,"maghribSafetyMinutes":2.74,"ishaSafetyMinutes":2'
    r'.51,"altitudes":{"sunrise":0.389,"sunset":0.368,"asr":0.055,"fajr":0.471,"isha":0.317},"latitudes":{"sunrise":'
    r'4.785,"sunset":4.796,"asr":4.781,"fajr":4.826,"isha":4.796}},{"lat":4.39928,"lng":113.99163,"fajrSafetyMinutes'
    r'":-0.08,"sunriseSafetyMinutes":-1.44,"dhuhrSafetyMinutes":2.66,"asrSafetyMinutes":1.59,"maghribSafetyMinutes":'
    r'3.53,"ishaSafetyMinutes":3.07,"altitudes":{"sunrise":0.489,"sunset":0.461,"fajr":0.397,"isha":0.351},"latitude'
    r's":{"sunrise":3.895,"sunset":3.895,"asr":3.895,"fajr":3.895,"isha":3.906}},{"lat":3.16667,"lng":113.03333,"faj'
    r'rSafetyMinutes":-0.76,"sunriseSafetyMinutes":-1.6,"dhuhrSafetyMinutes":2.22,"asrSafetyMinutes":1.16,"maghribSa'
    r'fetyMinutes":3,"ishaSafetyMinutes":2.86,"altitudes":{"sunrise":0.426,"sunset":0.438,"fajr":0.46,"isha":0.405},'
    r'"latitudes":{"sunrise":2.897,"sunset":2.897,"asr":2.897,"fajr":2.912,"isha":2.92}},{"lat":2.3,"lng":111.81667,'
    r'"fajrSafetyMinutes":-0.95,"sunriseSafetyMinutes":-2.11,"dhuhrSafetyMinutes":2.03,"asrSafetyMinutes":1.14,"magh'
    r'ribSafetyMinutes":2.82,"ishaSafetyMinutes":2.7,"altitudes":{"sunrise":0.497,"sunset":0.446,"asr":0.042,"fajr":'
    r'0.461,"isha":0.415},"latitudes":{"sunrise":2.841,"sunset":2.841,"asr":2.826,"fajr":2.856,"isha":2.856}},{"lat"'
    r':2.11667,"lng":111.51667,"fajrSafetyMinutes":-0.43,"sunriseSafetyMinutes":-1.34,"dhuhrSafetyMinutes":2.76,"asr'
    r'SafetyMinutes":1.69,"maghribSafetyMinutes":3.46,"ishaSafetyMinutes":3.37,"altitudes":{"sunrise":0.489,"sunset"'
    r':0.424,"fajr":0.509,"isha":0.4},"latitudes":{"sunrise":2.247,"sunset":2.247,"asr":2.24,"fajr":2.251,"isha":2.2'
    r'54}},{"lat":1.24722,"lng":111.45278,"fajrSafetyMinutes":-0.42,"sunriseSafetyMinutes":-1.2,"dhuhrSafetyMinutes"'
    r':2.9,"asrSafetyMinutes":2.14,"maghribSafetyMinutes":3.95,"ishaSafetyMinutes":3.64,"altitudes":{"sunrise":0.489'
    r',"sunset":0.506,"asr":0.07,"fajr":0.538,"isha":0.426},"latitudes":{"sunrise":1.796,"sunset":1.796,"asr":1.789,'
    r'"fajr":1.811,"isha":1.811}},{"lat":1.16667,"lng":110.56667,"fajrSafetyMinutes":-1.15,"sunriseSafetyMinutes":-2'
    r'.17,"dhuhrSafetyMinutes":1.89,"asrSafetyMinutes":0.82,"maghribSafetyMinutes":2.6,"ishaSafetyMinutes":2.37,"alt'
    r'itudes":{"sunrise":0.482,"sunset":0.424,"fajr":0.471,"isha":0.367},"latitudes":{"sunrise":1.478,"sunset":1.478'
    r',"asr":1.478,"fajr":1.493,"isha":1.493}},{"lat":5.3302,"lng":103.1408,"fajrSafetyMinutes":-0.47,"sunriseSafety'
    r'Minutes":-1.6,"dhuhrSafetyMinutes":2.26,"asrSafetyMinutes":1.18,"maghribSafetyMinutes":2.93,"ishaSafetyMinutes'
    r'":2.88,"altitudes":{"sunrise":0.426,"sunset":0.413,"fajr":0.397,"isha":0.4},"latitudes":{"sunrise":5.271,"suns'
    r'et":5.267,"asr":5.249,"fajr":5.282,"isha":5.282}},{"lat":5.7336,"lng":102.4897,"fajrSafetyMinutes":-1.21,"sunr'
    r'iseSafetyMinutes":-2.18,"dhuhrSafetyMinutes":1.86,"asrSafetyMinutes":0.79,"maghribSafetyMinutes":2.44,"ishaSaf'
    r'etyMinutes":2.25,"altitudes":{"sunrise":0.47,"sunset":0.394,"fajr":0.476,"isha":0.347},"latitudes":{"sunrise":'
    r'5.441,"sunset":5.441,"asr":5.411,"fajr":5.456,"isha":5.445},"asrHours":[8,8,5]},{"lat":5.0829,"lng":103.0857,"'
    r'fajrSafetyMinutes":0.85,"sunriseSafetyMinutes":-0.23,"dhuhrSafetyMinutes":3.78,"asrSafetyMinutes":2.71,"maghri'
    r'bSafetyMinutes":4.53,"ishaSafetyMinutes":4.44,"altitudes":{"sunrise":0.463,"sunset":0.436,"fajr":0.442,"isha":'
    r'0.411},"latitudes":{"sunrise":5.021,"sunset":5.021,"asr":4.999,"fajr":5.04,"isha":5.032},"asrHours":[8,8,5]},{'
    r'"lat":4.25,"lng":103.41667,"fajrSafetyMinutes":0.91,"sunriseSafetyMinutes":-0.25,"dhuhrSafetyMinutes":3.76,"as'
    r'rSafetyMinutes":2.95,"maghribSafetyMinutes":4.5,"ishaSafetyMinutes":4.34,"altitudes":{"sunrise":0.466,"sunset"'
    r':0.432,"asr":0.06,"fajr":0.427,"isha":0.392},"latitudes":{"sunrise":4.524,"sunset":4.517,"asr":4.509,"fajr":4.'
    r'539,"isha":4.524}},{"lat":6.4414,"lng":100.19862,"fajrSafetyMinutes":0.08,"sunriseSafetyMinutes":-3.07,"dhuhrS'
    r'afetyMinutes":1.9,"asrSafetyMinutes":0.89,"maghribSafetyMinutes":2.5,"ishaSafetyMinutes":1.89,"altitudes":{"su'
    r'nrise":0.457,"sunset":0.398,"fajr":0.182,"isha":0.248},"latitudes":{"sunrise":6.471},"asrHours":[5,8,5]},{"lat'
    r'":3.1412,"lng":101.68653,"fajrSafetyMinutes":-0.06,"sunriseSafetyMinutes":0.38,"dhuhrSafetyMinutes":2.58,"asrS'
    r'afetyMinutes":1.51,"maghribSafetyMinutes":0.95,"ishaSafetyMinutes":0.25,"altitudes":{"sunrise":-0.295,"sunset"'
    r':-0.139,"fajr":0.149,"isha":-0.304},"latitudes":{"sunrise":3.116,"sunset":3.164,"asr":3.164,"fajr":3.164,"isha'
    r'":3.157},"asrHours":[5,8,8]},{"lat":3.15,"lng":101.53333,"fajrSafetyMinutes":-1.28,"sunriseSafetyMinutes":-3.6'
    r'4,"dhuhrSafetyMinutes":2.37,"asrSafetyMinutes":1.31,"maghribSafetyMinutes":0.52,"ishaSafetyMinutes":0,"altitud'
    r'es":{"sunrise":0.389,"sunset":-0.198,"fajr":0.397,"isha":-0.319},"latitudes":{"sunrise":3.33,"sunset":3.735,"a'
    r'sr":3.72,"fajr":3.724,"isha":3.72},"second":{"sunrise":{"latitude":3.89,"minutes":0,"keep":"later"}},"asrHours'
    r'":[5,8,5]},{"lat":3.31667,"lng":101.4,"fajrSafetyMinutes":-1.29,"sunriseSafetyMinutes":-4.31,"dhuhrSafetyMinut'
    r'es":1.42,"asrSafetyMinutes":0.16,"maghribSafetyMinutes":-0.62,"ishaSafetyMinutes":-0.56,"altitudes":{"sunrise"'
    r':0.389,"sunset":-0.236,"asr":-0.052,"fajr":0.168,"isha":-0.219},"latitudes":{"sunrise":3,"sunset":3.325,"asr":'
    r'3.325,"fajr":3.336,"isha":3.325},"second":{"sunrise":{"latitude":3.72,"minutes":0,"keep":"later"}}},{"lat":3.1'
    r'3333,"lng":101.38333,"fajrSafetyMinutes":-1.28,"sunriseSafetyMinutes":-3.9,"dhuhrSafetyMinutes":1.36,"asrSafet'
    r'yMinutes":0.5,"maghribSafetyMinutes":-0.13,"ishaSafetyMinutes":-1,"altitudes":{"sunrise":0.389,"sunset":-0.109'
    r',"asr":0.045,"fajr":0.152,"isha":-0.312},"latitudes":{"sunrise":2.74,"sunset":3.163,"asr":3.163,"fajr":3.163,"'
    r'isha":3.156},"second":{"sunrise":{"latitude":3.45,"minutes":0,"keep":"later"}},"asrHours":[5,8,8]},{"lat":5.28'
    r'028,"lng":115.2475,"fajrSafetyMinutes":-0.94,"sunriseSafetyMinutes":-2.51,"dhuhrSafetyMinutes":2,"asrSafetyMin'
    r'utes":0.94,"maghribSafetyMinutes":2.68,"ishaSafetyMinutes":2.86,"altitudes":{"sunrise":0.389,"sunset":0.416,"f'
    r'ajr":0.446,"isha":0.455},"latitudes":{"sunrise":5.31,"sunset":5.261,"asr":5.254}},{"lat":5.58822,"lng":100.370'
    r'85,"fajrSafetyMinutes":-1.83,"sunriseSafetyMinutes":-3.04,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":1.07,"m'
    r'aghribSafetyMinutes":1.59,"noonWave":{"minutes":-0.3,"from":180,"to":272,"all":true},"altitudes":{"sunrise":0.'
    r'303,"sunset":0.087,"asr":-0.03,"fajr":0.725,"isha":0.007},"latitudes":{"sunrise":6.261,"sunset":6.21,"asr":6.2'
    r'1,"fajr":6.34,"isha":6.225},"asrHours":[0,0,8],"monthly":{"lat":6.12104,"lng":100.36014,"latitudes":{"fajr":5.'
    r'48,"sunrise":5.81,"asr":5.41,"sunset":5.51,"isha":5.56},"minutes":{"fajr":-0.3,"sunrise":-0.34,"dhuhr":-1,"asr'
    r'":-0.22,"maghrib":-0.4,"isha":-0.34}}},{"lat":5.6,"lng":100.65,"fajrSafetyMinutes":-1.83,"sunriseSafetyMinutes'
    r'":-3.04,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":1.07,"maghribSafetyMinutes":1.59,"noonWave":{"minutes":-0'
    r'.3,"from":180,"to":272,"all":true},"altitudes":{"sunrise":0.303,"sunset":0.087,"asr":-0.03,"fajr":0.725,"isha"'
    r':0.007},"latitudes":{"sunrise":6.261,"sunset":6.21,"asr":6.21,"fajr":6.34,"isha":6.225},"asrHours":[0,0,8],"mo'
    r'nthly":{"lat":6.12104,"lng":100.36014,"latitudes":{"fajr":5.35,"sunrise":5.9,"asr":5.37,"sunset":5.44,"isha":5'
    r'.47},"minutes":{"fajr":-1.46,"sunrise":-1.82,"dhuhr":-2,"asr":-1.48,"maghrib":-1.52,"isha":-1.48}}},{"lat":5.3'
    r'6499,"lng":100.56177,"fajrSafetyMinutes":-1.83,"sunriseSafetyMinutes":-3.04,"dhuhrSafetyMinutes":2.27,"asrSafe'
    r'tyMinutes":1.07,"maghribSafetyMinutes":1.59,"noonWave":{"minutes":-0.3,"from":180,"to":272,"all":true},"altitu'
    r'des":{"sunrise":0.303,"sunset":0.087,"asr":-0.03,"fajr":0.725,"isha":0.007},"latitudes":{"sunrise":6.261,"suns'
    r'et":6.21,"asr":6.21,"fajr":6.34,"isha":6.225},"asrHours":[0,0,8],"monthly":{"lat":6.12104,"lng":100.36014,"lat'
    r'itudes":{"fajr":5.15,"sunrise":5.24,"asr":5.08,"sunset":5.12,"isha":5.17},"minutes":{"fajr":-0.9,"sunrise":-0.'
    r'9,"dhuhr":-1,"asr":-0.84,"maghrib":-0.84,"isha":-0.74}}},{"lat":6.32649,"lng":99.8432,"fajrSafetyMinutes":-1.8'
    r'3,"sunriseSafetyMinutes":-3.04,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":1.07,"maghribSafetyMinutes":1.59,"'
    r'noonWave":{"minutes":-0.3,"from":180,"to":272,"all":true},"altitudes":{"sunrise":0.303,"sunset":0.087,"asr":-0'
    r'.03,"fajr":0.725,"isha":0.007},"latitudes":{"sunrise":6.261,"sunset":6.21,"asr":6.21,"fajr":6.34,"isha":6.225}'
    r',"asrHours":[0,0,8],"monthly":{"lat":6.12104,"lng":100.36014,"latitudes":{"fajr":6.36,"sunrise":6.12,"asr":6.5'
    r'2,"sunset":6.37,"isha":6.37},"minutes":{"fajr":2.28,"sunrise":3,"dhuhr":2,"asr":2.24,"maghrib":2.26,"isha":2.2'
    r'}}}],"atTown":true}}]},"jordan":{"name":"Ministry of Awqaf, Islamic Affairs and Holy Places (Jordan)","country'
    r'":"JO","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"sunriseSafetyMinutes":-2,"asrSafetyMinutes":1,"'
    r'maghribSafetyMinutes":2,"ishaSafetyMinutes":1,"rounding":"safe","elevationCorrection":true,"roundings":{},"ste'
    r'ps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"sunriseSafetyMinutes":-1.61,"asrSafetyMinutes":1.02,"maghrib'
    r'SafetyMinutes":1.77,"ishaSafetyMinutes":-0.6,"rounding":"nearest","elevationCorrection":true,"sunAt":{"sunrise'
    r'":{"formula":"brief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr'
    r'":{"formula":"brief"},"isha":{"formula":"brief"}},"dhuhrSafetyMinutes":0.4,"altitudes":{"asr":0.08,"fajr":-0.1'
    r'55,"isha":-0.205},"asrShadow":"noon","fajrSafetyMinutes":0.41,"roundings":{"sunset":"safe"},"steps":[],"ruleMa'
    r'rgins":{"isha":1},"towns":[{"lat":31.95,"lng":35.93,"sunriseSafetyMinutes":-0.28,"asrSafetyMinutes":0.31,"magh'
    r'ribSafetyMinutes":0.01,"ishaSafetyMinutes":0.39,"altitudes":{"sunrise":-0.281,"sunset":-0.36,"asr":-0.041},"fa'
    r'jrSafetyMinutes":-0.28,"latitudes":{"sunrise":32.02,"sunset":32.013,"asr":32.02,"fajr":32.02,"isha":32.02}}],"'
    r'atTown":true}}]},"karachi":{"name":"University of Islamic Sciences, Karachi","country":null,"versions":[{"caut'
    r'ious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"roundings":{},"steps":[]}}]},"kazakhstan":{"name":"Sp'
    r'iritual Administration of Muslims of Kazakhstan","country":"KZ","highLatitude":"angle-based","versions":[{"cau'
    r'tious":{"fajrAngle":15,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-5,"dhuh'
    r'rSafetyMinutes":5,"asrSafetyMinutes":5,"maghribSafetyMinutes":5,"ishaSafetyMinutes":0,"rounding":"safe","sunri'
    r'seAltitude":-0.833,"roundings":{},"steps":[{"kind":"angle_based","prayers":"both"}]},"closest":{"fajrAngle":15'
    r',"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-3,"dhuhrSafetyMinutes":3,"asr'
    r'SafetyMinutes":3,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,'
    r'"north":{"latitude":48,"minutes":2},"sunAt":{"sunrise":{"local":6,"formula":"brief"},"sunset":{"local":18,"for'
    r'mula":"brief"},"dhuhr":{"local":12,"formula":"brief"},"asr":{"local":13,"formula":"brief"},"fajr":{"local":5,"'
    r'formula":"brief"},"isha":{"local":18,"formula":"brief"}},"roundings":{"sunset":"safe"},"steps":[{"kind":"angle'
    r'_based","prayers":"both"}],"ruleMargins":{"fajr":0,"isha":0}}}]},"kemenag":{"name":"Kementerian Agama Republik'
    r' Indonesia","country":"ID","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"maghribMinutes":0,"fajrSafe'
    r'tyMinutes":3,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":4,"asrSafetyMinutes":3,"maghribSafetyMinutes":2,"i'
    r'shaSafetyMinutes":3,"rounding":"safe","sunriseAltitude":-1,"roundings":{},"steps":[]},"closest":{"fajrAngle":2'
    r'0,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":2.54,"sunriseSafetyMinutes":-2.46,"dhuhrSafetyMinutes"'
    r':3.45,"asrSafetyMinutes":2.4,"maghribSafetyMinutes":2.34,"ishaSafetyMinutes":2.37,"rounding":"nearest","sunris'
    r'eAltitude":-1,"sunAt":{"sunrise":{"utc":0},"sunset":{"utc":0},"dhuhr":{"utc":0},"asr":{"utc":0},"fajr":{"utc":'
    r'0},"isha":{"utc":0}},"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":3,"isha":3}}}]},"kuwait":{'
    r'"name":"Ministry of Awqaf and Islamic Affairs (Kuwait)","country":"KW","versions":[{"cautious":{"fajrAngle":18'
    r',"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"maghribSafetyMinutes":1,'
    r'"ishaSafetyMinutes":1,"rounding":"safe","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.5,'
    r'"maghribMinutes":0,"fajrSafetyMinutes":-1.4,"sunriseSafetyMinutes":-0.23,"maghribSafetyMinutes":-1.2,"ishaSafe'
    r'tyMinutes":-0.05,"rounding":"nearest","year":1949,"sunAt":{"sunrise":{"utc":0},"sunset":{"utc":0},"dhuhr":{"ut'
    r'c":0},"asr":{"utc":0},"fajr":{"utc":0},"isha":{"utc":0}},"altitudes":{"sunset":-0.21,"asr":-0.125,"fajr":0.27}'
    r',"dhuhrSafetyMinutes":-0.11,"asrSafetyMinutes":-0.77,"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"'
    r'fajr":1,"isha":1}}}]},"libya-awqaf":{"name":"General Authority of Awqaf and Islamic Affairs (Libya)","country"'
    r':"LY","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":-2,"sunr'
    r'iseSafetyMinutes":-2,"dhuhrSafetyMinutes":4,"maghribSafetyMinutes":5,"ishaSafetyMinutes":5,"rounding":"nearest'
    r'","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes"'
    r':-5.24,"sunriseSafetyMinutes":-3.59,"dhuhrSafetyMinutes":3.17,"maghribSafetyMinutes":1.98,"ishaSafetyMinutes":'
    r'2.03,"rounding":"nearest","year":1954,"sunAt":{"sunrise":{"utc":22,"equation":"noon"},"sunset":{"utc":22,"equa'
    r'tion":"noon"},"dhuhr":{"utc":22},"asr":{"utc":22,"equation":"noon"},"fajr":{"utc":22,"equation":"noon"},"isha"'
    r':{"utc":22,"equation":"noon"}},"altitudes":{"sunrise":0.525,"sunset":-0.22,"asr":-0.06,"fajr":0.515,"isha":-0.'
    r'28},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrSafetyMinutes":-0.98,"roundings":{},"steps":[],"ruleMarg'
    r'ins":{"fajr":-2,"isha":5}}}]},"mjc":{"name":"Muslim Judicial Council (Cape Town)","country":"ZA","versions":[{'
    r'"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"d'
    r'huhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMinutes":0,"ishaSafetyMinutes":0,"rounding":"nearest",'
    r'"sunriseAltitude":-0.833,"elevationCorrection":false,"sunPosition":"instant","roundings":{},"steps":[]},"close'
    r'st":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0,"dhuhr'
    r'SafetyMinutes":0.04,"asrSafetyMinutes":-0.49,"maghribSafetyMinutes":-0.04,"ishaSafetyMinutes":-0.12,"rounding"'
    r':"nearest","sunriseAltitude":-0.833,"elevationCorrection":false,"sunPosition":"instant","roundings":{},"steps"'
    r':[],"ruleMargins":{"fajr":0,"isha":0}}}]},"moonsighting-committee":{"name":"Moonsighting Committee Worldwide",'
    r'"country":null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"dhuhrSafetyMinutes":'
    r'5,"maghribSafetyMinutes":3,"rounding":"safe","seasonalRule":"moonsighting_committee","shafaq":"general","sunri'
    r'seAltitude":-0.833,"elevationCorrection":false,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle'
    r'":18,"maghribMinutes":0,"dhuhrSafetyMinutes":4.98,"maghribSafetyMinutes":3,"rounding":"nearest","seasonalRule"'
    r':"moonsighting_committee","shafaq":"general","sunriseAltitude":-0.833,"elevationCorrection":false,"sunAt":{"su'
    r'nrise":{"local":6,"formula":"brief"},"sunset":{"local":18,"formula":"brief"},"dhuhr":{"local":12,"formula":"br'
    r'ief"},"asr":{"local":13,"formula":"brief"},"fajr":{"local":5,"formula":"brief"},"isha":{"local":18,"formula":"'
    r'brief"}},"sunriseSafetyMinutes":0,"asrSafetyMinutes":0,"fajrSafetyMinutes":0,"ishaSafetyMinutes":0,"roundings"'
    r':{"sunset":"safe"},"steps":[],"ruleMargins":{}}}]},"morocco":{"name":"Ministry of Habous and Islamic Affairs ('
    r'Morocco)","country":"MA","versions":[{"cautious":{"fajrAngle":19,"ishaAngle":17,"maghribMinutes":0,"fajrSafety'
    r'Minutes":0,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":6,"asrSafetyMinutes":1,"maghribSafetyMinutes":3,"ish'
    r'aSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":true,"roundings":{},"ste'
    r'ps":[]},"closest":{"fajrAngle":19,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":-0.24,"sunriseSafetyMi'
    r'nutes":0.19,"dhuhrSafetyMinutes":5.1,"asrSafetyMinutes":-0.03,"maghribSafetyMinutes":-0.46,"ishaSafetyMinutes"'
    r':0.08,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":true,"sunAt":{"sunrise":{"formula":"'
    r'brief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"formula":"'
    r'brief"},"isha":{"formula":"brief"}},"altitudes":{"sunrise":-0.375,"sunset":-0.6,"asr":-0.035,"fajr":-0.03},"ro'
    r'undings":{},"steps":[],"ruleMargins":{"fajr":0,"isha":1},"towns":[{"lat":34.01325,"lng":-6.83255,"fajrSafetyMi'
    r'nutes":-0.22,"sunriseSafetyMinutes":-0.96,"dhuhrSafetyMinutes":5.08,"asrSafetyMinutes":-0.11,"maghribSafetyMin'
    r'utes":1.91,"ishaSafetyMinutes":-0.03,"altitudes":{"sunrise":-0.151,"sunset":-0.175,"asr":-0.045,"fajr":-0.034,'
    r'"isha":-0.019}},{"lat":31.63416,"lng":-7.99994,"fajrSafetyMinutes":-0.34,"sunriseSafetyMinutes":0.01,"dhuhrSaf'
    r'etyMinutes":5.14,"asrSafetyMinutes":-0.08,"maghribSafetyMinutes":1.88,"ishaSafetyMinutes":0.14,"altitudes":{"s'
    r'unrise":-0.27,"sunset":-0.083,"asr":-0.045}},{"lat":23.68477,"lng":-15.95798,"fajrSafetyMinutes":-0.37,"sunris'
    r'eSafetyMinutes":-1.29,"asrSafetyMinutes":-0.09,"maghribSafetyMinutes":1.27,"ishaSafetyMinutes":0.09,"altitudes'
    r'":{"sunrise":0.396,"sunset":0.136,"asr":-0.045}},{"lat":27.1418,"lng":-13.18797,"fajrSafetyMinutes":-0.32,"sun'
    r'riseSafetyMinutes":-0.08,"dhuhrSafetyMinutes":5.18,"asrSafetyMinutes":-0.43,"maghribSafetyMinutes":2.26,"ishaS'
    r'afetyMinutes":0.18,"altitudes":{"sunrise":0.229,"sunset":0.406,"asr":-0.115}},{"lat":35.76727,"lng":-5.79975,"'
    r'fajrSafetyMinutes":-0.42,"sunriseSafetyMinutes":-0.2,"dhuhrSafetyMinutes":5.06,"asrSafetyMinutes":-0.12,"maghr'
    r'ibSafetyMinutes":1.89,"ishaSafetyMinutes":0.06,"altitudes":{"sunset":0.136,"asr":-0.045}}],"atTown":true}}]},"'
    r'muftiyat-kg":{"name":"Spiritual Administration of Muslims of Kyrgyzstan (Muftiyat)","country":"KG","versions":'
    r'[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":7,"sunriseSafetyMinutes":-1,"asrSafetyMinutes":2,'
    r'"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle"'
    r':16,"maghribMinutes":7,"sunriseSafetyMinutes":-1,"asrSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-'
    r'0.833,"roundings":{},"steps":[],"ruleMargins":{}}}]},"muhammadiyah":{"name":"Muhammadiyah","country":"ID","ver'
    r'sions":[{"until":"2021-03-24","cautious":{"fajrAngle":20,"ishaAngle":18,"roundings":{},"steps":[]}},{"from":"2'
    r'021-03-24","cautious":{"fajrAngle":18,"ishaAngle":18,"roundings":{},"steps":[]}}]},"muis":{"name":"Majlis Ugam'
    r'a Islam Singapura (MUIS)","country":"SG","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"fajrSafetyMin'
    r'utes":1,"dhuhrSafetyMinutes":2,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding":'
    r'"safe","roundings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngle":18,"fajrSafetyMinutes":1.17,"dhuhrSafe'
    r'tyMinutes":1.7,"asrSafetyMinutes":0.64,"maghribSafetyMinutes":0.65,"ishaSafetyMinutes":0.64,"rounding":"neares'
    r't","maghribRamadanMinutes":1,"sunAt":{"sunrise":{"utc":30,"formula":"brief"},"sunset":{"utc":30,"formula":"bri'
    r'ef"},"dhuhr":{"utc":30,"formula":"brief"},"asr":{"utc":30,"formula":"brief"},"fajr":{"utc":30,"formula":"brief'
    r'"},"isha":{"utc":30,"formula":"brief"}},"altitudes":{"sunrise":0.055,"fajr":-0.135},"sunriseSafetyMinutes":0.4'
    r'3,"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":1,"isha":1},"towns":[{"lat":1.28967,"lng":103'
    r'.85007,"fajrSafetyMinutes":0.63,"maghribSafetyMinutes":0.63,"altitudes":{"sunrise":-0.041},"sunriseSafetyMinut'
    r'es":0.8,"latitudes":{"sunrise":1.264,"sunset":1.264,"asr":1.279,"fajr":1.264,"isha":1.275}}],"atTown":true}}]}'
    r',"mwl":{"name":"Muslim World League","country":null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"ma'
    r'ghribMinutes":0,"roundings":{},"steps":[]}}]},"oman-mara":{"name":"Ministry of Endowments and Religious Affair'
    r's (Oman)","country":"OM","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafety'
    r'Minutes":1,"dhuhrSafetyMinutes":6,"asrSafetyMinutes":6,"maghribSafetyMinutes":6,"ishaSafetyMinutes":1,"roundin'
    r'g":"nearest","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafet'
    r'yMinutes":0.43,"dhuhrSafetyMinutes":5.41,"asrSafetyMinutes":5.39,"maghribSafetyMinutes":5.4,"ishaSafetyMinutes'
    r'":0.4,"rounding":"nearest","sunAt":{"sunrise":{"utc":0,"formula":"brief"},"sunset":{"utc":0,"formula":"brief"}'
    r',"dhuhr":{"utc":0,"formula":"brief"},"asr":{"utc":0,"formula":"brief"},"fajr":{"utc":0,"formula":"brief"},"ish'
    r'a":{"utc":0,"formula":"brief"}},"sunriseSafetyMinutes":0.41,"roundings":{},"steps":[],"ruleMargins":{"fajr":1,'
    r'"isha":1}}}]},"qatar":{"name":"Qatar Calendar House","country":"QA","versions":[{"cautious":{"fajrAngle":18,"i'
    r'shaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":-1,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":1,"asrS'
    r'afetyMinutes":1,"maghribSafetyMinutes":2,"ishaSafetyMinutes":2,"rounding":"safe","sunPosition":"instant","roun'
    r'dings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":-1.14,'
    r'"sunriseSafetyMinutes":-0.08,"dhuhrSafetyMinutes":0.96,"asrSafetyMinutes":0.24,"maghribSafetyMinutes":5.46,"is'
    r'haSafetyMinutes":5.46,"rounding":"nearest","sunPosition":"instant","altitudes":{"sunset":0.725,"asr":-0.145},"'
    r'roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":-1,"isha":2}}}]},"qmi-azerbaijan":{"name":"Cauca'
    r'sus Muslims Board (Azerbaijan)","country":"AZ","versions":[{"cautious":{"fajrAngle":16,"ishaAngle":15,"maghrib'
    r'Angle":3.5,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghri'
    r'bSafetyMinutes":1,"ishaSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":['
    r']},"closest":{"fajrAngle":16,"ishaAngle":15,"maghribAngle":3.5,"fajrSafetyMinutes":0.51,"sunriseSafetyMinutes"'
    r':0.09,"dhuhrSafetyMinutes":0.03,"asrSafetyMinutes":0.5,"maghribSafetyMinutes":-0.57,"ishaSafetyMinutes":-0.16,'
    r'"rounding":"nearest","sunriseAltitude":-0.833,"year":2016,"sunAt":{"sunrise":{"local":12,"formula":"exact","eq'
    r'uation":"noon"},"maghrib":{"utc":20,"formula":"exact"},"dhuhr":{"utc":20,"formula":"exact"},"asr":{"utc":20,"f'
    r'ormula":"exact"},"fajr":{"utc":8,"formula":"exact","equation":"noon"},"isha":{"local":24,"formula":"brief"}},"'
    r'altitudes":{"maghrib":-0.115,"asr":0.075,"fajr":-0.08,"isha":-0.04},"noonWave":{"minutes":-0.2,"from":180,"to"'
    r':360,"phase":45},"roundings":{},"steps":[],"ruleMargins":{"fajr":1,"isha":1},"towns":[{"lat":40.37767,"lng":49'
    r'.89201,"fajrSafetyMinutes":0.07,"sunriseSafetyMinutes":0.06,"asrSafetyMinutes":0.07,"maghribSafetyMinutes":0.0'
    r'5,"ishaSafetyMinutes":0.09,"altitudes":{"fajr":-0.007},"latitudes":{"sunrise":40.408,"maghrib":40.408,"asr":40'
    r'.419,"fajr":40.408,"isha":40.408}}],"atTown":true}}]},"tatarstan":{"name":"Spiritual Administration of Muslims'
    r' of the Republic of Tatarstan","country":"RU","highLatitude":"tatarstan","versions":[{"cautious":{"fajrAngle":'
    r'18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"a'
    r'srSafetyMinutes":2,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.83'
    r'3,"sunPosition":"instant","roundings":{},"steps":[{"kind":"fixed_minutes","anchor":"sunrise","minutes":-120,"p'
    r'rayers":"fajr"},{"kind":"fixed_minutes","anchor":"sunset","minutes":90,"triggerAngle":18,"prayers":"isha"}]},"'
    r'closest":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":-0.58,"sunriseSafetyMinutes":0.'
    r'39,"dhuhrSafetyMinutes":0.5,"asrSafetyMinutes":0.14,"maghribSafetyMinutes":0.51,"ishaSafetyMinutes":0.49,"roun'
    r'ding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact"},"sunse'
    r't":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"formula":"exact"},"fajr":{"formula":"exact"},"isha"'
    r':{"formula":"exact"}},"altitudes":{"sunset":-0.01,"asr":-0.09,"fajr":0.01},"asrShadow":"noon","roundings":{},"'
    r'steps":[{"kind":"fixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"},{"kind":"fixed_minutes","a'
    r'nchor":"sunset","minutes":90,"triggerAngle":17.9,"prayers":"isha"}],"ruleMargins":{"fajr":1,"isha":1},"towns":'
    r'[{"lat":55.78874,"lng":49.12214,"sunriseSafetyMinutes":0.43,"dhuhrSafetyMinutes":0.48,"asrSafetyMinutes":0.2,"'
    r'maghribSafetyMinutes":0.42,"ishaSafetyMinutes":0.43,"altitudes":{"sunrise":-0.011,"sunset":-0.026,"asr":-0.081'
    r',"fajr":0.011,"isha":-0.007},"latitudes":{"sunrise":55.778,"sunset":55.778,"asr":55.778,"fajr":55.786,"isha":5'
    r'5.778}},{"lat":54.85821,"lng":53.08006,"fajrSafetyMinutes":-0.49,"sunriseSafetyMinutes":0.51,"ishaSafetyMinute'
    r's":0.51,"altitudes":{"sunrise":-0.011,"sunset":-0.011,"isha":0.004,"asr":-0.09},"latitudes":{"sunset":54.854,"'
    r'fajr":54.862,"isha":54.869}},{"lat":54.5378,"lng":52.7985,"fajrSafetyMinutes":-0.43,"sunriseSafetyMinutes":0.5'
    r'6,"dhuhrSafetyMinutes":0.51,"maghribSafetyMinutes":0.45,"ishaSafetyMinutes":0.44,"altitudes":{"sunrise":-0.011'
    r',"sunset":-0.011,"fajr":-0.007,"isha":-0.007,"asr":-0.09},"latitudes":{"sunrise":54.534,"sunset":54.53,"fajr":'
    r'54.534,"isha":54.534}},{"lat":55.72792,"lng":53.1022,"fajrSafetyMinutes":-0.57,"sunriseSafetyMinutes":0.43,"dh'
    r'uhrSafetyMinutes":0.47,"ishaSafetyMinutes":0.51,"altitudes":{"sunrise":-0.011,"sunset":-0.011,"fajr":0.008,"is'
    r'ha":0.008,"asr":-0.09},"latitudes":{"sunrise":55.721,"sunset":55.721,"fajr":55.729,"isha":55.725}}],"atTown":t'
    r'rue}}]},"tunisia":{"name":"Institut National de la M\u00e9t\u00e9orologie (Tunisia)","country":"TN","versions":[{"cautio'
    r'us":{"fajrAngle":18,"ishaAngle":18,"dhuhrSafetyMinutes":8,"asrSafetyMinutes":1,"maghribSafetyMinutes":5,"ishaS'
    r'afetyMinutes":4,"rounding":"nearest","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"dhuh'
    r'rSafetyMinutes":7,"asrSafetyMinutes":0,"maghribSafetyMinutes":2.53,"ishaSafetyMinutes":0.21,"rounding":"neares'
    r't","altitudes":{"sunset":-0.07,"fajr":-0.115,"isha":-0.13},"sunAt":{"dhuhr":{"utc":0},"asr":{"utc":0}},"fajrSa'
    r'fetyMinutes":-0.29,"roundings":{},"steps":[],"ruleMargins":{"isha":2},"towns":[{"lat":36.8,"lng":10.183,"maghr'
    r'ibSafetyMinutes":1.61,"ishaSafetyMinutes":-0.01,"altitudes":{"sunset":-0.164,"fajr":-0.097,"isha":-0.1},"fajrS'
    r'afetyMinutes":0.03,"latitudes":{"sunset":36.796}},{"lat":33.924,"lng":8.131,"maghribSafetyMinutes":1.88,"ishaS'
    r'afetyMinutes":0.03,"altitudes":{"sunset":-0.235,"fajr":-0.245,"isha":-0.211},"fajrSafetyMinutes":0.17},{"lat":'
    r'37.276,"lng":9.873,"maghribSafetyMinutes":2.02,"ishaSafetyMinutes":0.01,"altitudes":{"sunset":-0.164,"fajr":-0'
    r'.156,"isha":-0.166},"fajrSafetyMinutes":-0.05},{"lat":32.933,"lng":10.45,"dhuhrSafetyMinutes":7.01,"maghribSaf'
    r'etyMinutes":1.94,"ishaSafetyMinutes":0.06,"altitudes":{"sunset":-0.505,"fajr":-0.482,"isha":-0.485},"fajrSafet'
    r'yMinutes":-0.06,"latitudes":{"fajr":32.941}}],"atTown":true}}]},"umm-al-qura":{"name":"Umm al-Qura (Saudi Arab'
    r'ia)","country":"SA","versions":[{"until":"2008-12-29","cautious":{"fajrAngle":19,"roundings":{},"steps":[]},"c'
    r'losest":{"fajrAngle":19,"rounding":"nearest","roundings":{},"steps":[],"ruleMargins":{}}},{"from":"2008-12-29"'
    r',"cautious":{"fajrAngle":18.5,"ishaMinutes":90,"ishaRamadanMinutes":120,"maghribMinutes":0,"fajrSafetyMinutes"'
    r':1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyM'
    r'inutes":1,"rounding":"safe","sunriseAltitude":-0.833,"sunPosition":"instant","roundings":{},"steps":[]},"close'
    r'st":{"fajrAngle":18.5,"ishaMinutes":90,"ishaRamadanMinutes":120,"maghribMinutes":0,"fajrSafetyMinutes":0.51,"s'
    r'unriseSafetyMinutes":-0.55,"dhuhrSafetyMinutes":0.51,"asrSafetyMinutes":0.51,"maghribSafetyMinutes":0.51,"isha'
    r'SafetyMinutes":0.51,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{'
    r'"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"utc":21,"formula":"exact",'
    r'"equation":"noon"},"fajr":{"utc":21,"formula":"exact","equation":"noon"},"isha":{"formula":"exact"}},"altitude'
    r's":{"sunrise":0.015},"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":1,"isha":1}}}]},"uoif":{"n'
    r'ame":"UOIF (Musulmans de France)","country":"FR","versions":[{"cautious":{"fajrAngle":12,"ishaAngle":12,"maghr'
    r'ibMinutes":0,"fajrSafetyMinutes":-5,"dhuhrSafetyMinutes":5,"maghribSafetyMinutes":5,"roundings":{},"steps":[]}'
    r'}]},"uzbekistan":{"name":"Muslims Board of Uzbekistan","country":"UZ","versions":[{"until":"2025-06-26","cauti'
    r'ous":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dh'
    r'uhrSafetyMinutes":5,"asrSafetyMinutes":0,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"nearest","'
    r'sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinute'
    r's":0,"fajrSafetyMinutes":0.54,"sunriseSafetyMinutes":0.44,"dhuhrSafetyMinutes":4.92,"asrSafetyMinutes":-0.05,"'
    r'maghribSafetyMinutes":2.39,"ishaSafetyMinutes":-0.56,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"s'
    r'unrise":{"local":6},"sunset":{"local":18},"dhuhr":{"local":12},"asr":{"local":13},"fajr":{"local":5},"isha":{"'
    r'local":18}},"altitudes":{"sunrise":-0.11,"sunset":-0.09,"asr":0.02,"fajr":0.04},"roundings":{},"steps":[],"rul'
    r'eMargins":{"fajr":1,"isha":0}}},{"from":"2025-06-26","cautious":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMin'
    r'utes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":0,"maghribSa'
    r'fetyMinutes":4,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},'
    r'"closest":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":0.31,"sunriseSafetyMinutes'
    r'":0.73,"dhuhrSafetyMinutes":4.9,"asrSafetyMinutes":-0.17,"maghribSafetyMinutes":3.79,"ishaSafetyMinutes":-0.43'
    r',"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"local":6},"sunset":{"local":18},"dhuhr":{"'
    r'local":12},"asr":{"local":13},"fajr":{"local":5},"isha":{"local":18}},"altitudes":{"sunrise":-0.14,"fajr":0.07'
    r'5,"isha":0.03},"roundings":{},"steps":[],"ruleMargins":{"fajr":1,"isha":0}}}]},"wifaq-ul-ulama":{"name":"Wifaq'
    r' ul Ulama","country":"GB","highLatitude":"wifaq-ul-ulama","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":'
    r'15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":4,"asrSafetyMinutes"'
    r':1,"maghribSafetyMinutes":5,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"s'
    r'teps":[{"kind":"night_fraction","fraction":0.14285714285714285,"prayers":"isha"},{"kind":"night_fraction","fra'
    r'ction":0.496,"prayers":"fajr"}]},"closest":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinute'
    r's":-0.07,"sunriseSafetyMinutes":-0.1,"dhuhrSafetyMinutes":3.9,"asrSafetyMinutes":-0.06,"maghribSafetyMinutes":'
    r'4.9,"ishaSafetyMinutes":-0.09,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"formula":"bri'
    r'ef"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"local":24,"formula":"exact"},"fajr":{"fo'
    r'rmula":"brief"},"isha":{"formula":"brief"}},"roundings":{"sunset":"safe"},"steps":[{"kind":"night_fraction","f'
    r'raction":0.14285714285714285,"night":"coming","prayers":"isha"},{"kind":"night_fraction","fraction":0.5,"night'
    r'":"coming","prayers":"fajr"}],"ruleMargins":{"fajr":0,"isha":0},"towns":[{"lat":51.50853,"lng":-0.12574,"asrSa'
    r'fetyMinutes":0.7,"ishaSafetyMinutes":-0.1,"altitudes":{"asr":0.105,"isha":0.011},"latitudes":{"asr":51.442,"is'
    r'ha":51.468}}],"atTown":true}}]},"yemen-awqaf":{"name":"General Authority for Awqaf and Guidance (Yemen)","coun'
    r'try":"YE","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"dhuhrSafetyMinutes":10,"m'
    r'aghribSafetyMinutes":10,"rounding":"nearest","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":'
    r'16,"maghribMinutes":0,"dhuhrSafetyMinutes":10,"maghribSafetyMinutes":10,"rounding":"nearest","roundings":{},"s'
    r'teps":[],"ruleMargins":{}}}]}},"highLatitudeRules":{"angle-based":[{"kind":"angle_based","prayers":"both"}],"o'
    r'ne-seventh":[{"kind":"night_fraction","fraction":0.14285714285714285,"prayers":"both"}],"middle-of-night":[{"k'
    r'ind":"night_fraction","fraction":0.5,"prayers":"both"}],"one-seventh-isha-summer":[{"kind":"night_fraction","f'
    r'raction":0.14285714285714285,"prayers":"isha","appliesFrom":"05-15","appliesUntil":"07-31"}],"tatarstan":[{"ki'
    r'nd":"fixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"},{"kind":"fixed_minutes","anchor":"suns'
    r'et","minutes":90,"triggerAngle":18,"prayers":"isha"}],"wifaq-ul-ulama":[{"kind":"night_fraction","fraction":0.'
    r'14285714285714285,"prayers":"isha"},{"kind":"night_fraction","fraction":0.496,"prayers":"fajr"}],"nearest-lati'
    r'tude":[{"kind":"nearest_latitude","latitude":45,"prayers":"both"}],"nearest-latitude-minutes":[{"kind":"neares'
    r't_latitude","latitude":45,"take":"minutes","prayers":"both"}]},"ramadan":[[-31590,30],[-31235,29],[-30881,30],'
    r'[-30526,29],[-30172,30],[-29818,30],[-29464,30],[-29109,29],[-28755,30],[-28400,29],[-28046,30],[-27691,29],[-'
    r'27337,30],[-26983,30],[-26629,30],[-26274,29],[-25920,30],[-25565,29],[-25211,30],[-24857,30],[-24503,30],[-24'
    r'149,30],[-23794,29],[-23440,30],[-23085,29],[-22730,29],[-22376,29],[-22022,30],[-21668,30],[-21314,30],[-2095'
    r'9,29],[-20604,29],[-20250,30],[-19895,29],[-19541,30],[-19187,30],[-18833,30],[-18478,29],[-18124,30],[-17769,'
    r'30],[-17414,29],[-17060,29],[-16706,29],[-16352,29],[-15998,30],[-15643,29],[-15288,29],[-14934,30],[-14580,30'
    r'],[-14226,30],[-13872,30],[-13517,29],[-13162,29],[-12808,29],[-12453,29],[-12099,29],[-11745,29],[-11391,29],'
    r'[-11037,30],[-10682,29],[-10327,29],[-9973,29],[-9619,30],[-9265,30],[-8911,30],[-8556,29],[-8202,30],[-7847,2'
    r'9],[-7493,30],[-7138,29],[-6784,29],[-6430,30],[-6076,30],[-5721,29],[-5366,29],[-5012,30],[-4657,29],[-4303,2'
    r'9],[-3949,29],[-3595,30],[-3240,29],[-2886,30],[-2531,29],[-2177,30],[-1823,30],[-1469,30],[-1114,29],[-760,30'
    r'],[-405,29],[-50,29],[304,29],[658,30],[1012,30],[1366,30],[1721,29],[2075,30],[2430,29],[2785,29],[3139,29],['
    r'3493,29],[3847,29],[4201,29],[4556,29],[4910,30],[5265,29],[5619,30],[5973,30],[6327,30],[6682,29],[7036,30],['
    r'7391,29],[7746,29],[8100,30],[8454,30],[8808,30],[9162,30],[9517,29],[9871,30],[10226,29],[10580,30],[10934,30'
    r'],[11288,30],[11642,30],[11997,29],[12351,30],[12706,30],[13060,30],[13415,29],[13769,30],[14123,30],[14478,29'
    r'],[14832,30],[15187,29],[15541,30],[15895,30],[16249,30],[16604,29],[16958,30],[17313,29],[17667,30],[18022,29'
    r'],[18376,30],[18730,30],[19084,30],[19439,29],[19793,30],[20148,29],[20502,30],[20857,29],[21211,29],[21565,29'
    r'],[21919,30],[22274,29],[22629,29],[22983,30],[23337,30],[23691,30],[24045,30],[24400,29],[24754,30],[25109,29'
    r'],[25463,30],[25818,29],[26172,30],[26526,30],[26880,30],[27235,29],[27590,29],[27944,30],[28299,29],[28653,30'
    r'],[29007,30],[29361,30],[29716,29],[30070,30],[30425,29],[30779,30],[31134,29],[31488,29],[31842,29],[32196,30'
    r'],[32551,29],[32906,29],[33260,30],[33614,30],[33968,30],[34322,30],[34677,29],[35031,30],[35386,29],[35741,29'
    r'],[36095,29],[36449,29],[36803,29],[37157,29],[37512,29],[37866,30],[38221,29],[38575,30],[38929,30],[39283,30'
    r'],[39637,30],[39992,29],[40347,29],[40701,30],[41056,29],[41410,30],[41764,30],[42118,30],[42473,29],[42828,29'
    r'],[43182,30],[43537,29],[43891,29],[44245,29],[44599,30],[44953,30],[45308,29],[45663,29],[46017,30],[46371,30'
    r'],[46725,30],[47080,29],[47434,29],[47789,29],[48143,30],[48498,29],[48852,30],[49206,30],[49560,30],[49915,29'
    r'],[50269,30],[50624,29],[50978,30],[51333,29],[51687,29],[52041,29],[52395,29],[52750,29],[53104,30],[53459,29'
    r'],[53813,30],[54167,30],[54521,30],[54876,29],[55230,30],[55585,29],[55939,30],[56294,29],[56648,30],[57002,30'
    r'],[57356,30],[57710,30],[58065,30],[58420,29],[58774,30],[59128,30],[59482,30],[59836,30],[60191,30],[60546,29'
    r'],[60901,29],[61255,30],[61609,30],[61963,30],[62317,30],[62672,29],[63027,29],[63381,30],[63736,29],[64090,30'
    r'],[64444,30],[64798,30],[65152,30],[65507,29],[65862,29],[66216,30],[66570,30],[66924,30],[67279,29],[67633,29'
    r'],[67987,30],[68342,30],[68697,29],[69051,30],[69405,30],[69759,30],[70113,30],[70468,29],[70822,30],[71177,29'
    r'],[71531,30],[71885,30],[72239,30],[72593,30],[72948,29],[73303,29],[73657,30],[74012,29],[74366,30],[74720,30'
    r']]}'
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
