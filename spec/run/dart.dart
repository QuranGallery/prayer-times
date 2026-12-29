// Checks drop-in/prayer_times.dart against spec/cases.json, with the same comparisons as spec/run/python.py:
// times within 1e-4 minutes, qibla within 1e-5 degrees, and every invalid option refused.
//
// Run from the repository root:  mise x flutter@3.44.4 -- dart run spec/run/dart.dart
// Prints up to 20 failures, then "dart: N cases, M failures", and exits 1 when any case fails.
//
// Compiled to JavaScript, dart:io cannot read the file, so the cases are given at compile time. They must be compact:
// the compiler crashes on the line breaks of the file. Linux limits one argument to 128 KB, less than the cases.
//   dart compile js --define="CASES_JSON=$(jq -c . spec/cases.json)" -o /tmp/prayer-times-js/dart.js spec/run/dart.dart
//   node /tmp/prayer-times-js/dart.js
import 'dart:convert';
import 'dart:io';

import '../../drop-in/prayer_times.dart';

/// True when compiled to JavaScript, where ints are doubles.
final bool onWeb = identical(0, 0.0);

/// The cases as text when compiled with --define=CASES_JSON; empty on the VM, which reads spec/cases.json.
const _compiledCases = String.fromEnvironment('CASES_JSON');

final _failures = <String>[];

void main() {
  final cases = jsonDecode(_casesText()) as Map<String, dynamic>;
  var total = 0;

  for (final item in cases['times'] as List<dynamic>) {
    total++;
    final row = item as List<dynamic>;
    final o = row[0] as Map<String, dynamic>;
    final expected = row[1] as Map<String, dynamic>;
    try {
      final t = prayerTimes(optionsOf(o));
      final midnight = DateTime.parse('${t.date}T00:00:00Z');
      final got = {
        'imsak': t.imsak,
        'suhoorEnd': t.suhoorEnd,
        'fajr': t.fajr,
        'sunrise': t.sunrise,
        'dhuhr': t.dhuhr,
        'asr': t.asr,
        'sunset': t.sunset,
        'maghrib': t.maghrib,
        'isha': t.isha,
      };
      for (final MapEntry(:key, :value) in expected.entries) {
        final at = got[key];
        final minutes = value as num?;
        final gotMinutes = at == null ? null : at.difference(midnight).inMilliseconds / 60000;
        final mismatch =
            (gotMinutes == null) != (minutes == null) || (gotMinutes != null && (gotMinutes - minutes!).abs() > 1e-4);
        if (mismatch) {
          fail('times ${jsonEncode(o)} $key: got ${gotMinutes ?? 'none'}, expected ${minutes ?? 'none'}');
        }
      }
    } catch (error) {
      fail('times ${jsonEncode(o)}: threw $error');
    }
  }

  for (final item in cases['now'] as List<dynamic>) {
    total++;
    final row = item as List<dynamic>;
    final o = row[0] as Map<String, dynamic>;
    try {
      final n = prayerAt(optionsOf(o), DateTime.parse(row[1] as String));
      final wantNextAt = row[4] == null ? null : DateTime.parse(row[4] as String);
      final sameNextAt = sameInstant(n.nextAt, wantNextAt);
      if (n.current != row[2] || n.next != row[3] || !sameNextAt) {
        fail('now ${jsonEncode(row)}: got ${n.current}, ${n.next}, ${n.nextAt?.toIso8601String()}');
      }
    } catch (error) {
      fail('now ${jsonEncode(row)}: threw $error');
    }
  }

  final partsOf = <String, List<DateTime?> Function(PrayerOptions)>{
    'night': (options) {
      final parts = nightParts(options);
      return [parts.firstThird, parts.midnight, parts.lastThird, parts.lastSixth];
    },
    'day': (options) {
      final parts = dayParts(options);
      return [parts.quarter, parts.middle];
    },
  };
  partsOf.forEach((kind, parts) {
    for (final item in cases[kind] as List<dynamic>) {
      total++;
      final row = item as List<dynamic>;
      final o = row[0] as Map<String, dynamic>;
      try {
        final midnight = DateTime.parse('${o['date']}T00:00:00Z');
        final got = [
          for (final at in parts(optionsOf(o))) at == null ? null : at.difference(midnight).inMilliseconds / 60000,
        ];
        for (var i = 0; i < got.length; i++) {
          if (got[i] != row[i + 1]) fail('$kind ${jsonEncode(row)}: got $got');
        }
      } catch (error) {
        fail('$kind ${jsonEncode(row)}: threw $error');
      }
    }
  });

  for (final item in cases['qibla'] as List<dynamic>) {
    total++;
    final row = item as List<dynamic>;
    final degrees = (row[2] as num).toDouble();
    try {
      final got = qibla((row[0] as num).toDouble(), (row[1] as num).toDouble());
      if ((got - degrees).abs() > 1e-5) fail('qibla ${jsonEncode(row)}: got $got, expected $degrees');
    } catch (error) {
      fail('qibla ${jsonEncode(row)}: threw $error');
    }
  }

  final valid = cases['valid'] as Map<String, dynamic>;
  for (final item in cases['invalid'] as List<dynamic>) {
    total++;
    final bad = item as Map<String, dynamic>;
    try {
      prayerTimes(optionsOf({...valid, ...bad}));
      fail('accepted ${jsonEncode(bad)}');
    } on ArgumentError {
      // Refused, as it must be.
    } catch (error) {
      fail('invalid ${jsonEncode(bad)}: threw $error, not an ArgumentError');
    }
  }

  print(_failures.take(20).join('\n'));
  print('dart: $total cases, ${_failures.length} failures');
  if (_failures.isNotEmpty) {
    if (onWeb) throw StateError('${_failures.length} failures');
    exitCode = 1;
  }
}

