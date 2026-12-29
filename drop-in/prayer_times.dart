// https://github.com/QuranGallery/prayer-times - MIT License, Copyright (c) 2026 Quran Gallery.
// The coefficients of the seasonal Fajr and Isha curves come from adhan-js, MIT License, Copyright (c) 2016 Batoul Apps.
// Both licences: permission is granted, free of charge, to any person obtaining a copy of this software to deal in it
// without restriction, provided that these copyright notices and this permission notice are included in all copies or
// substantial portions of the software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.
//
// Calculation settings are generated from the project's source. Do not edit the generated data block.

/// Islamic prayer times 0.1.1 in one file. Dart 3.0 or later, no dependencies beyond the SDK.
///
/// Copy this file into your project. Results are UTC instants. Dart has no time zone database, so give each place
/// its zone with one of the three constructors of [PlaceZone]:
///
///  * `PlaceZone.offset('+03:00')`: a fixed offset, for a place whose offset never changes.
///  * `PlaceZone.device()`: the device's own zone, for a place where the device is.
///  * `PlaceZone.custom((utc) => ...)`: any other zone, for example with package:timezone:
///    `PlaceZone.custom((utc) => tz.TZDateTime.from(utc, location).timeZoneOffset)`.
///
/// ```dart
/// import 'prayer_times.dart';
///
/// void main() {
///   final zone = PlaceZone.offset('+03:00');
///   final times = prayerTimes(PrayerOptions(
///     lat: 21.4225, lng: 39.8262, timeZone: zone, method: 'umm-al-qura'));
///   final fajr = times.fajr; // null where the method gives no Fajr that day
///   if (fajr != null) {
///     final local = zone.inZone(fajr); // its fields read as the place's wall clock
///     print('${local.hour}:${local.minute.toString().padLeft(2, '0')}');
///   }
/// }
/// ```
///
/// Thread safety: Dart isolates share no memory. Each isolate parses the calculation data on first use and keeps its
/// own sun cache, so no locking is needed.
library;

import 'dart:convert';
import 'dart:math';

const _prayers = ['fajr', 'dhuhr', 'asr', 'maghrib', 'isha'];
const _degToRad = pi / 180;
const _msPerMinute = 60000;
const _msPerHour = 3600000;
const _msPerDay = 86400000;

final _offsetPattern = RegExp(r'^([+-])([01]\d|2[0-3]):([0-5]\d)$');
final _isoDatePattern = RegExp(r'^([0-9]{4})-([0-9]{2})-([0-9]{2})$');
final _snakeCase = RegExp('_([a-z])');

/// A place's time zone. Dart has no zone database: see the library documentation for the three constructors.
final class PlaceZone {
  PlaceZone._(this._offsetAt);

  /// A fixed offset such as `'+03:00'` or `'-05:30'`. An IANA name such as `'Asia/Riyadh'` is refused: use
  /// [PlaceZone.custom] with package:timezone for it, or [PlaceZone.device] for the device's own zone.
  factory PlaceZone.offset(String text) {
    final match = _offsetPattern.firstMatch(text);
    if (match == null) {
      throw ArgumentError.value(
        text,
        'timeZone',
        "expected an offset such as '+03:00'. Dart has no time zone database, so an IANA name such as "
            "'Asia/Riyadh' needs PlaceZone.custom with package:timezone; PlaceZone.device() uses the device's zone",
      );
    }
    final minutes = int.parse(match[2]!) * 60 + int.parse(match[3]!);
    final sign = match[1] == '-' ? -1 : 1;
    return PlaceZone._((_) => Duration(minutes: sign * minutes));
  }

  /// The device's own zone: right only when the place is where the device is.
  factory PlaceZone.device() => PlaceZone._((utc) => utc.toLocal().timeZoneOffset);

  /// Any zone, given its offset at a UTC instant, for example from package:timezone.
  factory PlaceZone.custom(Duration Function(DateTime utc) offsetAt) => PlaceZone._(offsetAt);

  final Duration Function(DateTime utc) _offsetAt;

  /// [utc] moved to the place's zone. Its fields read as the place's wall clock; its time zone is UTC, so read only
  /// the fields.
  DateTime inZone(DateTime utc) {
    final instant = utc.toUtc();
    return instant.add(_offsetAt(instant));
  }
}

/// What to calculate: the place, its zone, the method and the options of [prayerTimes].
final class PrayerOptions {
  const PrayerOptions({
    required this.lat,
    required this.lng,
    required this.timeZone,
    required this.method,
    this.date,
    this.asr = 'standard',
    this.highLatitude,
    this.match = 'cautious',
    this.elevation,
    this.height,
    this.imsakMinutes,
    this.ramadan,
    this.adjustments,
  });

  /// Degrees, from -90 to 90.
  final double lat;

  /// Degrees, from -180 to 180.
  final double lng;

  final PlaceZone timeZone;

  /// A method id (see [methods]), or your own [MethodParameters].
  final Object method;

  /// The place's local date as `'YYYY-MM-DD'`, or a [DateTime] taken as an instant and converted to the place's zone.
  /// Null means today.
  final Object? date;

  /// `'standard'` or `'hanafi'`. The method never decides this for you.
  final String asr;

  /// `'none'`, `'one-seventh'`, `'one-seventh-isha-summer'`, `'middle-of-night'`, `'angle-based'`,
  /// `'nearest-latitude'`, `'tatarstan'` or `'wifaq-ul-ulama'`. Null means the method's own rule if it has one, else `'none'`.
  final String? highLatitude;

  /// `'cautious'`: never before the authority's published time. `'closest'`: nearest to it.
  final String match;

  /// Metres. Used only by methods that correct for elevation.
  final double? elevation;

  /// Metres above the surrounding horizon, for someone up a tower or a mountain or in an aircraft. Moves sunrise,
  /// sunset and Maghrib, and what a method counts from them.
  final double? height;

  /// Imsak as minutes before Fajr, from 0 to 120, rounded down by most methods. Without it [PrayerTimes.imsak] is null.
  final double? imsakMinutes;

  /// Overrides the Ramadan detection, which uses the Umm al-Qura calendar.
  final bool? ramadan;

  /// Minutes to add to each time, for example `{'dhuhr': 2}`. Null values are ignored.
  final Map<String, num?>? adjustments;
}

/// Your own calculation parameters, for a place whose authority has no method id here. Null fields are left out.
final class MethodParameters {
  const MethodParameters({
    this.fajrAngle,
    this.ishaAngle,
    this.maghribAngle,
    this.sunriseAltitude,
    this.ishaMinutes,
    this.ishaRamadanMinutes,
    this.maghribMinutes,
    this.fajrSafetyMinutes,
    this.sunriseSafetyMinutes,
    this.dhuhrSafetyMinutes,
    this.asrSafetyMinutes,
    this.maghribSafetyMinutes,
    this.ishaSafetyMinutes,
    this.rounding,
    this.seasonalRule,
    this.shafaq,
    this.sunPosition,
    this.elevationCorrection,
  });

