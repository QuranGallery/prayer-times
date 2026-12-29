// Checks drop-in/PrayerTimes.swift against spec/cases.json. Usage: spec/run/swift.sh [swiftc flags]
import Foundation

struct Failure: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

/// A JSON value. Booleans stay apart from numbers, which a plain JSON-to-Any conversion would not.
enum JSON: Decodable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSON])
  case object([String: JSON])

  init(from decoder: Decoder) throws {
    let single = try decoder.singleValueContainer()
    if single.decodeNil() {
      self = .null
    } else if let flag = try? single.decode(Bool.self) {
      self = .bool(flag)
    } else if let number = try? single.decode(Double.self) {
      self = .number(number)
    } else if let text = try? single.decode(String.self) {
      self = .string(text)
    } else if let items = try? single.decode([JSON].self) {
      self = .array(items)
    } else {
      self = .object(try single.decode([String: JSON].self))
    }
  }

  var text: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  var number: Double? {
    if case .number(let value) = self { return value }
    return nil
  }

  var flag: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  var list: [JSON]? {
    if case .array(let items) = self { return items }
    return nil
  }

  var dictionary: [String: JSON]? {
    if case .object(let fields) = self { return fields }
    return nil
  }
}

/// Days since 1970-01-01 of "YYYY-MM-DD" (integer arithmetic, as the library does it).
func dayNumber(_ iso: String) throws -> Int {
  let parts = iso.split(separator: "-").compactMap { Int($0) }
  guard parts.count == 3 else { throw Failure("bad date \(iso)") }
  let (year, month, day) = (parts[0], parts[1], parts[2])
  let y = month <= 2 ? year - 1 : year
  let era = (y >= 0 ? y : y - 399) / 400
  let yearOfEra = y - era * 400
  let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
  let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
  return era * 146_097 + dayOfEra - 719_468
}

/// Milliseconds since 1970 of "YYYY-MM-DDTHH:MM:SS.sssZ".
func milliseconds(_ iso: String) throws -> Int {
  let halves = iso.dropLast().split(separator: "T")
  guard halves.count == 2 else { throw Failure("bad instant \(iso)") }
  let clock = halves[1].split(separator: ":")
  guard clock.count == 3 else { throw Failure("bad instant \(iso)") }
  let seconds = clock[2].split(separator: ".")
  guard seconds.count == 2, let millis = Int(seconds[1]), let minutes = Int(clock[1]),
    let hours = Int(clock[0]),
    let secs = Int(seconds[0])
  else {
    throw Failure("bad instant \(iso)")
  }
  let day = try dayNumber(String(halves[0]))
  return ((day * 24 + hours) * 60 + minutes) * 60_000 + secs * 1000 + millis
}

/// The method's parameters with nulls left out, as the library takes them.
func native(_ fields: [String: JSON]) -> [String: Any] {
  var out: [String: Any] = [:]
  for (name, value) in fields {
    switch value {
    case .null: continue
    case .bool(let flag): out[name] = flag
    case .number(let number): out[name] = number
    case .string(let text): out[name] = text
    // Arrays and objects are refused by the library as a wrong type.
    case .array, .object: out[name] = String(describing: value)
    }
  }
  return out
}

let optionNames: Set<String> = [
  "lat", "lng", "timeZone", "method", "date", "asr", "highLatitude", "match", "elevation", "height",
  "imsakMinutes", "ramadan",
  "adjustments", "ishaRoom",
]

/// The options of one case, as a caller would pass them.
func options(_ object: [String: JSON]) throws -> PrayerOptions {
  if let unknown = object.keys.first(where: { !optionNames.contains($0) }) {
    throw Failure("unknown option \(unknown)")
  }
  guard let lat = object["lat"]?.number, let lng = object["lng"]?.number,
    let zone = object["timeZone"]?.text, let method = object["method"]
  else {
    throw Failure("missing a required option")
  }
  let choice: PrayerMethod
  switch method {
  case .string(let id): choice = .id(id)
  case .object(let fields): choice = .parameters(try PrayerCalculator.MethodParameters(dictionary: native(fields)))
  default: throw Failure("method must be an id or an object")
  }
  var adjustments: [String: Double] = [:]
  for (name, value) in object["adjustments"]?.dictionary ?? [:] {
    guard let minutes = value.number else { throw Failure("adjustment \(name) must be a number") }
    adjustments[name] = minutes
  }
  return PrayerOptions(
    lat: lat, lng: lng, timeZone: try TimeZone.prayerZone(zone), method: choice,
    date: object["date"]?.text.map { PrayerDate.local($0) },
    asr: object["asr"]?.text ?? "standard", highLatitude: object["highLatitude"]?.text,
    match: object["match"]?.text ?? "cautious", elevation: object["elevation"]?.number,
    height: object["height"]?.number,
    imsakMinutes: object["imsakMinutes"]?.number, ramadan: object["ramadan"]?.flag,
    adjustments: adjustments, ishaRoom: object["ishaRoom"]?.number)
}

func section(_ cases: [String: JSON], _ name: String) throws -> [JSON] {
  guard let items = cases[name]?.list else { throw Failure("cases.json has no \(name) list") }
  return items
}

