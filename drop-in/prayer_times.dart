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

/// Hours between two steps of the solver that count as the same time.
const _settled = 1e-6;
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
    this.ishaRoom,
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
  /// `'nearest-latitude'`, `'nearest-latitude-minutes'`, `'tatarstan'` or `'wifaq-ul-ulama'`. Null means the method's own
  /// rule if it has one, else `'none'`.
  final String? highLatitude;

  /// `'cautious'`: never before the authority's published time. `'closest'`: nearest to it.
  final String match;

  /// Metres. Used only by methods that correct for elevation.
  final double? elevation;

  /// Metres above the surrounding horizon, for someone up a tower or a mountain or in an aircraft. Moves sunrise,
  /// sunset, Maghrib and the end of suhoor, and what a method counts from them.
  final double? height;

  /// Imsak as minutes before Fajr, from 0 to 120, rounded down by most methods. Without it [PrayerTimes.imsak] is null.
  final double? imsakMinutes;

  /// Overrides the Ramadan detection, which uses the Umm al-Qura calendar.
  final bool? ramadan;

  /// Minutes to add to each time, for example `{'dhuhr': 2}`. Null values are ignored.
  final Map<String, num?>? adjustments;

  /// Minutes needed to pray Isha before the next Fajr, from 0 to 120. With a nearest-latitude rule, an Isha angle
  /// that leaves no more is replaced as if twilight lasted all night. Null means 0: only one that leaves nothing.
  final double? ishaRoom;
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
  const NightParts({required this.firstThird, required this.midnight, required this.lastThird, required this.lastSixth});

  /// When the first third ends, rounded down. All parts are null where the date has no sunset or the night no Fajr.
  final DateTime? firstThird;

  /// Halfway from sunset to the next Fajr, rounded down.
  final DateTime? midnight;

  /// When the last third of that night begins, rounded up.
  final DateTime? lastThird;

  /// When the last sixth begins, rounded up.
  final DateTime? lastSixth;
}

/// Parts of the day from Fajr to sunset on one local date, as UTC instants.
final class DayParts {
  const DayParts({required this.quarter, required this.middle});

  /// When a quarter has passed, rounded up. Null where the date has no Fajr or no sunset.
  final DateTime? quarter;

  /// Halfway, rounded down.
  final DateTime? middle;
}

/// Prayer times of one place on one local date.
PrayerTimes prayerTimes(PrayerOptions options) {
  final o = _Options(options);
  final day = _dayAsked(options);
  return _result(_isoDate(day), options.date is String && _skipped(day, options.timeZone) ? {} : _timesOn(o, day));
}

/// Parts of the night that begins at the date's sunset and ends at the next Fajr. Options as for [prayerTimes].
NightParts nightParts(PrayerOptions options) {
  final o = _Options(options);
  final day = _dayAsked(options);
  final zone = options.timeZone;
  final start = options.date is String && _skipped(day, zone) ? null : _uncapped(o, day)['sunset'];
  final end = start == null ? null : _uncapped(o, _skipped(day + 1, zone) ? day + 2 : day + 1)['fajr'];
  if (start == null || end == null || end <= start) {
    return const NightParts(firstThird: null, midnight: null, lastThird: null, lastSixth: null);
  }
  final night = end - start;
  return NightParts(
    firstThird: _instant(((start + night / 3) / _msPerMinute).floorToDouble() * _msPerMinute),
    midnight: _instant(((start + night / 2) / _msPerMinute).floorToDouble() * _msPerMinute),
    lastThird: _instant(((end - night / 3) / _msPerMinute).ceilToDouble() * _msPerMinute),
    lastSixth: _instant(((end - night / 6) / _msPerMinute).ceilToDouble() * _msPerMinute),
  );
}