  /// Builds the parameters from a map such as `{'fajrAngle': 18, 'ishaAngle': 17}`. Keys may be camelCase or
  /// snake_case, and null values are ignored. A name that is not a parameter, or a value of the wrong type, is refused
  /// with an [ArgumentError].
  factory MethodParameters.fromJson(Map<String, Object?> json) {
    final values = <String, Object?>{};
    for (final entry in json.entries) {
      if (entry.value == null) continue;
      final name = entry.key.replaceAllMapped(_snakeCase, (m) => m[1]!.toUpperCase());
      if (!_parameterNames.contains(name)) {
        throw ArgumentError.value(entry.key, 'method ${entry.key}', 'unknown method parameter');
      }
      values[name] = entry.value;
    }
    double? number(String name) {
      final value = values[name];
      if (value != null && value is! num) throw ArgumentError.value(value, 'method $name', 'must be a number');
      return (value as num?)?.toDouble();
    }

    String? text(String name) {
      final value = values[name];
      if (value != null && value is! String) throw ArgumentError.value(value, 'method $name', 'must be text');
      return value as String?;
    }

    bool? flag(String name) {
      final value = values[name];
      if (value != null && value is! bool) throw ArgumentError.value(value, 'method $name', 'must be true or false');
      return value as bool?;
    }

    return MethodParameters(
      fajrAngle: number('fajrAngle'),
      ishaAngle: number('ishaAngle'),
      maghribAngle: number('maghribAngle'),
      sunriseAltitude: number('sunriseAltitude'),
      ishaMinutes: number('ishaMinutes'),
      ishaRamadanMinutes: number('ishaRamadanMinutes'),
      maghribMinutes: number('maghribMinutes'),
      fajrSafetyMinutes: number('fajrSafetyMinutes'),
      sunriseSafetyMinutes: number('sunriseSafetyMinutes'),
      dhuhrSafetyMinutes: number('dhuhrSafetyMinutes'),
      asrSafetyMinutes: number('asrSafetyMinutes'),
      maghribSafetyMinutes: number('maghribSafetyMinutes'),
      ishaSafetyMinutes: number('ishaSafetyMinutes'),
      rounding: text('rounding'),
      seasonalRule: text('seasonalRule'),
      shafaq: text('shafaq'),
      sunPosition: text('sunPosition'),
      elevationCorrection: flag('elevationCorrection'),
    );
  }

  final double? fajrAngle;
  final double? ishaAngle;
  final double? maghribAngle;
  final double? sunriseAltitude;
  final double? ishaMinutes;
  final double? ishaRamadanMinutes;
  final double? maghribMinutes;
  final double? fajrSafetyMinutes;
  final double? sunriseSafetyMinutes;
  final double? dhuhrSafetyMinutes;
  final double? asrSafetyMinutes;
  final double? maghribSafetyMinutes;
  final double? ishaSafetyMinutes;

  /// `'nearest'`, `'up'`, `'down'`, `'safe'` or `'none'`.
  final String? rounding;

  /// `'moonsighting_committee'`.
  final String? seasonalRule;

  /// `'general'`, `'ahmer'` or `'abyad'`. Needs [seasonalRule].
  final String? shafaq;

  /// `'instant'` or `'daily_0h_ut'`.
  final String? sunPosition;

  final bool? elevationCorrection;

  /// The parameters that are set, by their camelCase names.
  Map<String, Object?> get _present => {
    'fajrAngle': fajrAngle,
    'ishaAngle': ishaAngle,
    'maghribAngle': maghribAngle,
    'sunriseAltitude': sunriseAltitude,
    'ishaMinutes': ishaMinutes,
    'ishaRamadanMinutes': ishaRamadanMinutes,
    'maghribMinutes': maghribMinutes,
    'fajrSafetyMinutes': fajrSafetyMinutes,
    'sunriseSafetyMinutes': sunriseSafetyMinutes,
    'dhuhrSafetyMinutes': dhuhrSafetyMinutes,
    'asrSafetyMinutes': asrSafetyMinutes,
    'maghribSafetyMinutes': maghribSafetyMinutes,
    'ishaSafetyMinutes': ishaSafetyMinutes,
    'rounding': rounding,
    'seasonalRule': seasonalRule,
    'shafaq': shafaq,
    'sunPosition': sunPosition,
    'elevationCorrection': elevationCorrection,
  }..removeWhere((_, value) => value == null);
}

/// The times of one place on one local date. Each time is a UTC instant, or null where the method gives no such time
/// that day.
final class PrayerTimes {
  const PrayerTimes({
    required this.date,
    required this.imsak,
    required this.suhoorEnd,
    required this.fajr,
    required this.sunrise,
    required this.dhuhr,
    required this.asr,
    required this.sunset,
    required this.maghrib,
    required this.isha,
  });

  /// The place's local date, `'YYYY-MM-DD'`.
  final String date;
  final DateTime? imsak;
  final DateTime? suhoorEnd;
  final DateTime? fajr;
  final DateTime? sunrise;
  final DateTime? dhuhr;
  final DateTime? asr;
  final DateTime? sunset;
  final DateTime? maghrib;
  final DateTime? isha;
}

/// The prayer in progress and the next one. [current] is null between sunrise and Dhuhr.
final class PrayerNow {
  const PrayerNow({required this.current, required this.next, required this.nextAt});

  /// `'fajr'`, `'dhuhr'`, `'asr'`, `'maghrib'` or `'isha'`, or null.
  final String? current;

  /// The name of the next prayer, or null if none is known.
  final String? next;

  /// When [next] begins, as a UTC instant.
  final DateTime? nextAt;
}

/// Parts of the night that begins on one local date, as UTC instants.
final class NightParts {
  const NightParts({required this.midnight, required this.lastThird});

  /// Halfway from sunset to the next Fajr, rounded down. Null where the date has no sunset or the night no Fajr.
  final DateTime? midnight;

  /// When the last third of that night begins, rounded up.
  final DateTime? lastThird;
}

/// Prayer times of one place on one local date.
PrayerTimes prayerTimes(PrayerOptions options) {
  final o = _Options(options);
  final day = _dayAsked(options);
  return _result(_isoDate(day), options.date is String && _skipped(day, options.timeZone) ? {} : _timesOn(o, day));
}

/// The middle and the last third of the night that begins at the date's sunset. Options as for [prayerTimes].
NightParts nightParts(PrayerOptions options) {
  final o = _Options(options);
  final day = _dayAsked(options);
  final zone = options.timeZone;
  final start = options.date is String && _skipped(day, zone) ? null : _uncapped(o, day)['sunset'];
  final end = start == null ? null : _uncapped(o, _skipped(day + 1, zone) ? day + 2 : day + 1)['fajr'];
  if (start == null || end == null || end <= start) return const NightParts(midnight: null, lastThird: null);
  final night = end - start;
  return NightParts(
    midnight: _instant(((start + night / 2) / _msPerMinute).floorToDouble() * _msPerMinute),
    lastThird: _instant(((end - night / 3) / _msPerMinute).ceilToDouble() * _msPerMinute),
  );
}

int _dayAsked(PrayerOptions options) => switch (options.date) {
  null => _dayOf(options.timeZone, DateTime.now()),
  DateTime instant => _dayOf(options.timeZone, instant),
  String text => _dayOfText(text),
  var other => throw ArgumentError.value(other, 'date', "expected 'YYYY-MM-DD', a DateTime, or null for today"),
};