void fail(String message) => _failures.add(message);

String _casesText() => _compiledCases.isNotEmpty
    ? _compiledCases
    : File.fromUri(Platform.script.resolve('../cases.json')).readAsStringSync();

bool sameInstant(DateTime? a, DateTime? b) => a == null || b == null ? a == b : a.isAtSameMomentAs(b);

/// The options of one case, as the library takes them. Method parameters arrive as a map, as in the cases.
PrayerOptions optionsOf(Map<String, dynamic> o) {
  final method = o['method'];
  return PrayerOptions(
    lat: (o['lat'] as num).toDouble(),
    lng: (o['lng'] as num).toDouble(),
    timeZone: zoneFor(o['timeZone'] as String),
    method: method is Map<String, dynamic> ? MethodParameters.fromJson(method) : method as String,
    date: o['date'],
    asr: (o['asr'] as String?) ?? 'standard',
    highLatitude: o['highLatitude'] as String?,
    match: (o['match'] as String?) ?? 'cautious',
    elevation: (o['elevation'] as num?)?.toDouble(),
    height: (o['height'] as num?)?.toDouble(),
    imsakMinutes: (o['imsakMinutes'] as num?)?.toDouble(),
    ramadan: o['ramadan'] as bool?,
    adjustments: (o['adjustments'] as Map<String, dynamic>?)?.map((k, v) => MapEntry(k, v as num?)),
    ishaRoom: (o['ishaRoom'] as num?)?.toDouble(),
  );
}

/// The zone of a case. The zones with IANA names have no database here, so their past offsets are written out below.
/// A name without a rule goes to PlaceZone.offset, which refuses it.
PlaceZone zoneFor(String name) {
  final rules = _zoneRules[name];
  if (rules == null) return PlaceZone.offset(name);
  return PlaceZone.custom((utc) {
    for (final (from, until, minutes) in rules) {
      if (!utc.isBefore(from) && utc.isBefore(until)) return Duration(minutes: minutes);
    }
    throw StateError('$name has no rule written for $utc');
  });
}

/// An era: UTC instants from [from] up to [until], with the offset in minutes.
(DateTime, DateTime, int) _era(String from, String until, int minutes) =>
    (DateTime.parse(from), DateTime.parse(until), minutes);

/// A zone whose offset has not changed since 2000.
List<(DateTime, DateTime, int)> _fixed(int minutes) => [_era('2000-01-01T00:00Z', '2100-01-01T00:00Z', minutes)];

/// The offsets of the zones the cases name, from their published rules. Each era reaches a few days past the case dates,
/// as the calculation looks at the days either side.
final _zoneRules = <String, List<(DateTime, DateTime, int)>>{
  'Europe/London': [
    _era('2023-12-01T00:00Z', '2024-03-31T01:00Z', 0),
    _era('2024-03-31T01:00Z', '2024-10-27T01:00Z', 60),
    _era('2024-10-27T01:00Z', '2025-02-01T00:00Z', 0),
  ],
  'America/New_York': [
    _era('2023-12-01T00:00Z', '2024-03-10T07:00Z', -300),
    _era('2024-03-10T07:00Z', '2024-11-03T06:00Z', -240),
    _era('2024-11-03T06:00Z', '2025-02-01T00:00Z', -300),
  ],
  'Africa/Casablanca': [
    _era('2023-12-01T00:00Z', '2024-03-10T02:00Z', 60),
    _era('2024-03-10T02:00Z', '2024-04-14T02:00Z', 0),
    _era('2024-04-14T02:00Z', '2025-02-01T00:00Z', 60),
  ],
  'Africa/Cairo': [
    _era('2023-12-01T00:00Z', '2024-04-25T22:00Z', 120),
    _era('2024-04-25T22:00Z', '2024-10-31T21:00Z', 180),
    _era('2024-10-31T21:00Z', '2025-02-01T00:00Z', 120),
  ],
  'Australia/Lord_Howe': [
    _era('2023-12-01T00:00Z', '2024-04-06T15:00Z', 660),
    _era('2024-04-06T15:00Z', '2024-10-05T15:30Z', 630),
    _era('2024-10-05T15:30Z', '2025-02-01T00:00Z', 660),
  ],
  'Pacific/Apia': [
    _era('2011-09-24T14:00Z', '2011-12-30T10:00Z', -600),
    _era('2011-12-30T10:00Z', '2012-01-15T00:00Z', 840),
    _era('2020-01-01T00:00Z', '2020-04-04T14:00Z', 840),
    _era('2020-04-04T14:00Z', '2020-09-26T14:00Z', 780),
    _era('2020-09-26T14:00Z', '2021-01-01T00:00Z', 840),
  ],
  'Asia/Kathmandu': _fixed(345),
  'Pacific/Kiritimati': _fixed(840),
  'Asia/Riyadh': _fixed(180),
};