/// Parts of the day from the date's Fajr to its sunset. Options as for [prayerTimes].
DayParts dayParts(PrayerOptions options) {
  final times = prayerTimes(options);
  final start = times.fajr?.millisecondsSinceEpoch;
  final end = times.sunset?.millisecondsSinceEpoch;
  if (start == null || end == null || end <= start) return const DayParts(quarter: null, middle: null);
  final day = end - start;
  return DayParts(
    quarter: _instant(((start + day / 4) / _msPerMinute).ceilToDouble() * _msPerMinute),
    middle: _instant(((start + day / 2) / _msPerMinute).floorToDouble() * _msPerMinute),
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
    final ishaRoom = options.ishaRoom;
    if (ishaRoom != null) _inRange('ishaRoom', ishaRoom, 0, 120);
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
  var isha = times['isha'];
  // On short nights both can fall near the middle of the night, and margins can push Isha past the next day's Fajr.
  if (isha != null && !(dhuhr != null && isha - dhuhr < 9 * _msPerHour)) {
    final fajr = _uncapped(o, day + 1)['fajr'];
    if (fajr != null && fajr - isha <= (o.options.ishaRoom ?? 0) * _msPerMinute) {
      // Too little is left to pray it in: a rule that borrows a twilight borrows this one too.
      isha = _uncapped(o, day, borrowIsha: o.options.ishaRoom ?? 0)['isha'];
      times.remove('isha');
      if (isha != null) times['isha'] = isha;
    }
    if (fajr != null && isha != null && fajr < isha) {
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

Map<String, double> _uncapped(_Options o, int day, {double? borrowIsha}) {
  final place = _settings(o, day);
  final own = o.options.highLatitude == null || o.options.highLatitude == o.method['highLatitude'];
  final v = own ? ({...place.settings}..remove('ruleMargins')) : place.settings;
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
    borrowIsha: borrowIsha,
  ));

  final roundings = (v['roundings'] as Map<String, dynamic>?) ?? const {};
  final rounding = (v['rounding'] as String?) ?? 'nearest';
  final rounded = {
    for (final e in t.entries)
      e.key: _round(e.value, e.key, e.key == 'suhoorEnd' ? 'down' : (roundings[e.key] as String?) ?? rounding),
  };
  // Sunset rounds up, and Maghrib may not.
  final late = (t['maghrib'] ?? double.negativeInfinity) >= (t['sunset'] ?? double.infinity);
  if (late && rounded['maghrib']! < rounded['sunset']!) rounded['sunset'] = rounded['maghrib']!;
  // Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next.
  // Such a time means nothing.
  final asr = rounded['asr'];
  final evening = min(rounded['maghrib'] ?? double.infinity, rounded['sunset'] ?? double.infinity);
  if (asr != null && (asr <= rounded['dhuhr']! || asr >= evening)) rounded.remove('asr');
  if (rounded.containsKey('sunrise')) {
    final sunrise = rounded['sunrise']!;
    final dhuhr = rounded['dhuhr']!;
    final sunset = rounded['sunset'];
    final maghrib = rounded['maghrib'];
    final fajr = rounded['fajr'];
    if (fajr != null && fajr >= sunrise) {
      for (final name in ['fajr', 'suhoorEnd', 'imsak']) {
        rounded.remove(name);
      }
    }
    if (dhuhr <= sunrise || dhuhr >= (sunset ?? double.infinity)) rounded.remove('dhuhr');
    final isha = rounded['isha'];
    if (isha != null && isha <= (maghrib ?? sunset ?? double.negativeInfinity)) rounded.remove('isha');
    if (sunrise >= (sunset ?? double.infinity)) rounded.remove('sunrise');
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
  double? borrowIsha,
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
    var equation = 0.0;
    // Cosine of the hour angle at which the sun of a moment is at the altitude.
    double cosHour(double moment) {
      final (decl, eot) = sunOf(moment);
      equation = (noonEot ?? eot) / 60;
      if (target is _Shadow) {
        final d = noonDecl ?? decl;
        // Below the horizon at noon only refraction shows the sun, and nothing casts a shadow.
        if ((lat - d).abs() >= 90) return double.nan;
        sinAlt = sin(atan(1 / (target.factor + tan((lat - d).abs() * _degToRad))) + added);
      }
      return (sinAlt - sin(lat * _degToRad) * sin(decl * _degToRad)) / (cos(lat * _degToRad) * cos(decl * _degToRad));
    }

    final once = atMidnight || hour != null;
    var step = double.infinity;
    for (var i = 0; i < (once ? 1 : 4); i++) {
      final x = cosHour(t);
      if (!(-1 <= x && x <= 1)) {
        if (once) return null;
        step = double.infinity;
        break;
      }
      final hours = acos(x) / _degToRad / 15;
      final next = noon - equation + (morning ? -hours : hours);
      step = (next - t).abs();
      t = next;
    }
    if (once || step < _settled) return t;
    // On the first and last days of an event the sun of noon does not get there, but that of the event itself may: it is
    // looked for between noon, when the sun is above the altitude, and midnight, when it is below.
    var above = transit;
    var below = transit + (morning ? -12 : 12);
    if (!(cosHour(above) <= 1 && cosHour(below) >= -1)) return null;
    for (var i = 0; i < 30; i++) {
      final middle = (above + below) / 2;
      final x = cosHour(middle);
      if (cos((middle - noon + equation) * 15 * _degToRad) > x) {
        above = middle;
      } else {
        below = middle;
      }
    }
    return (above + below) / 2;
  }

  double? _at(_Target target, bool morning, String? event, double lat) {
    final plain = _iterate(target, morning, event, lat, tuned: false);
    if (plain == null || !_tunable(event)) return plain;
    var tuned = _iterate(target, morning, event, lat, tuned: true);
    if (tuned != null && _waveAll) tuned += wave;
    // Where the sun never gets to the fitted altitude, the event is past the last moment it could be: outside the day's
    // middle, or towards noon for a sun that is hardly up.
    tuned ??= ((plain - transit).abs() > 6) == morning ? double.negativeInfinity : double.infinity;
    // Far from the authority's own country a fitted setting can move a time by hours: it is held at 5 minutes.
    return min(max(tuned, plain - 5 / 60), plain + 5 / 60);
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

/// Some authorities' own Maghrib is up to 0.7 minutes before the sunset calculated here. Far from its authority a fitted
/// one could fall well before: it may not. Sunset is never shown after Maghrib.
Map<String, double> _keepSunset(Map<String, dynamic> v, Map<String, double> r) {
  final (maghrib, sunset) = (r['maghrib'], r['sunset']);
  if (maghrib == null || sunset == null || maghrib >= sunset) return r;
  var kept = maghrib;
  if (sunset - maghrib > 0.7) {
    // A caller's own margin may do that; a fitted setting may not.
    if (!['altitudes', 'latitudes', 'year'].any(v.containsKey)) return r;
    kept = sunset - 0.7;
  }
  return r
    ..['maghrib'] = kept
    ..['sunset'] = kept;
}

/// Unrounded minutes after local midnight; empty on a polar day or night.
Map<String, double> _compute(Map<String, dynamic> v, int day, _Sky sky) {
  if (v.containsKey('monthly')) return _monthlyTimes(v, v['monthly'] as Map<String, dynamic>, day, sky);
  final times = _computeOn(v, day, sky);
  if (!v.containsKey('year') || times.isEmpty) return times;
  // The authority prints the table of one year every year. Another year's sun may only move a time a little, also far
  // north, where it would move it further.
  final date = _civil(day);
  final tableDay = _dayNumber(DateTime.utc((v['year'] as num).toInt(), date.month, 1)) + date.day - 1;
  final printed = _computeOn(v, tableDay, sky);
  return _keepSunset(v, {
    for (final e in times.entries)
      e.key: e.value + min(max((printed[e.key] ?? e.value) - e.value, -5.0), 5.0),
  });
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
    borrowIsha: sky.borrowIsha,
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
    borrowIsha: null,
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
  final sunset = ownDay['sunset'];
  out.remove('sunset');
  if (sunset != null) out['sunset'] = sunset; // not for someone so high up that the sun never sets
  return _keepSunset(v, out);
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
          borrowIsha: sky.borrowIsha,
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
  final dawn = fajr;
  double? isha;
  if (v.containsKey('ishaAngle')) {
    isha = solve(_Altitude(-_num(v, 'ishaAngle')), false, 'isha');
  } else if (v.containsKey('ishaMinutes')) {
    // Ramadan's Isha interval replaces the usual one when the Ramadan value is set.
    final ramadanIsha = sky.ramadan ? (v['ishaRamadanMinutes'] as num?)?.toDouble() : null;
    isha = sunset + (ramadanIsha ?? _num(v, 'ishaMinutes'));
  }

  _keepSunset(v, r);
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
  final (fajrByAngle, ishaByAngle) = (fajr, isha);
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
      final night = sunrise + 1440 - sunset;
      final first = v.containsKey('fajrAngle') ? there.solve(_Altitude(-_num(v, 'fajrAngle')), true) : null;
      final last = v.containsKey('ishaAngle') ? there.solve(_Altitude(-_num(v, 'ishaAngle')), false) : null;
      final morning = first == null ? 0.0 : rise - first;
      final evening = last == null ? 0.0 : last - set;
      // As many minutes as there, or the same share of the night: also where the minutes do not fit beside the other sign.
      final setIsha = sky.borrowIsha == null ? isha : null;
      final taken =
          (setIsha == null ? evening * 60 : setIsha - sunset) + (fajr == null ? morning * 60 : sunrise - fajr);
      final fits = step['take'] == 'minutes' && taken + (sky.borrowIsha ?? 0) < night;
      final scale = fits ? 60.0 : night / (rise + 24 - set);
      if (fajr == null && first != null) fajr = sunrise - morning * scale;
      if (setIsha == null && last != null) isha = sunset + evening * scale;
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

  // A rule the caller chose takes the authority's own margins: the fitted ones belong to a twilight not used then.
  final margins = v['ruleMargins'] as Map<String, dynamic>?;
  if (fajr != null) {
    final margin = margins == null || fajr == fajrByAngle ? _num(v, 'fajrSafetyMinutes') : _num(margins, 'fajr');
    final fajrTime = fajr + margin;
    r['fajr'] = fajrTime;
    final imsakMinutes = sky.imsakMinutes;
    if (imsakMinutes != null) r['imsak'] = fajrTime - imsakMinutes;
    // Whoever is high up sees the dawn earlier too. Only the end of eating follows it: Fajr is the dawn on the ground.
    // Where no night is dark enough for that, eating ends when the sun is lowest.
    final seen = lower > 0 && fajr == dawn
        ? solve(_Altitude(-_num(v, 'fajrAngle') - lower), true, 'fajr') ?? (solver.transit + sky.offset) * 60 - 720
        : fajr;
    r['suhoorEnd'] = min(r['imsak'] ?? double.infinity, seen + min(0.0, margin));
  }
  if (isha != null) {
    r['isha'] = isha + (margins == null || isha == ishaByAngle ? _num(v, 'ishaSafetyMinutes') : _num(margins, 'isha'));
  }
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
    r']]}';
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