/// The current and next prayer at [instant] (default: now). The options are those of [prayerTimes], without `date`.
PrayerNow prayerAt(PrayerOptions options, [DateTime? instant]) {
  if (options.date != null) {
    throw ArgumentError.value(options.date, 'date', 'prayerAt takes an instant, not a date');
  }
  final o = _Options(options);
  final at = (instant ?? DateTime.now()).toUtc();
  final today = _dayOf(options.timeZone, at);
  final now = at.microsecondsSinceEpoch / 1000;
  final events = <_Event>[];
  for (final day in [_skipped(today - 1, options.timeZone) ? today - 2 : today - 1, today, today + 1]) {
    final times = _timesOn(o, day);
    for (final prayer in _prayers) {
      final ms = times[prayer];
      if (ms != null) events.add((at: ms, prayer: prayer));
    }
    // Where the sun never sets for someone high up, the day begins when it is lowest.
    final dhuhr = times['dhuhr'];
    // A day with no times at all ends the evening before it, 3 hours after midnight by the sun.
    final sunrise = times['sunrise'] ??
        (dhuhr != null ? dhuhr - 12 * _msPerHour : day * _msPerDay + (3 - options.lng / 15) * _msPerHour);
    events.add((at: sunrise, prayer: null));
  }
  // A Maghrib or Isha that would begin together with Fajr has no time of its own.
  final fajrs = {
    for (final e in events)
      if (e.prayer == 'fajr') e.at,
  };
  final kept = [
    for (final e in events)
      if ((e.prayer != 'maghrib' && e.prayer != 'isha') || !fajrs.contains(e.at)) e,
  ];
  // Dart's sort is not stable, so ties are broken by their order here, as Python's stable sort keeps them.
  final sorted = kept.indexed.toList()
    ..sort((a, b) {
      final byTime = a.$2.at.compareTo(b.$2.at);
      return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
    });
  String? current;
  _Event? coming;
  for (final (_, e) in sorted) {
    if (e.at <= now) {
      current = e.prayer;
    } else if (coming == null && e.prayer != null) {
      coming = e;
    }
  }
  return PrayerNow(current: current, next: coming?.prayer, nextAt: coming == null ? null : _instant(coming.at));
}

/// Direction of the Kaaba along the great circle, in degrees clockwise from true north, from 0 up to 360.
double qibla(double lat, double lng) {
  _inRange('lat', lat, -90, 90);
  _inRange('lng', lng, -180, 180);
  const kaaba = 21.4225 * _degToRad;
  final dLng = (39.8262 - lng) * _degToRad;
  final east = sin(dLng) * cos(kaaba);
  final north = cos(lat * _degToRad) * sin(kaaba) - sin(lat * _degToRad) * cos(kaaba) * cos(dLng);
  return (atan2(east, north) / _degToRad + 360) % 360;
}

/// The method ids, with the name of the authority and its country (ISO 3166-1 alpha-2, or null).
Map<String, ({String name, String? country})> methods() => {
  for (final e in _methods.entries) e.key: (name: e.value['name'] as String, country: e.value['country'] as String?),
};

// --- Options --------------------------------------------------------------------------------------------------------

const _numericLimits = <String, (double, double)>{
  'fajrAngle': (0, 90),
  'ishaAngle': (0, 90),
  'maghribAngle': (0, 90),
  'sunriseAltitude': (-90, 90),
  'ishaMinutes': (0, 1440),
  'ishaRamadanMinutes': (0, 1440),
  'maghribMinutes': (0, 1440),
  'fajrSafetyMinutes': (-1440, 1440),
  'sunriseSafetyMinutes': (-1440, 1440),
  'dhuhrSafetyMinutes': (-1440, 1440),
  'asrSafetyMinutes': (-1440, 1440),
  'maghribSafetyMinutes': (-1440, 1440),
  'ishaSafetyMinutes': (-1440, 1440),
};
const _namedChoices = <String, List<String>>{
  'rounding': ['nearest', 'up', 'down', 'safe', 'none'],
  'seasonalRule': ['moonsighting_committee'],
  'shafaq': ['general', 'ahmer', 'abyad'],
  'sunPosition': ['instant', 'daily_0h_ut'],
};
final _parameterNames = {..._numericLimits.keys, ..._namedChoices.keys, 'elevationCorrection'};

void _inRange(String name, num value, num low, num high) {
  // Written so that NaN is refused too.
  if (!(value >= low && value <= high)) {
    throw ArgumentError.value(value, name, 'must be a number from $low to $high');
  }
}

void _oneOf(String name, Object? value, List<String> allowed) {
  if (!allowed.contains(value)) {
    throw ArgumentError.value(value, name, 'must be one of ${allowed.join(', ')}');
  }
}

/// The caller's own parameters, checked: ranges, choices, and the combinations that make a method complete.
Map<String, dynamic> _customSettings(MethodParameters parameters) {
  final settings = parameters._present;
  settings.forEach((name, value) {
    final range = _numericLimits[name];
    final choices = _namedChoices[name];
    if (range != null) {
      _inRange('method $name', value as num, range.$1, range.$2);
    } else if (choices != null) {
      _oneOf('method $name', value, choices);
    }
  });
  if (settings.containsKey('seasonalRule')) {
    if (!settings.containsKey('shafaq') && !settings.containsKey('ishaMinutes')) {
      throw ArgumentError.value(settings, 'method', 'seasonalRule needs shafaq or ishaMinutes');
    }
  } else if (settings.containsKey('shafaq')) {
    throw ArgumentError.value(settings, 'method', 'shafaq needs seasonalRule');
  } else if (!settings.containsKey('fajrAngle')) {
    throw ArgumentError.value(settings, 'method', 'method needs fajrAngle');
  } else if (!settings.containsKey('ishaAngle') && !settings.containsKey('ishaMinutes')) {
    throw ArgumentError.value(settings, 'method', 'method needs ishaAngle or ishaMinutes');
  }
  return settings;
}

/// The method's data entry (empty for the caller's own parameters) and the caller's settings, if any.
(Map<String, dynamic>, Map<String, dynamic>?) _method(Object method) => switch (method) {
  String id => (_methods[id] ?? (throw ArgumentError.value(id, 'method', 'unknown method id: see methods()')), null),
  MethodParameters parameters => (const {}, _customSettings(parameters)),
  _ => throw ArgumentError.value(method, 'method', 'must be a method id or MethodParameters'),
};

/// The options of one call, checked, with the method's settings looked up.
final class _Options {
  _Options._(this.options, this.method, this.custom, this.adjustments);

  factory _Options(PrayerOptions options) {
    _inRange('lat', options.lat, -90, 90);
    _inRange('lng', options.lng, -180, 180);
    final (method, custom) = _method(options.method);
    _oneOf('asr', options.asr, const ['standard', 'hanafi']);
    _oneOf('match', options.match, const ['cautious', 'closest']);
    final highLatitude = options.highLatitude;
    if (highLatitude != null) _oneOf('highLatitude', highLatitude, ['none', ..._highLatitudeRules.keys]);
    final elevation = options.elevation;
    if (elevation != null) _inRange('elevation', elevation, -1000, 100000);
    final height = options.height;
    if (height != null) _inRange('height', height, 0, 100000);
    final imsakMinutes = options.imsakMinutes;
    if (imsakMinutes != null) _inRange('imsakMinutes', imsakMinutes, 0, 120);
    final adjustments = <String, double>{};
    for (final MapEntry(:key, :value) in (options.adjustments ?? const {}).entries) {
      if (value == null) continue;
      _oneOf('adjustments', key, [..._prayers, 'sunrise']);
      _inRange('adjustments $key', value, -1440, 1440);
      adjustments[key] = value.toDouble();
    }
    return _Options._(options, method, custom, adjustments);
  }

  final PrayerOptions options;

  /// The method's data entry, empty for the caller's own parameters.
  final Map<String, dynamic> method;

  /// The caller's own settings, or null when a method id was given.
  final Map<String, dynamic>? custom;

  /// The minutes to add per time, with null values dropped.
  final Map<String, double> adjustments;
}

// --- A day of times -------------------------------------------------------------------------------------------------

/// A time of a day as an instant. Dart's DateTime is in milliseconds, which are whole in every time here.
DateTime _instant(double ms) => DateTime.fromMillisecondsSinceEpoch(ms.toInt(), isUtc: true);

/// Days since 1970-01-01 of a UTC midnight.
int _dayNumber(DateTime utcMidnight) => utcMidnight.millisecondsSinceEpoch ~/ _msPerDay;