func runChecks(path: String) throws -> Int32 {
  let data = try Data(contentsOf: URL(fileURLWithPath: path))
  let cases = try JSONDecoder().decode([String: JSON].self, from: data)
  let times = try section(cases, "times")
  let now = try section(cases, "now")
  let night = try section(cases, "night")
  let day = try section(cases, "day")
  let qibla = try section(cases, "qibla")
  let invalid = try section(cases, "invalid")
  guard let valid = cases["valid"]?.dictionary else {
    throw Failure("cases.json has no valid options")
  }

  let fields: [String: KeyPath<PrayerCalculator.DayTimes, Date?>] = [
    "imsak": \.imsak, "suhoorEnd": \.suhoorEnd, "fajr": \.fajr, "sunrise": \.sunrise,
    "dhuhr": \.dhuhr,
    "asr": \.asr, "sunset": \.sunset, "maghrib": \.maghrib, "isha": \.isha,
  ]
  var failures: [String] = []

  for entry in times {
    guard let pair = entry.list, pair.count == 2, let object = pair[0].dictionary,
      let expected = pair[1].dictionary
    else {
      throw Failure("times entry is malformed")
    }
    let day = try PrayerCalculator.prayerTimes(try options(object))
    let midnight = Double(try dayNumber(day.date)) * 86_400
    for (name, value) in expected {
      guard let field = fields[name] else { throw Failure("unknown time \(name)") }
      let got = day[keyPath: field].map { ($0.timeIntervalSince1970 - midnight) / 60 }
      let agrees: Bool
      switch (got, value.number) {
      case (nil, nil): agrees = true
      case (let actual?, let wanted?): agrees = abs(actual - wanted) <= 1e-4
      default: agrees = false
      }
      if !agrees {
        failures.append(
          "\(day.date) \(name): expected \(String(describing: value.number)), got \(String(describing: got))"
        )
      }
    }
  }

  for entry in now {
    guard let row = entry.list, row.count == 5, let object = row[0].dictionary,
      let instant = row[1].text
    else {
      throw Failure("now entry is malformed")
    }
    let got = try PrayerCalculator.prayerAt(
      try options(object),
      instant: Date(timeIntervalSince1970: Double(try milliseconds(instant)) / 1000))
    let wantedAt = try row[4].text.map { try milliseconds($0) }
    let gotAt = got.nextAt.map { Int(($0.timeIntervalSince1970 * 1000).rounded()) }
    if got.current?.rawValue != row[2].text || got.next?.rawValue != row[3].text
      || gotAt != wantedAt
    {
      failures.append(
        "\(instant): expected \(String(describing: row[2].text)), \(String(describing: row[3].text)), \(String(describing: wantedAt)), got \(String(describing: got))"
      )
    }
  }

  func checkParts(_ kind: String, _ entries: [JSON], _ parts: (PrayerOptions) throws -> [Date?]) throws {
    for entry in entries {
      guard let row = entry.list, let object = row.first?.dictionary, let date = object["date"]?.text else {
        throw Failure("\(kind) entry is malformed")
      }
      let midnight = Double(try dayNumber(date)) * 86_400
      let got = try parts(try options(object)).map { $0.map { ($0.timeIntervalSince1970 - midnight) / 60 } }
      if got != row.dropFirst().map(\.number) {
        failures.append("\(kind) \(object): expected \(row.dropFirst()), got \(got)")
      }
    }
  }
  try checkParts("night", night) {
    let parts = try PrayerCalculator.nightParts($0)
    return [parts.firstThird, parts.midnight, parts.lastThird, parts.lastSixth]
  }
  try checkParts("day", day) {
    let parts = try PrayerCalculator.dayParts($0)
    return [parts.quarter, parts.middle]
  }

  for entry in qibla {
    guard let row = entry.list, row.count == 3, let lat = row[0].number, let lng = row[1].number,
      let degrees = row[2].number
    else {
      throw Failure("qibla entry is malformed")
    }
    let got = try PrayerCalculator.qibla(lat: lat, lng: lng)
    if abs(got - degrees) > 1e-5 {
      failures.append("qibla \(lat) \(lng): expected \(degrees), got \(got)")
    }
  }

  for entry in invalid {
    guard let bad = entry.dictionary else { throw Failure("invalid entry is malformed") }
    // Same as the Python runner's {**valid, **bad}.
    let merged = valid.merging(bad) { _, new in new }
    do {
      _ = try PrayerCalculator.prayerTimes(try options(merged))
      failures.append("accepted \(bad)")
    } catch is PrayerError {
      // Refused, as it must be. Any other error is the runner's own and stops the run.
    }
  }

  if !failures.isEmpty {
    print(failures.prefix(20).joined(separator: "\n"))
  }
  let total = times.count + now.count + night.count + day.count + qibla.count + invalid.count
  print("swift: \(total) cases, \(failures.count) failures")
  return failures.isEmpty ? 0 : 1
}

do {
  guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift <path to cases.json>\n".utf8))
    exit(2)
  }
  exit(try runChecks(path: CommandLine.arguments[1]))
} catch {
  FileHandle.standardError.write(Data("swift runner: \(error)\n".utf8))
  exit(2)
}