DateTime _civil(int day) => DateTime.utc(1970, 1, 1 + day);

String _isoDate(int day) {
  final date = _civil(day);
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final dayOfMonth = date.day.toString().padLeft(2, '0');
  return '$year-$month-$dayOfMonth';
}

/// Days since 1970-01-01 of the place's local date at [instant].
int _dayOf(PlaceZone zone, DateTime instant) {
  final local = zone.inZone(instant);
  if (local.year < 1 || local.year > 9999) {
    throw ArgumentError.value(instant, 'date', 'out of range: expected a year from 1 to 9999');
  }
  return _dayNumber(DateTime.utc(local.year, local.month, local.day));
}

/// A place that moved across the date line skipped a day, as Samoa did on 30 December 2011.
bool _skipped(int day, PlaceZone zone) => _utcOffset(day + 1, zone) - _utcOffset(day, zone) >= 24;

/// Days since 1970-01-01 of a `'YYYY-MM-DD'` date that exists.
int _dayOfText(String text) {
  final match = _isoDatePattern.firstMatch(text);
  if (match == null) throw ArgumentError.value(text, 'date', 'invalid date: expected YYYY-MM-DD');
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final dayOfMonth = int.parse(match[3]!);
  final date = DateTime.utc(year, month, dayOfMonth);
  // DateTime rolls an impossible date such as February 30 over into March, so the parts must read back unchanged.
  if (year < 1 || date.month != month || date.day != dayOfMonth) {
    throw ArgumentError.value(text, 'date', 'not a date that exists');
  }
  return _dayNumber(date);
}

PrayerTimes _result(String date, Map<String, double> times) {
  DateTime? at(String name) {
    final ms = times[name];
    return ms == null ? null : _instant(ms);
  }

  return PrayerTimes(
    date: date,
    imsak: at('imsak'),
    suhoorEnd: at('suhoorEnd'),
    fajr: at('fajr'),
    sunrise: at('sunrise'),
    dhuhr: at('dhuhr'),
    asr: at('asr'),
    sunset: at('sunset'),
    maghrib: at('maghrib'),
    isha: at('isha'),
  );
}

/// UTC offset in hours at 12:00 local time.
double _utcOffset(int day, PlaceZone zone) {
  double at(double hours) {
    final instant = _instant(day * _msPerDay + (12 + hours) * _msPerHour);
    return zone._offsetAt(instant).inMilliseconds / _msPerHour;
  }

  final before = at(-16);
  final after = at(14); // before and after local noon in every zone
  // On a day the clocks change, the new offset applies only when noon is unambiguously after the change.
  return before != after && at(-after) == after && at(-before) != before ? after : before;
}

/// Whether [day] falls in Ramadan, by the Umm al-Qura calendar.
bool _isRamadan(int day) {
  final table = _ramadan;
  if (!(table.first.$1 <= day && day < table.last.$1 + table.last.$2)) {
    throw ArgumentError.value(
      _isoDate(day),
      'ramadan',
      'no Ramadan dates are known for that year: pass the ramadan option',
    );
  }
  // A Hijri year is at least 354 days, so the entry sought is never far from this estimate.
  var i = min(((day - table.first.$1) / 354.3).floor(), table.length - 1);
  while (table[i].$1 > day) {
    i--;
  }
  return day < table[i].$1 + table[i].$2;
}

/// The settings in force on [day], and the place to calculate for.
_Place _settings(_Options o, int day) {
  final custom = o.custom;
  if (custom != null) return (settings: custom, lat: o.options.lat, lng: o.options.lng);
  final date = _isoDate(day);
  final entry = _maps(o.method['versions']).lastWhere((v) {
    final from = (v['from'] as String?) ?? '';
    final until = v['until'] as String?;
    return from.compareTo(date) <= 0 && (until == null || date.compareTo(until) < 0);
  }, orElse: () => throw ArgumentError.value(date, 'date', "method '${o.options.method}' has no version in force"));
  final tuned = entry[o.options.match] as Map<String, dynamic>?;
  final v = tuned == null || tuned.isEmpty ? entry['cautious'] as Map<String, dynamic> : tuned;
  // A town of the method within reach of the place: its own settings replace the method's where they are given.
  Map<String, dynamic>? town;
  var nearest = (_rules['townRadiusKm'] as num).toDouble();
  for (final t in _maps(v['towns'])) {
    final dLat = ((t['lat'] as num) - o.options.lat) * 111.2;
    final dLng = ((t['lng'] as num) - o.options.lng) * 111.2 * cos(o.options.lat * _degToRad);
    final km = sqrt(dLat * dLat + dLng * dLng);
    if (km < nearest) {
      town = t;
      nearest = km;
    }
  }
  if (town == null) return (settings: v, lat: o.options.lat, lng: o.options.lng);
  final merged = {...v, ...town};
  if (v['atTown'] == true) {
    return (settings: merged, lat: (town['lat'] as num).toDouble(), lng: (town['lng'] as num).toDouble());
  }
  return (settings: merged, lat: o.options.lat, lng: o.options.lng);
}

/// The high-latitude steps in force: the method's own, or the rule the caller asked for.
List<Map<String, dynamic>> _steps(_Options o, Map<String, dynamic> v) {
  final rule = o.options.highLatitude;
  if (rule == null || rule == o.method['highLatitude']) return _maps(v['steps']);
  return rule == 'none' || v.containsKey('seasonalRule') ? const [] : _highLatitudeRules[rule]!;
}

/// Milliseconds since 1970 of each time of [day] that exists.
Map<String, double> _timesOn(_Options o, int day) {
  final times = _uncapped(o, day);
  final dhuhr = times['dhuhr'];
  final isha = times['isha'];
  // On short nights both can fall near the middle of the night, and margins can push Isha past the next day's Fajr.
  if (isha != null && !(dhuhr != null && isha - dhuhr < 9 * _msPerHour)) {
    final fajr = _uncapped(o, day + 1)['fajr'];
    if (fajr != null && fajr < isha) {
      final evening = times['maghrib'] ?? times['sunset'];
      // No Isha is left where the next Fajr comes before this evening's Maghrib.
      if (evening != null && fajr > evening) {
        times['isha'] = fajr;
      } else {
        times.remove('isha');
      }
    }
  }
  return times;
}

Map<String, double> _uncapped(_Options o, int day) {
  final place = _settings(o, day);
  final v = place.settings;
  final offset = _utcOffset(day, o.options.timeZone);
  // The sun is solved on a UT date. Zones more than 12 h from local mean time (Kiritimati, Tonga, Samoa) need the
  // neighbouring one for the results to fall on the requested local date.
  final solarDay = day - ((12 - place.lng / 15 + offset) / 24).floor();
  final ramadan =
      (v.containsKey('ishaRamadanMinutes') || v.containsKey('maghribRamadanMinutes')) &&
      (o.options.ramadan ?? _isRamadan(day));
  final t = _compute(v, solarDay, (
    lat: place.lat,
    lng: place.lng,
    offset: offset,
    hanafi: o.options.asr == 'hanafi',
    ramadan: ramadan,
    steps: _steps(o, v),
    elevation: o.options.elevation,
    height: o.options.height,
    imsakMinutes: o.options.imsakMinutes,
  ));

  final roundings = (v['roundings'] as Map<String, dynamic>?) ?? const {};
  final rounding = (v['rounding'] as String?) ?? 'nearest';
  final rounded = {
    for (final e in t.entries)
      e.key: _round(e.value, e.key, e.key == 'suhoorEnd' ? 'down' : (roundings[e.key] as String?) ?? rounding),
  };
  // Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next.
  // Such a time means nothing.
  final asr = rounded['asr'];
  final evening = min(rounded['maghrib'] ?? double.infinity, rounded['sunset'] ?? double.infinity);
  if (asr != null && (asr <= rounded['dhuhr']! || asr >= evening)) rounded.remove('asr');
  if (rounded.containsKey('sunrise')) {
    final sunrise = rounded['sunrise']!;
    final dhuhr = rounded['dhuhr']!;
    final sunset = rounded['sunset']!;
    final maghrib = rounded['maghrib'];
    final fajr = rounded['fajr'];
    if (fajr != null && fajr >= sunrise) {
      for (final name in ['fajr', 'suhoorEnd', 'imsak']) {
        rounded.remove(name);
      }
    }
    if (dhuhr <= sunrise || dhuhr >= sunset) rounded.remove('dhuhr');
    final isha = rounded['isha'];
    if (isha != null && isha <= (maghrib ?? sunset)) rounded.remove('isha');
  }

  final midnight = solarDay * _msPerDay - offset * _msPerHour;
  final out = <String, double>{
    for (final e in rounded.entries)
      e.key: (midnight + (e.value + (o.adjustments[e.key == 'imsak' ? 'fajr' : e.key] ?? 0)) * _msPerMinute + 0.5).floorToDouble(),
  };
  final fajr = out['fajr'];
  if (fajr != null) {
    for (final name in ['imsak', 'suhoorEnd']) {
      final ms = out[name];
      if (ms != null) out[name] = min(ms, fajr);
    }
  }
  return out;
}

/// Rounds a time in minutes as the rule says. `'safe'` rounds what starts a prayer down and what ends one up.
double _round(double x, String name, String how) {
  var rule = how;
  if (rule == 'safe') rule = const {'imsak', 'sunrise', 'sunset'}.contains(name) ? 'down' : 'up';
  return switch (rule) {
    'none' => x,
    'up' => (x - 1e-9).ceilToDouble(),
    'down' => (x + 1e-9).floorToDouble(),
    _ => (x + 0.5).floorToDouble(),
  };
}

// --- The sun --------------------------------------------------------------------------------------------------------

typedef _Pair = (double, double);

/// The sun at a UT hour: declination in degrees and equation of time in minutes.
typedef _Sun = _Pair Function(double ut);

/// A place's settings: the ones in force, and the latitude and longitude to calculate for.
typedef _Place = ({Map<String, dynamic> settings, double lat, double lng});

/// The sky inputs of one place on one solar day.
typedef _Sky = ({
  double lat,
  double lng,
  double offset,
  bool hanafi,
  bool ramadan,
  List<Map<String, dynamic>> steps,
  double? elevation,
  double? height,
  double? imsakMinutes,
});

/// A prayer, or sunrise when `prayer` is null, at milliseconds since 1970.
typedef _Event = ({double at, String? prayer});

/// What the sun must reach: an altitude in degrees, or an Asr shadow as a multiple of the object's height.
sealed class _Target {
  const _Target();
}

final class _Altitude extends _Target {
  const _Altitude(this.degrees);
  final double degrees;
}

final class _Shadow extends _Target {
  const _Shadow(this.factor);
  final double factor;
}

/// NOAA's formulas: declination in degrees and equation of time in minutes at a Julian Day.
_Pair _standardSun(double j) {
  final t = (j - 2451545.0) / 36525.0;
  final l0 = (280.46646 + t * (36000.76983 + t * 0.0003032)) % 360.0;
  final m = (357.52911 + t * (35999.05029 - 0.0001537 * t)) * _degToRad;
  final e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t);
  final c =
      sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t)) +
      sin(2 * m) * (0.019993 - 0.000101 * t) +
      sin(3 * m) * 0.000289;
  final omega = (125.04 - 1934.136 * t) * _degToRad;
  final lam = (l0 + c - 0.00569 - 0.00478 * sin(omega)) * _degToRad;
  final eps =
      (23.0 + (26.0 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60.0) / 60.0 + 0.00256 * cos(omega)) *
      _degToRad;
  final tanHalf = tan(eps / 2);
  final y = tanHalf * tanHalf;
  final l = l0 * _degToRad;
  final eot =
      (4 / _degToRad) *
      (y * sin(2 * l) -
          2 * e * sin(m) +
          4 * e * y * sin(m) * cos(2 * l) -
          0.5 * y * y * sin(4 * l) -
          1.25 * e * e * sin(2 * m));
  return (asin(sin(eps) * sin(lam)) / _degToRad, eot);
}

_Pair _fromLongitude(double mean, double apparent, double obliquity) {
  final l = apparent * _degToRad;
  final e = obliquity * _degToRad;
  final turn = (mean - atan2(cos(e) * sin(l), cos(l)) / _degToRad) / 360;
  return (asin(sin(e) * sin(l)) / _degToRad, (turn - (turn + 0.5).floorToDouble()) * 1440);
}

_Pair _briefSun(double j) {
  final d = j - 2451545;
  final g = (357.529 + 0.98560028 * d) * _degToRad;
  final q = 280.459 + 0.98564736 * d;
  return _fromLongitude(q, q + 1.915 * sin(g) + 0.02 * sin(2 * g), 23.439 - 0.00000036 * d);
}

_Pair _exactSun(double j) {
  final t = (j - 2415020) / 36525;
  double s(double x) => sin(x * _degToRad);
  double c(double x) => cos(x * _degToRad);
  final m = 358.47583 + 35999.04975 * t - 0.00015 * t * t;
  final l = 279.69668 + 36000.76892 * t + 0.0003025 * t * t + 0.00178 * s(231.19 + 20.2 * t);
  final center =
      (1.91946 - 0.004789 * t - 0.000014 * t * t) * s(m) + (0.020094 - 0.0001 * t) * s(2 * m) + 0.000293 * s(3 * m);
  final pull =
      0.00134 * c(153.23 + 22518.7541 * t) +
      0.00154 * c(216.57 + 45037.5082 * t) +
      0.002 * c(312.69 + 32964.3577 * t) +
      0.00179 * s(350.74 + 445267.1142 * t - 0.00144 * t * t);
  final node = 259.18 - 1934.142 * t;
  final moon = 270.4342 + 481267.8831 * t;
  final nutation = (-17.2 * s(node) - 1.27 * s(2 * l) - 0.23 * s(2 * moon) + 0.21 * s(2 * node)) / 3600;
  final obliquity = 23.452294 - 0.0130125 * t + (9.2 * c(node) + 0.55 * c(2 * l) + 0.1 * c(2 * moon)) / 3600;
  return _fromLongitude(l - 0.0057183 + nutation * c(obliquity), l + center + pull - 0.00569 + nutation, obliquity);
}

const _formulas = <String, _Pair Function(double)>{'standard': _standardSun, 'brief': _briefSun, 'exact': _exactSun};

final Map<(int, String), _Sun> _recent = {};

/// The sun through one UT day: a cubic through four hours of the formula, good to 1e-6 minutes.
_Sun _sunOn(int day, String formula) {
  final key = (day, formula);
  final known = _recent[key];
  if (known != null) return known;
  final f = _formulas[formula]!;
  final j = day + 2440587.5;
  final points = [f(j - 0.5), f(j + 1 / 6), f(j + 5 / 6), f(j + 1.5)];
  List<double> cubic(double Function(_Pair) part) {
    final a = part(points[0]);
    final b = part(points[1]);
    final c = part(points[2]);
    final d = part(points[3]);
    return [a, b - a, (c - 2 * b + a) / 2, (d - 3 * c + 3 * b - a) / 6];
  }

  final d = cubic((p) => p.$1);
  final e = cubic((p) => p.$2);
  _Pair at(double ut) {
    final x = (ut + 12) / 16;
    return (
      d[0] + x * (d[1] + (x - 1) * (d[2] + (x - 2) * d[3])),
      e[0] + x * (e[1] + (x - 1) * (e[2] + (x - 2) * e[3])),
    );
  }

  if (_recent.length >= 16) _recent.clear();
  _recent[key] = at;
  return at;
}

/// Minutes the wave adds on a day, from the sun's longitude to about a hundredth of a degree.
double _waveOn(int day, Map<String, dynamic> wave) {
  final n = day + 2440587.5 - 2451545 + 0.2;
  final longitude = (280.46 + 0.9856474 * n + 1.915 * sin((357.528 + 0.9856003 * n) * _degToRad)) % 360;
  if (longitude < (wave['from'] as num) || longitude >= (wave['to'] as num)) return 0;
  return _num(wave, 'minutes') * cos(2 * (longitude - _num(wave, 'phase')) * _degToRad);
}

/// The solar transit, and the hours (UT) at which the sun reaches an altitude, for one day at one place.
final class _Solver {
  _Solver(this.day, this.lat, this.lng, this.atMidnight, Map<String, dynamic> v)
    : _sunAt = (v['sunAt'] as Map<String, dynamic>?) ?? const {},
      _altitudes = (v['altitudes'] as Map<String, dynamic>?) ?? const {},
      _latitudes = (v['latitudes'] as Map<String, dynamic>?) ?? const {},
      _second = (v['second'] as Map<String, dynamic>?) ?? const {},
      asrShadow = v.containsKey('asrShadow'),
      _asrHours = (v['asrHours'] as List<dynamic>?)?.map((x) => (x as num).toDouble()).toList(),
      wave = v.containsKey('noonWave') ? _waveOn(day, v['noonWave'] as Map<String, dynamic>) / 60 : 0,
      _waveAll = (v['noonWave'] as Map<String, dynamic>?)?['all'] == true {
    if (atMidnight) {
      final fixed = _standardSun(day + 2440587.5);
      sun = (_) => fixed;
    } else {
      sun = _sunOn(day, 'standard');
    }
    noon = 12 - lng / 15;
    final dhuhrSun = _sunFor('dhuhr');
    final hour = _hour('dhuhr');
    if (hour != null) {
      transit = noon - dhuhrSun(hour).$2 / 60;
    } else {
      var t = noon;
      for (var i = 0; i < 4; i++) {
        t = noon - dhuhrSun(t).$2 / 60;
      }
      transit = t;
    }
  }

  final int day;
  final double lat;
  final double lng;
  final bool atMidnight;
  final Map<String, dynamic> _sunAt;
  final Map<String, dynamic> _altitudes;
  final Map<String, dynamic> _latitudes;
  final Map<String, dynamic> _second;
  final bool asrShadow;
  final List<double>? _asrHours;

  /// Hours added to Dhuhr, or to every prayer.
  final double wave;
  final bool _waveAll;
  late final _Sun sun;
  late final double noon;
  late final double transit;

  Map<String, dynamic> _entry(String? event) =>
      (event == null ? null : _sunAt[event] as Map<String, dynamic>?) ?? const {};

  /// The event's own hour (UT) from `sunAt`: `utc`, or local mean time less the longitude. Null if neither is set.
  double? _hour(String? event) {
    final entry = _entry(event);
    if (entry.containsKey('utc')) return (entry['utc'] as num).toDouble();
    return entry.containsKey('local') ? (entry['local'] as num).toDouble() - lng / 15 : null;
  }

  _Sun _sunFor(String? event) {
    final formula = _entry(event)['formula'] as String?;
    return formula == null ? sun : _sunOn(day, formula);
  }

  bool _tunable(String? event) =>
      event != null &&
      (_sunAt.containsKey(event) ||
          ((_altitudes[event] as num?) ?? 0) != 0 ||
          (event == 'asr' && _asrHours != null) ||
          _waveAll);

  /// The hour (UT) at which the sun reaches [target] on this day, or null if it never does. The event's own tuning
  /// (`sunAt`, `altitudes`) applies only when [tuned].
  double? _iterate(_Target target, bool morning, String? event, double lat, {required bool tuned}) {
    final hours3 = tuned && event == 'asr' ? _asrHours : null;
    final hour = hours3 != null ? hours3[1] : (tuned ? _hour(event) : null);
    final sunOf = tuned ? _sunFor(event) : sun;
    final added = (tuned ? ((_altitudes[event] as num?) ?? 0) : 0) * _degToRad;
    var t = hour ?? transit;
    var noonDecl = event == 'asr' && asrShadow ? sunOf(transit).$1 : null;
    var noonEot = tuned && _entry(event)['equation'] == 'noon' ? sunOf(transit).$2 : null;
    if (hours3 != null) {
      noonDecl = sunOf(hours3[0]).$1;
      noonEot = sunOf(hours3[2]).$2;
    }
    var sinAlt = switch (target) {
      _Altitude(:final degrees) => sin(degrees * _degToRad + added),
      _Shadow() => 0.0,
    };
    final rounds = atMidnight || hour != null ? 1 : 4;
    for (var i = 0; i < rounds; i++) {
      final (decl, eot) = sunOf(t);
      if (target is _Shadow) {
        final d = noonDecl ?? decl;
        // Below the horizon at noon only refraction shows the sun, and nothing casts a shadow.
        if ((lat - d).abs() >= 90) return null;
        sinAlt = sin(atan(1 / (target.factor + tan((lat - d).abs() * _degToRad))) + added);
      }
      final x =
          (sinAlt - sin(lat * _degToRad) * sin(decl * _degToRad)) / (cos(lat * _degToRad) * cos(decl * _degToRad));
      if (!(-1 <= x && x <= 1)) return null;
      final hours = acos(x) / _degToRad / 15;
      t = noon - (noonEot ?? eot) / 60 + (morning ? -hours : hours);
    }
    return t;
  }

  double? _at(_Target target, bool morning, String? event, double lat) {
    final plain = _iterate(target, morning, event, lat, tuned: false);
    if (plain == null || !_tunable(event)) return plain;
    var tuned = _iterate(target, morning, event, lat, tuned: true);
    if (tuned != null && _waveAll) tuned += wave;
    // Far from the authority's own country a fitted setting can move a time by hours: then it is left out.
    return tuned != null && (tuned - plain).abs() * 60 <= 5 ? tuned : plain;
  }

  /// The hour (UT) of [target] for [event], at this place or at the second latitude that the settings name.
  double? solve(_Target target, bool morning, [String? event]) {
    final latitude = ((_latitudes[event] as num?) ?? lat).toDouble();
    final first = _at(target, morning, event, latitude);
    final other = _second[event] as Map<String, dynamic>?;
    if (other == null || first == null) return first;
    final there = _at(target, morning, event, (other['latitude'] as num).toDouble());
    if (there == null) return first;
    final later = there + (other['minutes'] as num) / 60;
    return other['keep'] == 'later' ? max(first, later) : min(first, later);
  }
}

// Moonsighting Committee twilight: (minutes, minutes added at latitude 55) pairs for Fajr, and for each Isha shafaq.
const _mcFajr = <(double, double)>[(75, 28.65), (75, 19.44), (75, 32.74), (75, 48.1)];
const _mcIsha = <String, List<(double, double)>>{
  'general': [(75, 25.6), (75, 2.05), (75, -9.21), (75, 6.14)],
  'ahmer': [(62, 17.4), (62, -7.16), (62, 5.12), (62, 19.44)],
  'abyad': [(75, 25.6), (75, 7.16), (75, 36.84), (75, 81.84)],
};

/// Moonsighting Committee twilight in minutes, by latitude and by days since the winter solstice.
double _seasonal(List<(double, double)> coefficients, double lat, int day) {
  final date = _civil(day);
  final jan1 = _dayNumber(DateTime.utc(date.year, 1, 1));
  final leap = date.year % 4 == 0 && (date.year % 100 != 0 || date.year % 400 == 0);
  final length = leap ? 366 : 365;
  final dayOfYear = day - jan1 + 1;
  final n = (lat >= 0 ? dayOfYear + 10 : dayOfYear - (length - 193)) % length;
  double curve(int i) => coefficients[i].$1 + coefficients[i].$2 / 55 * lat.abs();
  final a = curve(0);
  final b = curve(1);
  final c = curve(2);
  final e = curve(3);
  final segments = [(0, 91, a, b), (91, 46, b, c), (137, 46, c, e), (183, 46, e, c), (229, 46, c, b)];
  for (final (low, span, x, y) in segments) {
    if (n < low + span) return x + (y - x) / span * (n - low);
  }
  return b + (a - b) / 91 * (n - 275);
}

/// Unrounded minutes after local midnight; empty on a polar day or night.
Map<String, double> _compute(Map<String, dynamic> v, int day, _Sky sky) {
  if (v.containsKey('monthly')) return _monthlyTimes(v, v['monthly'] as Map<String, dynamic>, day, sky);
  final times = _computeOn(v, day, sky);
  if (!v.containsKey('year') || times.isEmpty) return times;
  // The authority prints the table of one year every year. Another year's sun may only move a time a little; where it
  // moves it further, far north, it is not the table's.
  final date = _civil(day);
  final tableDay = _dayNumber(DateTime.utc((v['year'] as num).toInt(), date.month, 1)) + date.day - 1;
  final printed = _computeOn(v, tableDay, sky);
  return {
    for (final e in times.entries)
      e.key: printed[e.key] != null && (printed[e.key]! - e.value).abs() <= 5 ? printed[e.key]! : e.value,
  };
}

/// The middle day of the lunar month a day is in, within a day of the calendar's.
int _monthMiddle(int day) {
  final month = ((day - 7.9) / 29.530588861).floor();
  return (7.9 + month * 29.530588861).ceil() + 14;
}

/// The table of another town plus whole minutes, set once per lunar month: the difference between two latitudes on its
/// middle day. Those minutes were printed, so of the caller's options only Asr's shadow has a part in them.
Map<String, double> _monthlyTimes(Map<String, dynamic> v, Map<String, dynamic> monthly, int day, _Sky sky) {
  final base = (
    lat: _num(monthly, 'lat'),
    lng: _num(monthly, 'lng'),
    offset: sky.offset,
    hanafi: sky.hanafi,
    ramadan: sky.ramadan,
    steps: sky.steps,
    elevation: sky.elevation,
    height: sky.height,
    imsakMinutes: sky.imsakMinutes,
  );
  final plain = <String, dynamic>{
    for (final name in ['fajrAngle', 'ishaAngle', 'ishaMinutes'])
      if (v.containsKey(name)) name: v[name],
  };
  final minutes = monthly['minutes'] as Map<String, dynamic>;
  final middle = _monthMiddle(day);
  final printed = (
    lat: base.lat,
    lng: base.lng,
    offset: sky.offset,
    hanafi: sky.hanafi,
    ramadan: false,
    steps: const <Map<String, dynamic>>[],
    elevation: null,
    height: null,
    imsakMinutes: null,
  );
  final there = _computeOn(plain, middle, printed);
  final here = _computeOn({...plain, 'latitudes': monthly['latitudes']}, middle, printed);
  final times = _compute({...v}..remove('monthly'), day, base);
  final ownDay = _computeOn(plain, day, sky);
  if ([times, there, here, ownDay].any((x) => x.isEmpty)) return {};
  final out = <String, double>{};
  times.forEach((name, x) {
    final own = name == 'imsak' || name == 'suhoorEnd' ? 'fajr' : name;
    final (a, b) = (here[own], there[own]);
    if (a != null && b != null) out[name] = x + (a - b + _num(minutes, own) + 0.5).floorToDouble();
  });
  return out..['sunset'] = ownDay['sunset']!;
}

Map<String, double> _computeOn(Map<String, dynamic> v, int day, _Sky sky) {
  final atMidnight = v['sunPosition'] == 'daily_0h_ut';
  final solver = _Solver(day, sky.lat, sky.lng, atMidnight, v);
  double? local(double? ut) => ut == null ? null : (ut + sky.offset) * 60;
  double? solve(_Target target, bool morning, [String? event]) => local(solver.solve(target, morning, event));

  var horizon = _num(v, 'sunriseAltitude', -0.833);
  // From high up the sun is seen longer: whoever sees it has not reached sunset, whatever the ground below has.
  final ground = v['elevationCorrection'] == true ? max(0.0, sky.elevation ?? 0.0) : 0.0;
  final dip = 0.0347 * sqrt(ground + (sky.height ?? 0.0));
  horizon -= dip;
  // A Maghrib set by an angle is lowered by the observer's part of it.
  final lower = dip - 0.0347 * sqrt(ground);
  final sunrise = solve(_Altitude(horizon), true, 'sunrise');
  final sunset = solve(_Altitude(horizon), false, 'sunset');
  if (sunrise == null || sunset == null) {
    Map<String, double> elsewhere(double lat, List<Map<String, dynamic>> steps, double? height) => _computeOn(v, day, (
          lat: lat,
          lng: sky.lng,
          offset: sky.offset,
          hanafi: sky.hanafi,
          ramadan: sky.ramadan,
          steps: steps,
          elevation: sky.elevation,
          height: height,
          imsakMinutes: sky.imsakMinutes,
        ));
    // The sun sets for the ground below, but never for someone this high: Dhuhr and Asr are all they have.
    if (lower > 0 &&
        solve(_Altitude(horizon + lower), true, 'sunrise') != null &&
        solve(_Altitude(horizon + lower), false, 'sunset') != null) {
      return elsewhere(sky.lat, sky.steps, 0)..removeWhere((name, _) => name != 'dhuhr' && name != 'asr');
    }
    // No day or no night to share out: the whole day is that of the nearest latitude, if the caller chose that rule.
    if (v.containsKey('seasonalRule')) return {};
    for (final step in sky.steps) {
      if (step['kind'] == 'nearest_latitude') return elsewhere(_nearest(step, sky.lat), const [], sky.height);
    }
    return {};
  }

  final north = v['north'] as Map<String, dynamic>?;
  final extra = north != null && sky.lat >= (north['latitude'] as num) ? (north['minutes'] as num).toDouble() : 0.0;
  final plain = v.containsKey('altitudes') || v.containsKey('latitudes') ? solve(_Altitude(horizon), false) : null;
  final r = <String, double>{
    'sunrise': sunrise + _num(v, 'sunriseSafetyMinutes') - extra,
    'sunset': plain ?? sunset,
    'dhuhr': (solver.transit + solver.wave + sky.offset) * 60 + _num(v, 'dhuhrSafetyMinutes') + extra,
  };
  final shadow = _Shadow(sky.hanafi ? 2 : 1);
  final asr = solve(shadow, false, 'asr');
  if (asr != null) r['asr'] = asr + _num(v, 'asrSafetyMinutes') + extra;
  final maghrib = v.containsKey('maghribAngle')
      ? solve(_Altitude(-_num(v, 'maghribAngle') - lower), false, 'maghrib')
      : sunset + _num(v, 'maghribMinutes');
  if (maghrib != null) {
    r['maghrib'] =
        maghrib + _num(v, 'maghribSafetyMinutes') + extra + (sky.ramadan ? _num(v, 'maghribRamadanMinutes') : 0.0);
  }

  var fajr = v.containsKey('fajrAngle') ? solve(_Altitude(-_num(v, 'fajrAngle')), true, 'fajr') : null;
  double? isha;
  if (v.containsKey('ishaAngle')) {
    isha = solve(_Altitude(-_num(v, 'ishaAngle')), false, 'isha');
  } else if (v.containsKey('ishaMinutes')) {
    // Ramadan's Isha interval replaces the usual one when the Ramadan value is set (and not zero).
    final ramadanIsha = sky.ramadan ? (v['ishaRamadanMinutes'] as num?)?.toDouble() : null;
    isha = sunset + (ramadanIsha != null && ramadanIsha != 0 ? ramadanIsha : _num(v, 'ishaMinutes'));
  }

  if (v.containsKey('seasonalRule')) {
    final fixed = v.containsKey('ishaMinutes');
    if (sky.lat.abs() >= 55) {
      // A seventh of the night replaces the angle.
      final seventh = (sunrise + 1440 - sunset) / 7;
      fajr = sunrise - seventh;
      isha = fixed ? isha : sunset + seventh;
    }
    final fajrLimit = sunrise - _seasonal(_mcFajr, sky.lat, day);
    fajr = fajr == null ? fajrLimit : max(fajr, fajrLimit);
    if (!fixed) {
      final ishaLimit = sunset + _seasonal(_mcIsha[v['shafaq'] as String]!, sky.lat, day);
      isha = isha == null ? ishaLimit : min(isha, ishaLimit);
    }
  }

  // The steps refine a rule only where the seasonal rule does not apply.
  final steps = v.containsKey('seasonalRule') ? const <Map<String, dynamic>>[] : sky.steps;
  for (final step in steps) {
    final from = step['appliesFrom'] as String?;
    final until = step['appliesUntil'] as String?;
    if (from != null && until != null) {
      final today = _isoDate(day).substring(5);
      if (!_inWindow(today, from, until)) continue;
    }
    final prayers = step['prayers'];
    final forFajr = prayers == 'fajr' || prayers == 'both';
    final forIsha = prayers == 'isha' || prayers == 'both';
    if (step['kind'] == 'fixed_minutes') {
      final trigger = (step['triggerAngle'] ?? v['fajrAngle']) as num?;
      // Fajr's night ends this morning, Isha's the next.
      final night = forIsha ? _Solver(day + 1, sky.lat, sky.lng, atMidnight, const {}) : solver;
      if (trigger != null && night.solve(_Altitude(-trigger.toDouble()), true) == null) {
        if (forFajr) {
          fajr = sunrise + _num(step, 'minutes');
        } else {
          isha = sunset + _num(step, 'minutes');
        }
      }
      continue;
    }
    if (step['kind'] == 'nearest_latitude') {
      // Only a sign that never appears is replaced: by its share of the night where it does appear.
      final there = _Solver(day, _nearest(step, sky.lat), sky.lng, atMidnight, const {});
      final rise = there.solve(_Altitude(horizon), true);
      final set = there.solve(_Altitude(horizon), false);
      if (rise == null || set == null) continue;
      final scale = (sunrise + 1440 - sunset) / (rise + 24 - set);
      if (fajr == null && v.containsKey('fajrAngle')) {
        final dawn = there.solve(_Altitude(-_num(v, 'fajrAngle')), true);
        if (dawn != null) fajr = sunrise - (rise - dawn) * scale;
      }
      if (isha == null && v.containsKey('ishaAngle')) {
        final dusk = there.solve(_Altitude(-_num(v, 'ishaAngle')), false);
        if (dusk != null) isha = sunset + (dusk - set) * scale;
      }
      // Where the sun is too low for a shadow, or Asr would fall together with Dhuhr, Asr takes its usual share of the
      // afternoon.
      final usual = (r['asr'] ?? double.negativeInfinity) < r['dhuhr']! + 1 ? there.solve(shadow, false) : null;
      if (usual != null) {
        final noon = (solver.transit + sky.offset) * 60;
        final share = (usual - there.transit) / (set - there.transit);
        r['asr'] = noon + share * (sunset - noon) + _num(v, 'asrSafetyMinutes') + extra;
      }
      continue;
    }
    // Twilight capped at a share of the night.
    final following = step['night'] == 'coming'
        ? local(_Solver(day + 1, sky.lat, sky.lng, atMidnight, v).solve(_Altitude(horizon), true, 'sunrise'))
        : null;
    final nightLength = (following ?? sunrise) + 1440 - sunset;
    final angleBased = step['kind'] == 'angle_based';
    double share(num? angle) => (angleBased ? angle! / 60 : (step['fraction'] as num).toDouble()) * nightLength;
    if (forFajr && (!angleBased || v.containsKey('fajrAngle'))) {
      final part = share(v['fajrAngle'] as num?);
      if (fajr == null || sunrise - fajr > part) fajr = sunrise - part;
    }
    if (forIsha && v.containsKey('ishaAngle')) {
      final part = share(v['ishaAngle'] as num);
      if (isha == null || isha - sunset > part) isha = sunset + part;
    }
  }

  if (fajr != null) {
    final margin = _num(v, 'fajrSafetyMinutes');
    final fajrTime = fajr + margin;
    r['fajr'] = fajrTime;
    final imsakMinutes = sky.imsakMinutes;
    if (imsakMinutes != null) r['imsak'] = fajrTime - imsakMinutes;
    r['suhoorEnd'] = min(r['imsak'] ?? double.infinity, fajr + min(0.0, margin));
  }
  if (isha != null) r['isha'] = isha + _num(v, 'ishaSafetyMinutes');
  return r;
}

/// The latitude a `nearest_latitude` step refers to, in the hemisphere of [lat].
double _nearest(Map<String, dynamic> step, double lat) => lat > 0 ? _num(step, 'latitude') : -_num(step, 'latitude');

/// Whether [today] (`'MM-DD'`) is in the window from [from] to [until], which may wrap around the year's end.
bool _inWindow(String today, String from, String until) => from.compareTo(until) <= 0
    ? today.compareTo(from) >= 0 && today.compareTo(until) <= 0
    : today.compareTo(from) >= 0 || today.compareTo(until) <= 0;

/// A list of JSON objects from the data (versions, towns or high-latitude steps); empty if absent.
List<Map<String, dynamic>> _maps(Object? list) => [
  for (final item in (list as List?) ?? const []) item as Map<String, dynamic>,
];

double _num(Map<String, dynamic> v, String key, [double fallback = 0]) => ((v[key] as num?) ?? fallback).toDouble();

// BEGIN DATA (generated by scripts/build-drop-in.mjs)
const String _data =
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
    r'],[73657,30],[74012,29],[74366,30],[74720,30]]}';
// END DATA

final Map<String, dynamic> _rules = jsonDecode(_data) as Map<String, dynamic>;
final Map<String, Map<String, dynamic>> _methods = {
  for (final e in (_rules['methods'] as Map<String, dynamic>).entries) e.key: e.value as Map<String, dynamic>,
};
final Map<String, List<Map<String, dynamic>>> _highLatitudeRules = {
  for (final e in (_rules['highLatitudeRules'] as Map<String, dynamic>).entries) e.key: _maps(e.value),
};
final List<(int, int)> _ramadan = [
  for (final e in _rules['ramadan'] as List) ((e[0] as num).toInt(), (e[1] as num).toInt()),
];

/// The version of the calculation data.
final String version = _rules['version'] as String;
