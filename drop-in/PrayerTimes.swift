// Islamic prayer times 0.1.1 in one file. Swift 5.9 or later, Foundation only.
//
// Copy this file into your project:
//
//     import Foundation
//
//     let zone = try TimeZone.prayerZone("Asia/Riyadh")
//     let options = PrayerOptions(lat: 21.4225, lng: 39.8262, timeZone: zone, method: "umm-al-qura")
//     let today = try PrayerCalculator.prayerTimes(options)
//
//     // A Date, or nil where the method gives no such time on that day. Format it in the place's own zone:
//     let clock = DateFormatter()
//     clock.locale = Locale(identifier: "en_US_POSIX")
//     clock.timeZone = zone
//     clock.dateFormat = "HH:mm"
//     let fajr = today.fajr.map(clock.string(from:))
//
// Any thread may call it. In an app whose default actor isolation is MainActor, as new Xcode projects set it, call it from the
// main actor (a day takes well under a millisecond) or with await.
//
// Everything else is inside PrayerCalculator, so the names it adds to your project are PrayerCalculator, PrayerOptions,
// PrayerMethod, PrayerDate, PrayerNow and PrayerError.
//
// https://github.com/QuranGallery/prayer-times - MIT License, Copyright (c) 2026 Quran Gallery.
// The coefficients of the seasonal Fajr and Isha curves come from adhan-js, MIT License, Copyright (c) 2016 Batoul Apps.
// Both licences: permission is granted, free of charge, to any person obtaining a copy of this software to deal in it
// without restriction, provided that these copyright notices and this permission notice are included in all copies or
// substantial portions of the software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.
//
// Calculation settings are generated from the project's source. Do not edit between BEGIN DATA and END DATA.

#if compiler(>=6.0)
  public import Foundation
#else
  import Foundation
#endif

/// A wrong option, or data the calculation cannot use. The message names the option.
public struct PrayerError: Error, LocalizedError, Sendable {
  public let message: String

  public init(_ message: String) {
    self.message = message
  }

  public var errorDescription: String? { message }
}

/// The method: a method id (see `PrayerCalculator.methods()`), or the caller's own parameters.
public enum PrayerMethod: Sendable, ExpressibleByStringLiteral {
  case id(String)
  case parameters(PrayerCalculator.MethodParameters)

  public init(stringLiteral value: String) {
    self = .id(value)
  }
}

/// The place's local date, or an instant whose local date is used.
public enum PrayerDate: Sendable {
  case local(String)  // "YYYY-MM-DD"
  case instant(Date)
}

/// The current and next prayer at an instant. `current` is nil between sunrise and Dhuhr.
public struct PrayerNow: Sendable {
  public let current: PrayerCalculator.Prayer?
  public let next: PrayerCalculator.Prayer?
  public let nextAt: Date?
}

/// The inputs of a calculation. Values are checked when the calculation runs, so a wrong one throws `PrayerError`.
public struct PrayerOptions: Sendable {
  public var lat: Double
  public var lng: Double
  public var timeZone: TimeZone
  public var method: PrayerMethod
  /// Nil means the current date. Must be nil for `PrayerCalculator.prayerAt`, which takes an instant instead.
  public var date: PrayerDate?
  /// "standard" or "hanafi".
  public var asr: String
  /// nil (the method's own rule, else "none") or "none" or a key of the high-latitude rules.
  public var highLatitude: String?
  /// "cautious" (never before the authority's published time) or "closest" (nearest to it).
  public var match: String
  /// Metres above sea level, for methods that correct for it.
  public var elevation: Double?
  /// Metres above the surrounding horizon, for someone up a tower or a mountain or in an aircraft. Moves sunrise,
  /// sunset and Maghrib, and what a method counts from them.
  public var height: Double?
  /// Imsak as minutes before Fajr, rounded down by most methods. Without it, `imsak` is nil.
  public var imsakMinutes: Double?
  /// Overrides Ramadan detection in the Umm al-Qura calendar.
  public var ramadan: Bool?
  /// Minutes to add to each time: ["dhuhr": 2].
  public var adjustments: [String: Double]

  public init(
    lat: Double, lng: Double, timeZone: TimeZone, method: PrayerMethod, date: PrayerDate? = nil,
    asr: String = "standard", highLatitude: String? = nil, match: String = "cautious",
    elevation: Double? = nil, height: Double? = nil,
    imsakMinutes: Double? = nil, ramadan: Bool? = nil, adjustments: [String: Double] = [:]
  ) {
    self.lat = lat
    self.lng = lng
    self.timeZone = timeZone
    self.method = method
    self.date = date
    self.asr = asr
    self.highLatitude = highLatitude
    self.match = match
    self.elevation = elevation
    self.height = height
    self.imsakMinutes = imsakMinutes
    self.ramadan = ramadan
    self.adjustments = adjustments
  }
}

// MARK: - Calculator

/// The entry points. A caseless enum: its members are static functions.
public enum PrayerCalculator {
  /// The version of the calculation data embedded in this file.
  public static let version: String = rules.version

  /// The prayer times of one place on one local date.
  public static func prayerTimes(_ options: PrayerOptions) throws -> DayTimes {
    let request = try Request(options)
    let day = try localDay(request, options.date)
    if case .local = options.date, skipped(day, zone: request.zone) { return dayTimes(day, [:]) }
    return dayTimes(day, try timesOn(request, day))
  }

  /// The current and next prayer at an instant (default: now). Options as for `prayerTimes`, without `date`.
  public static func prayerAt(_ options: PrayerOptions, instant: Date = Date()) throws -> PrayerNow
  {
    guard options.date == nil else {
      throw PrayerError("prayerAt takes an instant, not a date: leave options.date nil")
    }
    let request = try Request(options)
    let today = try localDay(request, .instant(instant))
    // A Date holds seconds: without rounding, the instant of a prayer could fall just before it.
    let now = (instant.timeIntervalSince1970 * 1000).rounded()
    var events: [(at: Double, moment: Moment)] = []
    for day in [skipped(today - 1, zone: request.zone) ? today - 2 : today - 1, today, today + 1] {
      let times = try timesOn(request, day)
      for moment in [Moment.fajr, .dhuhr, .asr, .maghrib, .isha, .sunrise] {
        if let at = times[moment] { events.append((at, moment)) }
      }
      // Where the sun never sets for someone high up, the day begins when it is lowest.
      // A day with no times at all ends the evening before it, 3 hours after midnight by the sun.
      if times[.sunrise] == nil {
        let evening = Double(day) * 86_400_000 + (3 - request.lng / 15) * 3_600_000
        events.append((times[.dhuhr].map { $0 - 43_200_000 } ?? evening, .sunrise))
      }
    }
    // A Maghrib or Isha that would begin together with Fajr has no time of its own.
    let fajrs = Set(events.filter { $0.moment == .fajr }.map(\.at))
    let ordered = events.enumerated()
      .filter { ($0.element.moment != .maghrib && $0.element.moment != .isha) || !fajrs.contains($0.element.at) }
      .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
      .map(\.element)
    let current = ordered.last { $0.at <= now }
    let coming = ordered.first { $0.moment != .sunrise && $0.at > now }
    return PrayerNow(
      current: current.flatMap { Prayer(rawValue: $0.moment.rawValue) },
      next: coming.flatMap { Prayer(rawValue: $0.moment.rawValue) },
      nextAt: coming.map { date(fromMilliseconds: $0.at) })
  }

  /// The middle and the last third of the night that begins at the date's sunset. Options as for `prayerTimes`.
  public static func nightParts(_ options: PrayerOptions) throws -> NightParts {
    let request = try Request(options)
    let day = try localDay(request, options.date)
    var known = true
    if case .local = options.date { known = !skipped(day, zone: request.zone) }
    let next = skipped(day + 1, zone: request.zone) ? day + 2 : day + 1
    guard known, let start = try uncapped(request, day)[.sunset],
      let end = try uncapped(request, next)[.fajr], end > start
    else {
      return NightParts(midnight: nil, lastThird: nil)
    }
    let night = end - start
    return NightParts(
      midnight: date(fromMilliseconds: ((start + night / 2) / 60_000).rounded(.down) * 60_000),
      lastThird: date(fromMilliseconds: ((end - night / 3) / 60_000).rounded(.up) * 60_000))
  }

  /// The direction of the Kaaba along the great circle: degrees clockwise from true north, in [0, 360).
  public static func qibla(lat: Double, lng: Double) throws -> Double {
    try requireNumber("lat", lat, -90...90)
    try requireNumber("lng", lng, -180...180)
    let kaaba = 21.4225 * d2r
    let dLng = (39.8262 - lng) * d2r
    let east = sin(dLng) * cos(kaaba)
    let north = cos(lat * d2r) * sin(kaaba) - sin(lat * d2r) * cos(kaaba) * cos(dLng)
    return pyMod(atan2(east, north) / d2r + 360, 360)
  }

  /// Method ids, each with the name of its authority and the country.
  public static func methods() -> [String: MethodInfo] {
    rules.methods.mapValues { MethodInfo(name: $0.name, country: $0.country) }
  }

  // MARK: - Public types

  /// A prayer that can be the current or the next one. Sunrise is an event, not a prayer.
  public enum Prayer: String, CaseIterable, Sendable {
    case fajr, dhuhr, asr, maghrib, isha
  }

  /// Prayer times of one place on one local date. Each time is nil where the method gives none that day.
  public struct DayTimes: Sendable {
    /// The local date, "YYYY-MM-DD".
    public let date: String
    public let imsak: Date?
    public let suhoorEnd: Date?
    public let fajr: Date?
    public let sunrise: Date?
    public let dhuhr: Date?
    public let asr: Date?
    public let sunset: Date?
    public let maghrib: Date?
    public let isha: Date?
  }

  /// Parts of the night that begins on one local date. Nil where the date has no sunset or the night no Fajr.
  public struct NightParts: Sendable {
    /// Halfway from sunset to the next Fajr, rounded down.
    public let midnight: Date?
    /// When the last third of that night begins, rounded up.
    public let lastThird: Date?
  }

  /// A method's authority and its country (ISO 3166-1 alpha-2, or nil).
  public struct MethodInfo: Sendable {
    public let name: String
    public let country: String?
  }

  // MARK: - Method parameters

  /// A method's settings. Use it for your own method: `PrayerMethod.parameters(PrayerCalculator.MethodParameters(fajrAngle: 18, ishaAngle: 17))`.
  /// Every value is checked when it is used: ranges, and which settings must come together.
  public struct MethodParameters: Sendable {
    public var fajrAngle: Double?
    public var ishaAngle: Double?
    public var maghribAngle: Double?
    public var sunriseAltitude: Double?
    public var ishaMinutes: Double?
    public var ishaRamadanMinutes: Double?
    public var maghribMinutes: Double?
    public var fajrSafetyMinutes: Double?
    public var sunriseSafetyMinutes: Double?
    public var dhuhrSafetyMinutes: Double?
    public var asrSafetyMinutes: Double?
    public var maghribSafetyMinutes: Double?
    public var ishaSafetyMinutes: Double?
    /// "nearest", "up", "down", "safe" or "none".
    public var rounding: String?
    /// "moonsighting_committee".
    public var seasonalRule: String?
    /// "general", "ahmer" or "abyad".
    public var shafaq: String?
    public var elevationCorrection: Bool?
    /// "instant" or "daily_0h_ut".
    public var sunPosition: String?

    // Written in the embedded data only. A caller's parameters leave them nil, and the dictionary init refuses them.
    fileprivate var maghribRamadanMinutes: Double?
    fileprivate var roundings: [String: String]?
    fileprivate var steps: [Step]?
    fileprivate var sunAt: [String: SunAt]?
    fileprivate var altitudes: [String: Double]?
    fileprivate var latitudes: [String: Double]?
    fileprivate var second: [String: Second]?
    fileprivate var year: Int?
    fileprivate var asrShadow: String?
    fileprivate var asrHours: [Double]?
    fileprivate var noonWave: NoonWave?
    fileprivate var monthly: Monthly?
    fileprivate var north: North?
    fileprivate var towns: [Town]?
    fileprivate var atTown: Bool?

    public init(
      fajrAngle: Double? = nil, ishaAngle: Double? = nil, maghribAngle: Double? = nil,
      sunriseAltitude: Double? = nil, ishaMinutes: Double? = nil, ishaRamadanMinutes: Double? = nil,
      maghribMinutes: Double? = nil, fajrSafetyMinutes: Double? = nil,
      sunriseSafetyMinutes: Double? = nil,
      dhuhrSafetyMinutes: Double? = nil, asrSafetyMinutes: Double? = nil,
      maghribSafetyMinutes: Double? = nil,
      ishaSafetyMinutes: Double? = nil, rounding: String? = nil, seasonalRule: String? = nil,
      shafaq: String? = nil, elevationCorrection: Bool? = nil, sunPosition: String? = nil
    ) {
      self.fajrAngle = fajrAngle
      self.ishaAngle = ishaAngle
      self.maghribAngle = maghribAngle
      self.sunriseAltitude = sunriseAltitude
      self.ishaMinutes = ishaMinutes
      self.ishaRamadanMinutes = ishaRamadanMinutes
      self.maghribMinutes = maghribMinutes
      self.fajrSafetyMinutes = fajrSafetyMinutes
      self.sunriseSafetyMinutes = sunriseSafetyMinutes
      self.dhuhrSafetyMinutes = dhuhrSafetyMinutes
      self.asrSafetyMinutes = asrSafetyMinutes
      self.maghribSafetyMinutes = maghribSafetyMinutes
      self.ishaSafetyMinutes = ishaSafetyMinutes
      self.rounding = rounding
      self.seasonalRule = seasonalRule
      self.shafaq = shafaq
      self.elevationCorrection = elevationCorrection
      self.sunPosition = sunPosition
    }

    /// Parameters by their names, as in JSON: `["fajrAngle": 18, "ishaAngle": 17]`. Snake case works too.
    /// An unknown name, or a value of the wrong type or range, throws `PrayerError`.
    public init(dictionary: [String: Any]) throws {
      for (name, value) in dictionary where !(value is NSNull) {
        let key = camelCase(name)
        if let field = Self.numberFields[key] {
          guard !isBoolean(value),
            let number = (value as? Double) ?? (value as? NSNumber)?.doubleValue
          else {
            throw PrayerError("method \(name) must be a number, got \(value)")
          }
          self[keyPath: field] = number
        } else if let field = Self.textFields[key] {
          guard let text = value as? String else {
            throw PrayerError("method \(name) must be text, got \(value)")
          }
          self[keyPath: field] = text
        } else if key == "elevationCorrection" {
          guard isBoolean(value), let flag = value as? Bool else {
            throw PrayerError("method \(name) must be true or false, got \(value)")
          }
          elevationCorrection = flag
        } else {
          throw PrayerError("unknown method parameter \(name)")
        }
      }
      try validate()
    }

    // Computed, because key paths are not Sendable and so cannot be stored globally.
    fileprivate static var numberFields: [String: WritableKeyPath<MethodParameters, Double?>] {
      [
        "fajrAngle": \.fajrAngle, "ishaAngle": \.ishaAngle, "maghribAngle": \.maghribAngle,
        "sunriseAltitude": \.sunriseAltitude, "ishaMinutes": \.ishaMinutes,
        "ishaRamadanMinutes": \.ishaRamadanMinutes, "maghribMinutes": \.maghribMinutes,
        "fajrSafetyMinutes": \.fajrSafetyMinutes, "sunriseSafetyMinutes": \.sunriseSafetyMinutes,
        "dhuhrSafetyMinutes": \.dhuhrSafetyMinutes, "asrSafetyMinutes": \.asrSafetyMinutes,
        "maghribSafetyMinutes": \.maghribSafetyMinutes, "ishaSafetyMinutes": \.ishaSafetyMinutes,
      ]
    }

    fileprivate static var textFields: [String: WritableKeyPath<MethodParameters, String?>] {
      [
        "rounding": \.rounding, "seasonalRule": \.seasonalRule, "shafaq": \.shafaq,
        "sunPosition": \.sunPosition,
      ]
    }

    /// Checks every value and the settings that must come together. Throws `PrayerError` naming the first wrong one.
    fileprivate func validate() throws {
      let ranges: [(String, Double?, ClosedRange<Double>)] = [
        ("fajrAngle", fajrAngle, 0...90), ("ishaAngle", ishaAngle, 0...90),
        ("maghribAngle", maghribAngle, 0...90),
        ("sunriseAltitude", sunriseAltitude, -90...90),
        ("ishaMinutes", ishaMinutes, 0...1440), ("ishaRamadanMinutes", ishaRamadanMinutes, 0...1440),
        ("maghribMinutes", maghribMinutes, 0...1440),
        ("fajrSafetyMinutes", fajrSafetyMinutes, -1440...1440),
        ("sunriseSafetyMinutes", sunriseSafetyMinutes, -1440...1440),
        ("dhuhrSafetyMinutes", dhuhrSafetyMinutes, -1440...1440),
        ("asrSafetyMinutes", asrSafetyMinutes, -1440...1440),
        ("maghribSafetyMinutes", maghribSafetyMinutes, -1440...1440),
        ("ishaSafetyMinutes", ishaSafetyMinutes, -1440...1440),
      ]
      for (name, value, range) in ranges {
        if let value { try requireNumber("method \(name)", value, range) }
      }
      try requireOneOf("method rounding", rounding, ["nearest", "up", "down", "safe", "none"])
      try requireOneOf("method seasonalRule", seasonalRule, ["moonsighting_committee"])
      try requireOneOf("method shafaq", shafaq, ["general", "ahmer", "abyad"])
      try requireOneOf("method sunPosition", sunPosition, ["instant", "daily_0h_ut"])

      if seasonalRule != nil {
        guard shafaq != nil || ishaMinutes != nil else {
          throw PrayerError("a seasonalRule needs a shafaq or ishaMinutes")
        }
      } else if shafaq != nil {
        throw PrayerError("shafaq needs a seasonalRule")
      } else {
        guard fajrAngle != nil else { throw PrayerError("method needs a fajrAngle") }
        guard ishaAngle != nil || ishaMinutes != nil else {
          throw PrayerError("method needs an ishaAngle or ishaMinutes")
        }
      }
    }
  }
}

extension TimeZone {
  /// A zone from an IANA name ("Asia/Riyadh") or a fixed offset ("+03:00"). Anything else throws `PrayerError`.
  public static func prayerZone(_ name: String) throws -> TimeZone {
    let chars = Array(name)
    if chars.count == 6, chars[0] == "+" || chars[0] == "-", chars[3] == ":",
      let hours = PrayerCalculator.twoDigits(chars[1], chars[2]), let minutes = PrayerCalculator.twoDigits(chars[4], chars[5]),
      hours <= 23, minutes <= 59
    {
      let seconds = (hours * 60 + minutes) * 60
      if let zone = TimeZone(secondsFromGMT: chars[0] == "-" ? -seconds : seconds) {
        return zone
      }
    }
    // Foundation also reads offsets such as "GMT+3" or "UTC+0300", which are not IANA names ("GMT+0" is one).
    let isForeignOffset =
      (name.hasPrefix("GMT+") || name.hasPrefix("GMT-") || name.hasPrefix("UTC+")
        || name.hasPrefix("UTC-")) && name != "GMT+0" && name != "GMT-0"
    // It also reads abbreviations, often as another zone than the one meant: "AST" or "BST". EST, MST and HST are IANA names.
    let isAbbreviation =
      TimeZone.abbreviationDictionary[name] != nil && !["GMT", "UTC", "EST", "MST", "HST", "WET", "EET", "CET", "MET"].contains(name)
      || PrayerCalculator.foreignAbbreviations.contains(name)
    if !isForeignOffset, !isAbbreviation, name != "Factory", let zone = TimeZone(identifier: name) {
      return zone
    }
    throw PrayerError(
      "timeZone \"\(name)\" is unknown: expected a name such as 'Asia/Riyadh' or an offset such as '+03:00'"
    )
  }
}

extension PrayerCalculator.MethodParameters {
  /// Python's `{**settings, **town}`: each key the town gives replaces the settings' key.
  fileprivate func overlaid(with town: PrayerCalculator.Town) -> PrayerCalculator.MethodParameters {
    let t = town.settings
    var out = self
    out.fajrAngle = t.fajrAngle ?? fajrAngle
    out.ishaAngle = t.ishaAngle ?? ishaAngle
    out.maghribAngle = t.maghribAngle ?? maghribAngle
    out.sunriseAltitude = t.sunriseAltitude ?? sunriseAltitude
    out.ishaMinutes = t.ishaMinutes ?? ishaMinutes
    out.ishaRamadanMinutes = t.ishaRamadanMinutes ?? ishaRamadanMinutes
    out.maghribMinutes = t.maghribMinutes ?? maghribMinutes
    out.fajrSafetyMinutes = t.fajrSafetyMinutes ?? fajrSafetyMinutes
    out.sunriseSafetyMinutes = t.sunriseSafetyMinutes ?? sunriseSafetyMinutes
    out.dhuhrSafetyMinutes = t.dhuhrSafetyMinutes ?? dhuhrSafetyMinutes
    out.asrSafetyMinutes = t.asrSafetyMinutes ?? asrSafetyMinutes
    out.maghribSafetyMinutes = t.maghribSafetyMinutes ?? maghribSafetyMinutes
    out.ishaSafetyMinutes = t.ishaSafetyMinutes ?? ishaSafetyMinutes
    out.rounding = t.rounding ?? rounding
    out.seasonalRule = t.seasonalRule ?? seasonalRule
    out.shafaq = t.shafaq ?? shafaq
    out.elevationCorrection = t.elevationCorrection ?? elevationCorrection
    out.sunPosition = t.sunPosition ?? sunPosition
    out.maghribRamadanMinutes = t.maghribRamadanMinutes ?? maghribRamadanMinutes
    out.roundings = t.roundings ?? roundings
    out.steps = t.steps ?? steps
    out.sunAt = t.sunAt ?? sunAt
    out.altitudes = t.altitudes ?? altitudes
    out.latitudes = t.latitudes ?? latitudes
    out.second = t.second ?? second
    out.year = t.year ?? year
    out.asrShadow = t.asrShadow ?? asrShadow
    out.asrHours = t.asrHours ?? asrHours
    out.noonWave = t.noonWave ?? noonWave
    out.monthly = t.monthly ?? monthly
    out.north = t.north ?? north
    return out
  }
}

// MARK: - Internals

// Everything below lives inside PrayerCalculator, so that no name can clash with one of your app.
extension PrayerCalculator {

  fileprivate static func twoDigits(_ tens: Character, _ units: Character) -> Int? {
    guard let t = tens.wholeNumberValue, let u = units.wholeNumberValue, tens.isASCII, units.isASCII
    else {
      return nil
    }
    return t * 10 + u
  }

  /// Whether a value is a boolean. `is Bool` also matches the numbers 0 and 1 where they come from JSONSerialization.
  fileprivate static func isBoolean(_ value: Any) -> Bool {
    if type(of: value) == Bool.self { return true }
    guard let number = value as? NSNumber else { return false }
    return type(of: number) == type(of: NSNumber(value: true))
  }

  /// Snake case or camel case to camel case: "fajr_angle" becomes "fajrAngle".
  fileprivate static func camelCase(_ name: String) -> String {
    let chars = Array(name)
    var out = ""
    var i = 0
    while i < chars.count {
      let next = i + 1 < chars.count ? chars[i + 1] : nil
      if chars[i] == "_", let next, next.isASCII, next.isLowercase {
        out += String(next).uppercased()
        i += 2
      } else {
        out.append(chars[i])
        i += 1
      }
    }
    return out
  }

  fileprivate static func requireNumber(_ name: String, _ value: Double, _ range: ClosedRange<Double>) throws {
    guard value.isFinite, range.contains(value) else {
      throw PrayerError(
        "\(name) must be a number from \(range.lowerBound) to \(range.upperBound), got \(value)")
    }
  }

  fileprivate static func requireOneOf(_ name: String, _ value: String?, _ allowed: [String]) throws {
    if let value, !allowed.contains(value) {
      throw PrayerError("\(name) must be one of \(allowed.joined(separator: ", ")); got \"\(value)\"")
    }
  }

  // MARK: - Options

  /// The checked options of one call.
  fileprivate struct Request: Sendable {
    let lat: Double
    let lng: Double
    let zone: TimeZone
    let source: Source
    let asr: String
    let match: String
    let highLatitude: String?
    let elevation: Double?
    let height: Double?
    let imsakMinutes: Double?
    let ramadan: Bool?
    let adjustments: [String: Double]

    /// A registry method, or the caller's own parameters.
    enum Source: Sendable {
      case registry(id: String, method: MethodRecord)
      case own(MethodParameters)
    }

    init(_ options: PrayerOptions) throws {
      try requireNumber("lat", options.lat, -90...90)
      try requireNumber("lng", options.lng, -180...180)
      switch options.method {
      case .id(let id):
        guard let method = rules.methods[id] else {
          throw PrayerError("method \"\(id)\" is unknown: see PrayerCalculator.methods()")
        }
        source = .registry(id: id, method: method)
      case .parameters(let parameters):
        try parameters.validate()
        source = .own(parameters)
      }
      try requireOneOf("asr", options.asr, ["standard", "hanafi"])
      try requireOneOf("match", options.match, ["cautious", "closest"])
      if let rule = options.highLatitude {
        try requireOneOf("highLatitude", rule, ["none"] + rules.highLatitudeRules.keys.sorted())
      }
      if let elevation = options.elevation {
        try requireNumber("elevation", elevation, -1000...100_000)
      }
      if let height = options.height { try requireNumber("height", height, 0...100_000) }
      if let minutes = options.imsakMinutes { try requireNumber("imsakMinutes", minutes, 0...120) }
      for (name, minutes) in options.adjustments {
        try requireOneOf("adjustments", name, ["fajr", "dhuhr", "asr", "maghrib", "isha", "sunrise"])
        try requireNumber("adjustments \(name)", minutes, -1440...1440)
      }
      lat = options.lat
      lng = options.lng
      zone = options.timeZone
      asr = options.asr
      match = options.match
      highLatitude = options.highLatitude
      elevation = options.elevation
      height = options.height
      imsakMinutes = options.imsakMinutes
      ramadan = options.ramadan
      adjustments = options.adjustments
    }

    /// The high-latitude rule the method itself names, if any.
    var registryHighLatitude: String? {
      if case .registry(_, let method) = source { return method.highLatitude }
      return nil
    }
  }

  // MARK: - Dates

  fileprivate struct Civil {
    let year: Int
    let month: Int
    let day: Int
  }

  fileprivate static func floorDiv(_ a: Int, _ b: Int) -> Int {
    let q = a / b
    return a % b != 0 && (a < 0) != (b < 0) ? q - 1 : q
  }

  fileprivate static func floorMod(_ a: Int, _ b: Int) -> Int {
    a - floorDiv(a, b) * b
  }

  /// Python's `%` on floats: the result takes the sign of the divisor.
  fileprivate static func pyMod(_ a: Double, _ b: Double) -> Double {
    let r = a.truncatingRemainder(dividingBy: b)
    return r != 0 && (r < 0) != (b < 0) ? r + b : r
  }

  fileprivate static func isLeap(_ year: Int) -> Bool {
    year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
  }

  fileprivate static func daysInMonth(_ month: Int, _ year: Int) -> Int {
    [31, isLeap(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
  }

  /// Days since 1970-01-01 of a civil date (Howard Hinnant's algorithm, integer arithmetic only).
  fileprivate static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
    let y = month <= 2 ? year - 1 : year
    let era = floorDiv(y, 400)
    let yearOfEra = y - era * 400
    let monthOfYear = (month + 9) % 12
    let dayOfYear = (153 * monthOfYear + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * 146_097 + dayOfEra - 719_468
  }

  fileprivate static func civil(fromDays days: Int) -> Civil {
    let z = days + 719_468
    let era = floorDiv(z, 146_097)
    let dayOfEra = z - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let monthOfYear = (5 * dayOfYear + 2) / 153
    let day = dayOfYear - (153 * monthOfYear + 2) / 5 + 1
    let month = monthOfYear < 10 ? monthOfYear + 3 : monthOfYear - 9
    let year = yearOfEra + era * 400
    return Civil(year: month <= 2 ? year + 1 : year, month: month, day: day)
  }

  /// "YYYY-MM-DD" of a day count.
  fileprivate static func isoDate(_ days: Int) -> String {
    let c = civil(fromDays: days)
    return pad(c.year, 4) + "-" + pad(c.month, 2) + "-" + pad(c.day, 2)
  }

  fileprivate static func pad(_ n: Int, _ width: Int) -> String {
    let digits = String(n)
    return String(repeating: "0", count: max(0, width - digits.count)) + digits
  }

  fileprivate static func date(fromMilliseconds ms: Double) -> Date {
    Date(timeIntervalSince1970: ms / 1000)
  }

  /// Days since 1970-01-01 of the place's local date. Without a date, the local date of now.
  fileprivate static func localDay(_ request: Request, _ date: PrayerDate?) throws -> Int {
    switch date {
    case nil:
      return try localDay(of: Date(), zone: request.zone)
    case .instant(let instant):
      return try localDay(of: instant, zone: request.zone)
    case .local(let text):
      return try parseLocalDate(text)
    }
  }

  fileprivate static let foreignAbbreviations = Set(
    "ACT AET AGT ART AST BET BST CAT CNT CST CTT EAT ECT IET IST JST MIT NET NST PLT PNT PRT PST SST VST"
      .split(separator: " ").map(String.init))

  /// A place that moved across the date line skipped a day, as Samoa did on 30 December 2011.
  fileprivate static func skipped(_ day: Int, zone: TimeZone) -> Bool {
    utcOffset(day: day + 1, zone: zone) - utcOffset(day: day, zone: zone) >= 24
  }

  fileprivate static func localDay(of instant: Date, zone: TimeZone) throws -> Int {
    // The years 1 to 9999. This also refuses NaN and infinity, which cannot become an Int.
    guard (-62_135_596_800...253_402_300_799).contains(instant.timeIntervalSince1970) else {
      throw PrayerError("date is out of range: expected a year from 1 to 9999")
    }
    // In Double: seconds after 2038 do not fit the 32-bit Int of older watches.
    let local = floor(instant.timeIntervalSince1970) + Double(zone.secondsFromGMT(for: instant))
    return Int(floor(local / 86_400))
  }

  fileprivate static func parseLocalDate(_ text: String) throws -> Int {
    let bytes = Array(text.utf8)
    let shaped =
      bytes.count == 10
      && bytes.enumerated().allSatisfy { index, byte in
        index == 4 || index == 7 ? byte == UInt8(ascii: "-") : (48...57).contains(byte)
      }
    let parts = text.split(separator: "-")
    guard shaped, parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
      let day = Int(parts[2])
    else {
      throw PrayerError("date \"\(text)\" is invalid: expected YYYY-MM-DD")
    }
    guard (1...9999).contains(year), (1...12).contains(month),
      (1...daysInMonth(month, year)).contains(day)
    else {
      throw PrayerError("date \"\(text)\" is not a real date")
    }
    return daysFromCivil(year, month, day)
  }

  /// The UTC offset in hours at 12:00 local time, with the clock-change rule.
  fileprivate static func utcOffset(day: Int, zone: TimeZone) -> Double {
    func at(_ hours: Double) -> Double {
      let instant = Date(timeIntervalSince1970: Double(day) * 86_400 + (12 + hours) * 3600)
      return Double(zone.secondsFromGMT(for: instant)) / 3600
    }
    // Before and after local noon in every zone.
    let before = at(-16)
    let after = at(14)
    // On a day the clocks change, the new offset applies only when noon is unambiguously after the change.
    return before != after && at(-after) == after && at(-before) != before ? after : before
  }

  /// Whether a day is in Ramadan, by the Umm al-Qura calendar.
  fileprivate static func isRamadan(_ day: Int) throws -> Bool {
    let table = rules.ramadan
    guard let first = table.first, let last = table.last, first.start <= day,
      day < last.start + last.days
    else {
      throw PrayerError("no Ramadan dates are known for that year: pass the ramadan option")
    }
    // A Hijri year is at least 354 days, so the entry sought is never far from this estimate.
    var i = min(Int(Double(day - first.start) / 354.3), table.count - 1)
    while table[i].start > day {
      i -= 1
    }
    return day < table[i].start + table[i].days
  }

  // MARK: - Settings

  fileprivate static func lookup<T>(_ table: [String: T]?, _ key: String?) -> T? {
    guard let key else { return nil }
    return table?[key]
  }

  /// The settings in force on a day, and the place to calculate for.
  fileprivate static func settingsOn(_ request: Request, _ day: Int) throws -> (
    settings: MethodParameters, lat: Double, lng: Double
  ) {
    switch request.source {
    case .own(let parameters):
      return (parameters, request.lat, request.lng)
    case .registry(let id, let method):
      let date = isoDate(day)
      guard
        let version = method.versions.last(where: { version in
          (version.from ?? "") <= date && (version.until.map { date < $0 } ?? true)
        })
      else {
        throw PrayerError("method \"\(id)\" has no version in force on \(date)")
      }
      let settings =
        (request.match == "closest" ? (version.closest ?? version.cautious) : version.cautious)
        .parameters
      var nearest: Town?
      var least = rules.townRadiusKm
      for town in settings.towns ?? [] {
        let km = hypot(
          (town.lat - request.lat) * 111.2, (town.lng - request.lng) * 111.2 * cos(request.lat * d2r))
        if km < least {
          nearest = town
          least = km
        }
      }
      guard let town = nearest else {
        return (settings, request.lat, request.lng)
      }
      let merged = settings.overlaid(with: town)
      return settings.atTown == true
        ? (merged, town.lat, town.lng)
        : (merged, request.lat, request.lng)
    }
  }

  /// The high-latitude steps in force: the settings' own, or the named rule's.
  fileprivate static func stepsFor(_ request: Request, _ settings: MethodParameters) -> [Step] {
    guard let rule = request.highLatitude else { return settings.steps ?? [] }
    if rule == request.registryHighLatitude { return settings.steps ?? [] }
    if rule == "none" || settings.seasonalRule != nil { return [] }
    return rules.highLatitudeRules[rule] ?? []
  }

  // MARK: - The sun

  fileprivate static let d2r = Double.pi / 180

  /// Declination in degrees and equation of time in minutes.
  fileprivate typealias SunPosition = (declination: Double, equation: Double)

  /// The sun at a Julian Day.
  fileprivate typealias SunFunction = (Double) -> SunPosition

  /// NOAA's formulas: declination in degrees and equation of time in minutes at a Julian Day.
  fileprivate static func standardSun(_ j: Double) -> SunPosition {
    let t = (j - 2451545.0) / 36525.0
    let l0 = pyMod(280.46646 + t * (36000.76983 + t * 0.0003032), 360.0)
    let m = (357.52911 + t * (35999.05029 - 0.0001537 * t)) * d2r
    let e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
    let c =
      sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t))
      + sin(2 * m) * (0.019993 - 0.000101 * t)
      + sin(3 * m) * 0.000289
    let omega = (125.04 - 1934.136 * t) * d2r
    let lam = (l0 + c - 0.00569 - 0.00478 * sin(omega)) * d2r
    let eps =
      (23.0 + (26.0 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60.0) / 60.0
        + 0.00256 * cos(omega)) * d2r
    let y = pow(tan(eps / 2), 2)
    let l = l0 * d2r
    let eot =
      (4 / d2r)
      * (y * sin(2 * l)
        - 2 * e * sin(m)
        + 4 * e * y * sin(m) * cos(2 * l)
        - 0.5 * y * y * sin(4 * l)
        - 1.25 * e * e * sin(2 * m))
    return (asin(sin(eps) * sin(lam)) / d2r, eot)
  }

  fileprivate static func fromLongitude(mean: Double, apparent: Double, obliquity: Double) -> SunPosition {
    let l = apparent * d2r
    let e = obliquity * d2r
    let turn = (mean - atan2(cos(e) * sin(l), cos(l)) / d2r) / 360
    return (asin(sin(e) * sin(l)) / d2r, (turn - floor(turn + 0.5)) * 1440)
  }

  fileprivate static func briefSun(_ j: Double) -> SunPosition {
    let d = j - 2_451_545
    let g = (357.529 + 0.98560028 * d) * d2r
    let q = 280.459 + 0.98564736 * d
    return fromLongitude(
      mean: q, apparent: q + 1.915 * sin(g) + 0.02 * sin(2 * g), obliquity: 23.439 - 0.00000036 * d)
  }

  fileprivate static func exactSun(_ j: Double) -> SunPosition {
    let t = (j - 2_415_020) / 36525
    func s(_ x: Double) -> Double { sin(x * d2r) }
    func c(_ x: Double) -> Double { cos(x * d2r) }
    let m = 358.47583 + 35999.04975 * t - 0.00015 * t * t
    let l = 279.69668 + 36000.76892 * t + 0.0003025 * t * t + 0.00178 * s(231.19 + 20.2 * t)
    let center =
      (1.91946 - 0.004789 * t - 0.000014 * t * t) * s(m)
      + (0.020094 - 0.0001 * t) * s(2 * m)
      + 0.000293 * s(3 * m)
    let pull =
      0.00134 * c(153.23 + 22518.7541 * t)
      + 0.00154 * c(216.57 + 45037.5082 * t)
      + 0.002 * c(312.69 + 32964.3577 * t)
      + 0.00179 * s(350.74 + 445267.1142 * t - 0.00144 * t * t)
    let node = 259.18 - 1934.142 * t
    let moon = 270.4342 + 481267.8831 * t
    let nutation =
      (-17.2 * s(node) - 1.27 * s(2 * l) - 0.23 * s(2 * moon) + 0.21 * s(2 * node)) / 3600
    let obliquity =
      23.452294 - 0.0130125 * t + (9.2 * c(node) + 0.55 * c(2 * l) + 0.1 * c(2 * moon)) / 3600
    return fromLongitude(
      mean: l - 0.0057183 + nutation * c(obliquity),
      apparent: l + center + pull - 0.00569 + nutation,
      obliquity: obliquity)
  }

  /// The sun's formulas by the names used in the data.
  fileprivate enum SunFormula: String, Decodable, Sendable {
    case standard, brief, exact

    var function: (Double) -> SunPosition {
      switch self {
      case .standard: return standardSun
      case .brief: return briefSun
      case .exact: return exactSun
      }
    }
  }

  /// The sun through one UT day: a cubic through four hours of the formula, good to 1e-6 minutes.
  fileprivate static func sunOn(_ day: Int, _ formula: SunFormula) -> SunFunction {
    let f = formula.function
    let j = Double(day) + 2440587.5
    let points = [f(j - 0.5), f(j + 1.0 / 6), f(j + 5.0 / 6), f(j + 1.5)]
    // Cubic coefficients of the declination (index 0) and of the equation of time (index 1).
    func cubic(_ pick: (SunPosition) -> Double) -> (Double, Double, Double, Double) {
      let a = pick(points[0])
      let b = pick(points[1])
      let c = pick(points[2])
      let d = pick(points[3])
      return (a, b - a, (c - 2 * b + a) / 2, (d - 3 * c + 3 * b - a) / 6)
    }
    let (d0, d1, d2, d3) = cubic { $0.declination }
    let (e0, e1, e2, e3) = cubic { $0.equation }
    return { ut in
      let x = (ut + 12) / 16
      return (
        d0 + x * (d1 + (x - 1) * (d2 + (x - 2) * d3)),
        e0 + x * (e1 + (x - 1) * (e2 + (x - 2) * e3))
      )
    }
  }

  // MARK: - Solar events

  /// An altitude in degrees, or the length of the Asr shadow as a multiple of the object's height.
  fileprivate enum Altitude {
    case degrees(Double)
    case shadow(Double)
  }

  /// Minutes the wave adds on a day, from the sun's longitude to about a hundredth of a degree.
  fileprivate static func waveOn(_ day: Int, _ wave: NoonWave) -> Double {
    let n = Double(day) + 2440587.5 - 2451545 + 0.2
    let sum = 280.46 + 0.9856474 * n + 1.915 * sin((357.528 + 0.9856003 * n) * d2r)
    let longitude = sum - 360 * floor(sum / 360)
    guard longitude >= wave.from && longitude < wave.to else { return 0 }
    return wave.minutes * cos(2 * (longitude - (wave.phase ?? 0)) * d2r)
  }

  /// Solar transit and the hours (UT) at which the sun reaches an altitude, for one day at one place.
  fileprivate struct Solver {
    let day: Int
    let lat: Double
    let lng: Double
    let atMidnight: Bool
    let sunAt: [String: SunAt]
    let altitudes: [String: Double]
    let latitudes: [String: Double]
    let second: [String: Second]
    let asrShadow: Bool
    let asrHours: [Double]?
    /// Hours added to Dhuhr, or to every prayer.
    let wave: Double
    let waveAll: Bool
    /// The standard sun, for the whole day.
    let base: SunFunction
    let noon: Double
    private(set) var transit: Double = 0

    init(day: Int, lat: Double, lng: Double, atMidnight: Bool, settings: MethodParameters) {
      self.day = day
      self.lat = lat
      self.lng = lng
      self.atMidnight = atMidnight
      sunAt = settings.sunAt ?? [:]
      altitudes = settings.altitudes ?? [:]
      latitudes = settings.latitudes ?? [:]
      second = settings.second ?? [:]
      asrShadow = settings.asrShadow != nil
      asrHours = settings.asrHours
      wave = settings.noonWave.map { waveOn(day, $0) / 60 } ?? 0
      waveAll = settings.noonWave?.all == true
      if atMidnight {
        let fixed = standardSun(Double(day) + 2440587.5)
        base = { _ in fixed }
      } else {
        base = sunOn(day, .standard)
      }
      noon = 12 - lng / 15
      // The transit: the equation of time at the event's own hour if the data gives one, else iterated.
      let dhuhrSun = sun(for: "dhuhr")
      if let hour = hour(for: "dhuhr") {
        transit = noon - dhuhrSun(hour).equation / 60
      } else {
        transit = noon
        for _ in 0..<4 {
          transit = noon - dhuhrSun(transit).equation / 60
        }
      }
    }

    /// The hour (UT) an event is taken at, if the data says so.
    func hour(for event: String?) -> Double? {
      guard let s = lookup(sunAt, event) else { return nil }
      if let utc = s.utc { return utc }
      if let local = s.local { return local - lng / 15 }
      return nil
    }

    /// The sun for an event: its own formula if the data gives one.
    func sun(for event: String?) -> SunFunction {
      if let formula = lookup(sunAt, event)?.formula {
        return sunOn(day, formula)
      }
      return base
    }

    /// The hour (UT) at which the sun reaches `altitude`, found by iteration. `tuned` applies the event's data.
    func iterate(_ altitude: Altitude, morning: Bool, event: String?, lat: Double, tuned: Bool)
      -> Double?
    {
      let hours3 = tuned && event == "asr" ? asrHours : nil
      let tunedHour = hours3.map { $0[1] } ?? (tuned ? hour(for: event) : nil)
      let sun = tuned ? self.sun(for: event) : base
      let added = (tuned ? lookup(altitudes, event) ?? 0 : 0) * d2r
      var t = tunedHour ?? transit
      var shadow: Double?
      if case .shadow(let factor) = altitude { shadow = factor }
      var noonDeclination: Double? = event == "asr" && asrShadow ? sun(transit).declination : nil
      var noonEquation: Double? =
        tuned && lookup(sunAt, event)?.equation == "noon" ? sun(transit).equation : nil
      if let hours3 {
        noonDeclination = sun(hours3[0]).declination
        noonEquation = sun(hours3[2]).equation
      }
      var sinAlt = 0.0
      if case .degrees(let degrees) = altitude { sinAlt = sin(degrees * d2r + added) }
      let passes = atMidnight || tunedHour != nil ? 1 : 4
      for _ in 0..<passes {
        let position = sun(t)
        if let shadow {
          let declination = noonDeclination ?? position.declination
          // Below the horizon at noon only refraction shows the sun, and nothing casts a shadow.
          if abs(lat - declination) >= 90 { return nil }
          sinAlt = sin(atan(1 / (shadow + tan(abs(lat - declination) * d2r))) + added)
        }
        let x =
          (sinAlt - sin(lat * d2r) * sin(position.declination * d2r))
          / (cos(lat * d2r) * cos(position.declination * d2r))
        guard -1 <= x && x <= 1 else { return nil }
        let hours = acos(x) / d2r / 15
        t = noon - (noonEquation ?? position.equation) / 60 + (morning ? -hours : hours)
      }
      return t
    }

    /// The event solved with its own data where that moves it by 5 minutes or less.
    func at(_ altitude: Altitude, morning: Bool, event: String?, lat: Double) -> Double? {
      let plain = iterate(altitude, morning: morning, event: event, lat: lat, tuned: false)
      let tunable =
        lookup(sunAt, event) != nil || (lookup(altitudes, event) ?? 0) != 0
        || (event == "asr" && asrHours != nil) || (event != nil && waveAll)
      guard let plain, tunable else { return plain }
      // Far from the authority's own country a fitted setting can move a time by hours: then it is left out.
      guard var tuned = iterate(altitude, morning: morning, event: event, lat: lat, tuned: true)
      else {
        return plain
      }
      if waveAll { tuned += wave }
      return abs(tuned - plain) * 60 <= 5 ? tuned : plain
    }

    /// The hour (UT) of an event. Where the data solves it also at another latitude, the later or earlier of the two.
    func solve(_ altitude: Altitude, morning: Bool, event: String? = nil) -> Double? {
      let first = at(altitude, morning: morning, event: event, lat: lookup(latitudes, event) ?? lat)
      guard let other = lookup(second, event), let firstHour = first else { return first }
      guard let there = at(altitude, morning: morning, event: event, lat: other.latitude) else {
        return first
      }
      let shifted = there + other.minutes / 60
      return other.keep == "later" ? max(firstHour, shifted) : min(firstHour, shifted)
    }
  }

  /// Moonsighting Committee twilight coefficients: (k, s) pairs, each giving k + s / 55 * |latitude|.
  fileprivate static let mcFajr: [(Double, Double)] = [(75, 28.65), (75, 19.44), (75, 32.74), (75, 48.1)]
  fileprivate static let mcIsha: [String: [(Double, Double)]] = [
    "general": [(75, 25.6), (75, 2.05), (75, -9.21), (75, 6.14)],
    "ahmer": [(62, 17.4), (62, -7.16), (62, 5.12), (62, 19.44)],
    "abyad": [(75, 25.6), (75, 7.16), (75, 36.84), (75, 81.84)],
  ]

  /// Moonsighting Committee twilight in minutes, by latitude and days since the winter solstice.
  fileprivate static func seasonal(_ coefficients: [(Double, Double)], lat: Double, day: Int) -> Double {
    let date = civil(fromDays: day)
    let dayOfYear = day - daysFromCivil(date.year, 1, 1) + 1
    let length = isLeap(date.year) ? 366 : 365
    let n = floorMod(lat >= 0 ? dayOfYear + 10 : dayOfYear - (length - 193), length)
    let k = coefficients.map { $0.0 + $0.1 / 55 * abs(lat) }
    let (a, b, c, e) = (k[0], k[1], k[2], k[3])
    let segments: [(low: Int, span: Int, from: Double, to: Double)] = [
      (0, 91, a, b), (91, 46, b, c), (137, 46, c, e), (183, 46, e, c), (229, 46, c, b),
    ]
    for segment in segments where n < segment.low + segment.span {
      return segment.from + (segment.to - segment.from) / Double(segment.span)
        * Double(n - segment.low)
    }
    return b + (a - b) / 91 * Double(n - 275)
  }

  // MARK: - A day of times

  /// The times of a day, by name.
  fileprivate enum Moment: String, CaseIterable {
    case imsak, suhoorEnd, fajr, sunrise, dhuhr, asr, sunset, maghrib, isha
  }

  /// What a calculation of one day needs about the place.
  fileprivate struct Place {
    let lat: Double
    let lng: Double
    let offset: Double
    let asr: String
    let ramadan: Bool
    let steps: [Step]
    let elevation: Double?
    let height: Double?
    let imsakMinutes: Double?
  }

  /// Unrounded minutes after local midnight, one per time that exists. Empty on a polar day or night.
  fileprivate static func compute(_ v: MethodParameters, _ day: Int, _ place: Place) -> [Moment: Double] {
    if let monthly = v.monthly { return monthlyTimes(v, monthly, day, place) }
    let times = computeOn(v, day, place)
    guard let year = v.year, !times.isEmpty else { return times }
    // The authority prints the table of one year every year. Another year's sun may only move a time a little; where it
    // moves it further, far north, it is not the table's.
    let date = civil(fromDays: day)
    let tableDay = daysFromCivil(year, date.month, 1) + date.day - 1
    let printed = computeOn(v, tableDay, place)
    var out: [Moment: Double] = [:]
    for (moment, x) in times {
      if let p = printed[moment], abs(p - x) <= 5 {
        out[moment] = p
      } else {
        out[moment] = x
      }
    }
    return out
  }

  /// The middle day of the lunar month a day is in, within a day of the calendar's.
  fileprivate static func monthMiddle(_ day: Int) -> Int {
    let month = floor((Double(day) - 7.9) / 29.530588861)
    return Int(ceil(7.9 + month * 29.530588861)) + 14
  }

  /// The table of another town plus whole minutes, set once per lunar month: the difference between two latitudes on its
  /// middle day. Those minutes were printed, so of the caller's options only Asr's shadow has a part in them.
  fileprivate static func monthlyTimes(
    _ v: MethodParameters, _ monthly: Monthly, _ day: Int, _ place: Place
  ) -> [Moment: Double] {
    let base = Place(
      lat: monthly.lat, lng: monthly.lng, offset: place.offset, asr: place.asr, ramadan: place.ramadan,
      steps: place.steps, elevation: place.elevation, height: place.height, imsakMinutes: place.imsakMinutes)
    var settings = v
    settings.monthly = nil
    var times = compute(settings, day, base)
    var plain = MethodParameters()
    plain.fajrAngle = v.fajrAngle
    plain.ishaAngle = v.ishaAngle
    plain.ishaMinutes = v.ishaMinutes
    let middle = monthMiddle(day)
    let printed = Place(
      lat: monthly.lat, lng: monthly.lng, offset: place.offset, asr: place.asr, ramadan: false, steps: [],
      elevation: nil, height: nil, imsakMinutes: nil)
    let there = computeOn(plain, middle, printed)
    var moved = plain
    moved.latitudes = monthly.latitudes
    let here = computeOn(moved, middle, printed)
    let ownDay = computeOn(plain, day, place)
    if times.isEmpty || there.isEmpty || here.isEmpty || ownDay.isEmpty { return [:] }
    for (moment, x) in times {
      let own = moment == .imsak || moment == .suhoorEnd ? Moment.fajr : moment
      guard let a = here[own], let b = there[own] else {
        times[moment] = nil
        continue
      }
      times[moment] = x + floor(a - b + (monthly.minutes[own.rawValue] ?? 0) + 0.5)
    }
    times[.sunset] = ownDay[.sunset]
    return times
  }

  fileprivate static func computeOn(_ v: MethodParameters, _ day: Int, _ place: Place) -> [Moment: Double] {
    let atMidnight = v.sunPosition == "daily_0h_ut"
    let solver = Solver(day: day, lat: place.lat, lng: place.lng, atMidnight: atMidnight, settings: v)
    func local(_ ut: Double?) -> Double? {
      ut.map { ($0 + place.offset) * 60 }
    }
    func solveLocal(_ altitude: Altitude, morning: Bool, event: String? = nil) -> Double? {
      local(solver.solve(altitude, morning: morning, event: event))
    }

    var horizon = v.sunriseAltitude ?? -0.833
    // From high up the sun is seen longer: whoever sees it has not reached sunset, whatever the ground below has.
    let ground = v.elevationCorrection == true ? max(0, place.elevation ?? 0) : 0
    let dip = 0.0347 * sqrt(ground + (place.height ?? 0))
    horizon -= dip
    // A Maghrib set by an angle is lowered by the observer's part of it.
    let lower = dip - 0.0347 * sqrt(ground)
    guard let sunrise = solveLocal(.degrees(horizon), morning: true, event: "sunrise"),
      let sunset = solveLocal(.degrees(horizon), morning: false, event: "sunset")
    else {
      // The sun sets for the ground below, but never for someone this high: Dhuhr and Asr are all they have.
      if lower > 0, solveLocal(.degrees(horizon + lower), morning: true, event: "sunrise") != nil,
        solveLocal(.degrees(horizon + lower), morning: false, event: "sunset") != nil
      {
        let ground = Place(
          lat: place.lat, lng: place.lng, offset: place.offset, asr: place.asr, ramadan: place.ramadan,
          steps: place.steps, elevation: place.elevation, height: 0, imsakMinutes: place.imsakMinutes)
        return computeOn(v, day, ground).filter { $0.key == .dhuhr || $0.key == .asr }
      }
      // No day or no night to share out: the whole day is that of the nearest latitude, if the caller chose that rule.
      guard v.seasonalRule == nil,
        let latitude = place.steps.first(where: { $0.kind == "nearest_latitude" })?.latitude
      else {
        return [:]
      }
      let there = Place(
        lat: place.lat > 0 ? latitude : -latitude, lng: place.lng, offset: place.offset, asr: place.asr,
        ramadan: place.ramadan, steps: [], elevation: place.elevation, height: place.height,
        imsakMinutes: place.imsakMinutes)
      return computeOn(v, day, there)
    }

    var extra = 0.0
    if let north = v.north, place.lat >= north.latitude {
      extra = north.minutes
    }
    let plain =
      v.altitudes != nil || v.latitudes != nil ? solveLocal(.degrees(horizon), morning: false) : nil
    var r: [Moment: Double] = [
      .sunrise: sunrise + (v.sunriseSafetyMinutes ?? 0) - extra,
      .sunset: plain ?? sunset,
      .dhuhr: (solver.transit + solver.wave + place.offset) * 60 + (v.dhuhrSafetyMinutes ?? 0) + extra,
    ]
    let shadow = Altitude.shadow(place.asr == "hanafi" ? 2 : 1)
    if let asr = solveLocal(shadow, morning: false, event: "asr") {
      r[.asr] = asr + (v.asrSafetyMinutes ?? 0) + extra
    }

    let maghribTime: Double?
    if let angle = v.maghribAngle {
      maghribTime = solveLocal(.degrees(-angle - lower), morning: false, event: "maghrib")
    } else {
      maghribTime = sunset + (v.maghribMinutes ?? 0)
    }
    if let maghrib = maghribTime {
      let ramadanMinutes = place.ramadan ? v.maghribRamadanMinutes ?? 0 : 0
      r[.maghrib] = maghrib + (v.maghribSafetyMinutes ?? 0) + extra + ramadanMinutes
    }

    var fajr = v.fajrAngle.flatMap { solveLocal(.degrees(-$0), morning: true, event: "fajr") }
    var isha: Double?
    if let angle = v.ishaAngle {
      isha = solveLocal(.degrees(-angle), morning: false, event: "isha")
    } else if var minutes = v.ishaMinutes {
      if place.ramadan, let ramadanMinutes = v.ishaRamadanMinutes, ramadanMinutes != 0 {
        minutes = ramadanMinutes
      }
      isha = sunset + minutes
    }

    if v.seasonalRule != nil {
      let fixed = v.ishaMinutes != nil
      if abs(place.lat) >= 55 {  // a seventh of the night replaces the angle
        let seventh = (sunrise + 1440 - sunset) / 7
        fajr = sunrise - seventh
        isha = fixed ? isha : sunset + seventh
      }
      let fajrLimit = sunrise - seasonal(mcFajr, lat: place.lat, day: day)
      fajr = fajr.map { max($0, fajrLimit) } ?? fajrLimit
      if !fixed, let shafaq = v.shafaq, let curve = mcIsha[shafaq] {
        let ishaLimit = sunset + seasonal(curve, lat: place.lat, day: day)
        isha = isha.map { min($0, ishaLimit) } ?? ishaLimit
      }
    }

    for step in v.seasonalRule != nil ? [] : place.steps {
      if let start = step.appliesFrom, let end = step.appliesUntil {
        let today = String(isoDate(day).dropFirst(5))
        let inside = start <= end ? start <= today && today <= end : today >= start || today <= end
        if !inside { continue }
      }
      let forFajr = step.prayers == "fajr" || step.prayers == "both"
      let forIsha = step.prayers == "isha" || step.prayers == "both"
      let angleBased = step.kind == "angle_based"
      if step.kind == "fixed_minutes" {
        // Fajr's night ends this morning, Isha's the next.
        let night =
          forIsha
          ? Solver(
            day: day + 1, lat: place.lat, lng: place.lng, atMidnight: atMidnight,
            settings: MethodParameters()) : solver
        if let trigger = step.triggerAngle ?? v.fajrAngle,
          night.solve(.degrees(-trigger), morning: true) == nil,
          let minutes = step.minutes
        {
          if forFajr {
            fajr = sunrise + minutes
          } else {
            isha = sunset + minutes
          }
        }
        continue
      }
      if step.kind == "nearest_latitude", let latitude = step.latitude {
        // Only a sign that never appears is replaced: by its share of the night where it does appear.
        let there = Solver(
          day: day, lat: place.lat > 0 ? latitude : -latitude, lng: place.lng, atMidnight: atMidnight,
          settings: MethodParameters())
        if let rise = there.solve(.degrees(horizon), morning: true),
          let set = there.solve(.degrees(horizon), morning: false)
        {
          let scale = (sunrise + 1440 - sunset) / (rise + 24 - set)
          if fajr == nil, let angle = v.fajrAngle, let dawn = there.solve(.degrees(-angle), morning: true) {
            fajr = sunrise - (rise - dawn) * scale
          }
          if isha == nil, let angle = v.ishaAngle, let dusk = there.solve(.degrees(-angle), morning: false) {
            isha = sunset + (dusk - set) * scale
          }
          // Where the sun is too low for a shadow, or Asr would fall together with Dhuhr, Asr takes its usual share of the
          // afternoon.
          if r[.asr] ?? -.infinity < (r[.dhuhr] ?? 0) + 1, let usual = there.solve(shadow, morning: false) {
            let noon = (solver.transit + place.offset) * 60
            let share = (usual - there.transit) / (set - there.transit)
            r[.asr] = noon + share * (sunset - noon) + (v.asrSafetyMinutes ?? 0) + extra
          }
        }
        continue
      }
      // Twilight capped at a share of the night.
      var following: Double?
      if step.night == "coming" {
        let tomorrow = Solver(
          day: day + 1, lat: place.lat, lng: place.lng, atMidnight: atMidnight, settings: v)
        following = local(tomorrow.solve(.degrees(horizon), morning: true, event: "sunrise"))
      }
      let nightLength = (following ?? sunrise) + 1440 - sunset
      func share(_ angle: Double) -> Double {
        (angleBased ? angle / 60 : step.fraction ?? 0) * nightLength
      }
      if forFajr && (!angleBased || v.fajrAngle != nil) {
        let part = share(v.fajrAngle ?? 0)
        if fajr.map({ sunrise - $0 > part }) ?? true {
          fajr = sunrise - part
        }
      }
      if forIsha, let ishaAngle = v.ishaAngle {
        let part = share(ishaAngle)
        if isha.map({ $0 - sunset > part }) ?? true {
          isha = sunset + part
        }
      }
    }

    if let fajrTime = fajr {
      let margin = v.fajrSafetyMinutes ?? 0
      r[.fajr] = fajrTime + margin
      if let minutes = place.imsakMinutes {
        r[.imsak] = fajrTime + margin - minutes
      }
      r[.suhoorEnd] = min(r[.imsak] ?? .infinity, fajrTime + min(0, margin))
    }
    if let ishaTime = isha {
      r[.isha] = ishaTime + (v.ishaSafetyMinutes ?? 0)
    }
    return r
  }

  /// The times of one day: the settings of that day, the capped Isha, and the Fajr that ends the night.
  fileprivate static func timesOn(_ request: Request, _ day: Int) throws -> [Moment: Double] {
    var times = try uncapped(request, day)
    guard let isha = times[.isha] else { return times }
    // On short nights both can fall near the middle of the night, and margins can push Isha past the next day's Fajr.
    if let dhuhr = times[.dhuhr], isha - dhuhr < 9 * 3_600_000 { return times }
    guard let fajr = try uncapped(request, day + 1)[.fajr], fajr < isha else { return times }
    // No Isha is left where the next Fajr comes before this evening's Maghrib.
    if let evening = times[.maghrib] ?? times[.sunset], fajr > evening {
      times[.isha] = fajr
    } else {
      times[.isha] = nil
    }
    return times
  }

  /// The times of one day before the cap on Isha, in milliseconds since 1970.
  fileprivate static func uncapped(_ request: Request, _ day: Int) throws -> [Moment: Double] {
    let (v, lat, lng) = try settingsOn(request, day)
    let offset = utcOffset(day: day, zone: request.zone)
    // The sun is solved on a UT date. Zones more than 12 h from local mean time (Kiritimati, Tonga, Samoa) need the
    // neighbouring one for the results to fall on the requested local date.
    let solarDay = day - Int(floor((12 - lng / 15 + offset) / 24))
    var ramadan = false
    if v.ishaRamadanMinutes != nil || v.maghribRamadanMinutes != nil {
      ramadan = try request.ramadan ?? isRamadan(day)
    }
    let place = Place(
      lat: lat, lng: lng, offset: offset, asr: request.asr, ramadan: ramadan,
      steps: stepsFor(request, v),
      elevation: request.elevation, height: request.height, imsakMinutes: request.imsakMinutes)
    var t = compute(v, solarDay, place)

    let roundings = v.roundings ?? [:]
    for (moment, x) in t {
      let rule = moment == .suhoorEnd ? "down" : roundings[moment.rawValue] ?? v.rounding ?? "nearest"
      t[moment] = roundTime(x, moment, rule)
    }
    // Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next.
    // Such a time means nothing.
    if let asr = t[.asr], let dhuhr = t[.dhuhr],
      asr <= dhuhr || asr >= min(t[.maghrib] ?? .infinity, t[.sunset] ?? .infinity)
    {
      t[.asr] = nil
    }
    if let sunrise = t[.sunrise], let sunset = t[.sunset], let dhuhr = t[.dhuhr] {
      if let fajr = t[.fajr], fajr >= sunrise {
        t[.fajr] = nil
        t[.suhoorEnd] = nil
        t[.imsak] = nil
      }
      if dhuhr <= sunrise || dhuhr >= sunset {
        t[.dhuhr] = nil
      }
      if let isha = t[.isha], isha <= (t[.maghrib] ?? sunset) {
        t[.isha] = nil
      }
    }

    let midnight = Double(solarDay) * 86_400_000 - offset * 3_600_000
    var out: [Moment: Double] = [:]
    for (moment, x) in t {
      out[moment] = floor(midnight + (x + (request.adjustments[moment == .imsak ? "fajr" : moment.rawValue] ?? 0)) * 60_000 + 0.5)
    }
    if let fajr = out[.fajr] {
      for moment in [Moment.imsak, .suhoorEnd] {
        if let x = out[moment] { out[moment] = min(x, fajr) }
      }
    }
    return out
  }

  fileprivate static func roundTime(_ x: Double, _ moment: Moment, _ rule: String) -> Double {
    if rule == "none" { return x }
    // What starts a prayer is never early, what ends something never late.
    let how = rule == "safe" ? ([.imsak, .sunrise, .sunset].contains(moment) ? "down" : "up") : rule
    if how == "up" { return ceil(x - 1e-9) }
    if how == "down" { return floor(x + 1e-9) }
    return floor(x + 0.5)
  }

  fileprivate static func dayTimes(_ day: Int, _ times: [Moment: Double]) -> DayTimes {
    func at(_ moment: Moment) -> Date? {
      times[moment].map(date(fromMilliseconds:))
    }
    return DayTimes(
      date: isoDate(day), imsak: at(.imsak), suhoorEnd: at(.suhoorEnd), fajr: at(.fajr),
      sunrise: at(.sunrise),
      dhuhr: at(.dhuhr), asr: at(.asr), sunset: at(.sunset), maghrib: at(.maghrib), isha: at(.isha))
  }

  // MARK: - The embedded data

  /// One step of a high-latitude rule: an angle, or a share of the night.
  fileprivate struct Step: Sendable, Decodable {
    let kind: String
    let prayers: String
    let minutes: Double?
    let triggerAngle: Double?
    let latitude: Double?
    let fraction: Double?
    let appliesFrom: String?
    let appliesUntil: String?
    let night: String?
  }

  fileprivate struct SunAt: Sendable, Decodable {
    let utc: Double?
    let local: Double?
    let formula: SunFormula?
    let equation: String?
  }

  fileprivate struct Second: Sendable, Decodable {
    let latitude: Double
    let minutes: Double
    let keep: String
  }

  fileprivate struct North: Sendable, Decodable {
    let latitude: Double
    let minutes: Double
  }

  /// Any name, as a key of the data.
  fileprivate struct Name: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) {
      self.stringValue = stringValue
    }

    init?(intValue: Int) {
      return nil
    }
  }

  /// Settings as the data writes them. `MethodParameters` itself is not Decodable: that would pass over a misspelt name.
  fileprivate struct Settings: Sendable, Decodable {
    let parameters: MethodParameters

    init(from decoder: Decoder) throws {
      let keys = try decoder.container(keyedBy: Name.self)
      func read<T: Decodable>(_ name: String) throws -> T? {
        try keys.decodeIfPresent(T.self, forKey: Name(stringValue: name))
      }
      var out = MethodParameters()
      for (name, field) in MethodParameters.numberFields { out[keyPath: field] = try read(name) }
      for (name, field) in MethodParameters.textFields { out[keyPath: field] = try read(name) }
      out.elevationCorrection = try read("elevationCorrection")
      out.maghribRamadanMinutes = try read("maghribRamadanMinutes")
      out.roundings = try read("roundings")
      out.steps = try read("steps")
      out.sunAt = try read("sunAt")
      out.altitudes = try read("altitudes")
      out.latitudes = try read("latitudes")
      out.second = try read("second")
      out.year = try read("year")
      out.asrShadow = try read("asrShadow")
      out.asrHours = try read("asrHours")
      out.noonWave = try read("noonWave")
      out.monthly = try read("monthly")
      out.north = try read("north")
      out.towns = try read("towns")
      out.atTown = try read("atTown")
      parameters = out
    }
  }

  /// A slip in a program's solar noon, while the sun's longitude is between two values.
  fileprivate struct NoonWave: Sendable, Decodable {
    let minutes: Double
    let from: Double
    let to: Double
    let phase: Double?
    let all: Bool?
  }

  /// A table made from another town's, with whole minutes added that change once per lunar month.
  fileprivate struct Monthly: Sendable, Decodable {
    let lat: Double
    let lng: Double
    let latitudes: [String: Double]
    let minutes: [String: Double]
  }

  /// A town with settings of its own, laid over the method's settings when it is the nearest.
  fileprivate struct Town: Sendable, Decodable {
    let lat: Double
    let lng: Double
    let settings: MethodParameters

    private enum Keys: String, CodingKey {
      case lat, lng
    }

    init(from decoder: Decoder) throws {
      let keys = try decoder.container(keyedBy: Keys.self)
      lat = try keys.decode(Double.self, forKey: .lat)
      lng = try keys.decode(Double.self, forKey: .lng)
      settings = try Settings(from: decoder).parameters
    }
  }

  /// Ramadan as a first day and a number of days, in days since 1970-01-01.
  fileprivate struct RamadanSpan: Sendable, Decodable {
    let start: Int
    let days: Int

    init(from decoder: Decoder) throws {
      var pair = try decoder.unkeyedContainer()
      start = try pair.decode(Int.self)
      days = try pair.decode(Int.self)
    }
  }

  /// The versions of a method, each in force for a range of dates.
  fileprivate struct MethodVersion: Sendable, Decodable {
    let from: String?
    let until: String?
    let cautious: Settings
    let closest: Settings?
  }

  fileprivate struct MethodRecord: Sendable, Decodable {
    let name: String
    let country: String?
    let highLatitude: String?
    let versions: [MethodVersion]
  }

  fileprivate struct Rules: Sendable, Decodable {
    let version: String
    let townRadiusKm: Double
    let methods: [String: MethodRecord]
    let highLatitudeRules: [String: [Step]]
    let ramadan: [RamadanSpan]
  }

  /// The calculation data, parsed once on first use.
  fileprivate static let rules: Rules = {
    do {
      return try JSONDecoder().decode(Rules.self, from: Data(embeddedData.utf8))
    } catch {
      preconditionFailure("the embedded calculation data is invalid: \(error)")
    }
  }()
}

// swift-format-ignore

// BEGIN DATA (generated by scripts/build-drop-in.mjs)
extension PrayerCalculator { fileprivate static let embeddedData = #"""
{"version":"0.1.1","townRadiusKm":20,"methods":{"afghanistan":{"name":"Ministry of Guidance, Hajj and Awqaf (A\#
fghanistan)","country":"AF","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSaf\#
etyMinutes":3,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":3,"maghribSafetyMinutes":5,"\#
ishaSafetyMinutes":5,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAng\#
le":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":1.27,"sunriseSafetyMinutes":-0.65,"dhuhrSafetyMin\#
utes":0.97,"asrSafetyMinutes":-0.57,"maghribSafetyMinutes":3.76,"ishaSafetyMinutes":0.28,"rounding":"nearest",\#
"sunriseAltitude":-0.833,"roundings":{"sunset":"safe"},"steps":[]}}]},"algeria":{"name":"Ministry of Religious\#
 Affairs and Wakfs (Algeria)","country":"DZ","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMi\#
nutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSa\#
fetyMinutes":4,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},\#
"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0.72,"sunriseSafetyMinutes":-0\#
.1,"dhuhrSafetyMinutes":0.63,"asrSafetyMinutes":1.01,"maghribSafetyMinutes":4.61,"ishaSafetyMinutes":0.62,"rou\#
nding":"nearest","sunriseAltitude":-0.833,"altitudes":{"sunrise":0.12,"sunset":0.185,"asr":0.065,"fajr":-0.03,\#
"isha":-0.02},"roundings":{},"steps":[],"towns":[{"lat":36.73225,"lng":3.08746,"fajrSafetyMinutes":-0.54,"sunr\#
iseSafetyMinutes":-0.46,"asrSafetyMinutes":0.99,"maghribSafetyMinutes":4.82,"ishaSafetyMinutes":1.83,"altitude\#
s":{"sunrise":0.2,"sunset":0.222,"asr":0.06,"fajr":0.225,"isha":0.233},"latitudes":{"sunrise":36.777,"sunset":\#
36.77,"asr":36.736,"fajr":36.847,"isha":36.843}}],"atTown":true}}]},"awqaf-ae":{"name":"General Authority of I\#
slamic Affairs, Endowments and Zakat (UAE)","country":"AE","versions":[{"cautious":{"fajrAngle":18,"ishaAngle"\#
:18,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-5,"dhuhrSafetyMinutes":3,"asrSafetyMinute\#
s":2,"maghribSafetyMinutes":4,"ishaSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition\#
":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafety\#
Minutes":-0.94,"sunriseSafetyMinutes":-3.38,"dhuhrSafetyMinutes":2.25,"asrSafetyMinutes":0.62,"maghribSafetyMi\#
nutes":1.21,"ishaSafetyMinutes":0.29,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","su\#
nAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"formula":\#
"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact"}},"altitudes":{"sunset":-0.365,"asr":0.025},"asr\#
Shadow":"noon","roundings":{},"steps":[],"towns":[{"lat":24.45118,"lng":54.39696,"fajrSafetyMinutes":-1.01,"su\#
nriseSafetyMinutes":-0.96,"dhuhrSafetyMinutes":2.38,"asrSafetyMinutes":0.29,"maghribSafetyMinutes":0.52,"ishaS\#
afetyMinutes":0.28,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.044,"isha":-0.026},"latitudes":{"asr\#
":24.467}},{"lat":25.40177,"lng":55.47878,"fajrSafetyMinutes":-0.41,"sunriseSafetyMinutes":-0.59,"dhuhrSafetyM\#
inutes":2.18,"asrSafetyMinutes":0.11,"maghribSafetyMinutes":0.12,"ishaSafetyMinutes":-0.02,"altitudes":{"sunri\#
se":-0.549,"sunset":-0.559,"asr":-0.04,"fajr":-0.041,"isha":-0.045},"latitudes":{"asr":25.417}},{"lat":24.1916\#
7,"lng":55.76056,"fajrSafetyMinutes":-1.06,"sunriseSafetyMinutes":-2.23,"dhuhrSafetyMinutes":2.92,"asrSafetyMi\#
nutes":0.85,"maghribSafetyMinutes":1.12,"ishaSafetyMinutes":0.92,"altitudes":{"sunrise":-0.549,"sunset":-0.57,\#
"asr":-0.04,"fajr":-0.041},"latitudes":{"sunrise":24.207,"sunset":24.207,"asr":24.215,"fajr":24.207,"isha":24.\#
211}},{"lat":25.07725,"lng":55.30927,"fajrSafetyMinutes":-1.95,"sunriseSafetyMinutes":-0.92,"dhuhrSafetyMinute\#
s":2.89,"asrSafetyMinutes":0.88,"maghribSafetyMinutes":2.87,"ishaSafetyMinutes":2.68,"altitudes":{"sunrise":-0\#
.549,"sunset":-0.14,"asr":-0.031,"isha":0.361},"latitudes":{"sunrise":25.085,"sunset":25.13,"asr":25.1,"fajr":\#
24.77,"isha":25.204},"second":{"fajr":{"latitude":25.19,"minutes":1,"keep":"later"}}},{"lat":25.11641,"lng":56\#
.34141,"fajrSafetyMinutes":0.13,"sunriseSafetyMinutes":0.15,"dhuhrSafetyMinutes":2.13,"asrSafetyMinutes":0.05,\#
"maghribSafetyMinutes":0.27,"ishaSafetyMinutes":0.13,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.04\#
},"latitudes":{"sunrise":25.494,"sunset":25.49,"asr":25.501,"fajr":25.501,"isha":25.501}},{"lat":25.78953,"lng\#
":55.9432,"fajrSafetyMinutes":-0.62,"sunriseSafetyMinutes":-0.74,"dhuhrSafetyMinutes":2.23,"asrSafetyMinutes":\#
0.16,"maghribSafetyMinutes":0.37,"ishaSafetyMinutes":0.3,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-\#
0.04,"fajr":-0.03,"isha":0.015},"latitudes":{"sunrise":25.735,"sunset":25.731,"asr":25.735,"fajr":25.735,"isha\#
":25.743}},{"lat":25.3342,"lng":55.41221,"sunriseSafetyMinutes":-0.92,"asrSafetyMinutes":0.18,"maghribSafetyMi\#
nutes":0.39,"ishaSafetyMinutes":0.25,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.04},"latitudes":{"\#
sunrise":25.308,"sunset":25.308,"asr":25.316,"fajr":25.316,"isha":25.316}}],"atTown":true}}]},"awqaf-quds":{"n\#
ame":"Islamic Awqaf Department, Jerusalem","country":"PS","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":\#
17.9,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":0,"asrSafetyMinut\#
es":0,"maghribSafetyMinutes":3,"ishaSafetyMinutes":1,"rounding":"up","sunriseAltitude":-1.6,"elevationCorrecti\#
on":false,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.9,"maghribMinutes":0,"fajrSafety\#
Minutes":-0.58,"sunriseSafetyMinutes":3.11,"dhuhrSafetyMinutes":-0.42,"asrSafetyMinutes":0.61,"maghribSafetyMi\#
nutes":6.06,"ishaSafetyMinutes":-0.01,"rounding":"nearest","sunriseAltitude":-1.6,"elevationCorrection":false,\#
"year":1972,"sunAt":{"sunrise":{"utc":21},"sunset":{"utc":21},"dhuhr":{"utc":0,"formula":"exact"},"asr":{"utc"\#
:21},"fajr":{"utc":21},"isha":{"utc":21}},"altitudes":{"sunrise":-0.425,"sunset":0.745,"asr":0.165,"fajr":0.02\#
},"roundings":{"sunset":"up"},"steps":[],"towns":[{"lat":31.7761,"lng":35.2358,"fajrSafetyMinutes":-3.43,"sunr\#
iseSafetyMinutes":-1.04,"asrSafetyMinutes":0.78,"maghribSafetyMinutes":3.57,"ishaSafetyMinutes":3.29,"altitude\#
s":{},"latitudes":{"sunrise":30.98,"sunset":31.19,"asr":31.29,"fajr":31.07,"isha":30.99},"second":{"sunrise":{\#
"latitude":32.03,"minutes":1.88,"keep":"later"},"sunset":{"latitude":31.99,"minutes":-1,"keep":"earlier"},"asr\#
":{"latitude":31.93,"minutes":-1,"keep":"earlier"},"fajr":{"latitude":32.02,"minutes":3,"keep":"later"},"isha"\#
:{"latitude":32.1,"minutes":-3,"keep":"earlier"}}}],"atTown":true}}]},"bangladesh":{"name":"Islamic Foundation\#
 Bangladesh","country":"BD","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSaf\#
etyMinutes":2,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMinutes":2,"i\#
shaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngl\#
e":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":2.82,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes"\#
:0,"asrSafetyMinutes":0,"maghribSafetyMinutes":4.34,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitud\#
e":-0.833,"sunAt":{"sunset":{"utc":21,"formula":"brief"},"fajr":{"utc":21,"formula":"brief"}},"altitudes":{"su\#
nset":0.625},"roundings":{"sunrise":"safe","dhuhr":"safe","asr":"safe","sunset":"safe","isha":"safe"},"steps":\#
[]}}]},"bosnia":{"name":"Rijaset of the Islamic Community in Bosnia and Herzegovina","country":"BA","versions"\#
:[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"sunriseSafetyMinutes":-7,"dhuhrSafetyMinutes"\#
:1,"asrSafetyMinutes":1,"maghribSafetyMinutes":7,"ishaSafetyMinutes":1,"rounding":"safe","sunriseAltitude":-0.\#
833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"sunriseSafetyMinut\#
es":-4.1,"dhuhrSafetyMinutes":1.02,"asrSafetyMinutes":0.38,"maghribSafetyMinutes":7.19,"ishaSafetyMinutes":-0.\#
11,"rounding":"nearest","sunriseAltitude":-0.833,"year":1954,"sunAt":{"sunrise":{"formula":"brief"},"sunset":{\#
"utc":21,"formula":"brief"},"dhuhr":{"local":12},"asr":{"utc":21,"formula":"brief"},"fajr":{"utc":21,"formula"\#
:"brief"}},"altitudes":{"sunrise":-0.34,"sunset":0.185,"asr":0.06,"fajr":0.07,"isha":-0.025},"fajrSafetyMinute\#
s":-0.29,"roundings":{"sunset":"safe"},"steps":[],"towns":[{"lat":43.86667,"lng":18.43333,"sunriseSafetyMinute\#
s":-7.03,"asrSafetyMinutes":1.95,"maghribSafetyMinutes":7.84,"ishaSafetyMinutes":0,"altitudes":{"sunrise":0.16\#
4,"sunset":0.304,"asr":0.289,"fajr":-0.085,"isha":-0.007},"fajrSafetyMinutes":0.46,"latitudes":{"sunrise":43.9\#
94,"sunset":43.898,"asr":43.675,"fajr":43.775,"isha":43.875}}],"atTown":true}}]},"brunei":{"name":"Ministry of\#
 Religious Affairs (Brunei)","country":"BN","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"maghribMin\#
utes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":2,"asrSafetyMinutes":1,"maghribSa\#
fetyMinutes":1,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},\#
"closest":{"fajrAngle":20,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.\#
02,"dhuhrSafetyMinutes":1.09,"asrSafetyMinutes":0.02,"maghribSafetyMinutes":0.02,"ishaSafetyMinutes":-0.09,"ro\#
unding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"utc":0,"formula":"brief"},"sunset":{"utc":0,"f\#
ormula":"brief"},"dhuhr":{"utc":0,"formula":"brief"},"asr":{"utc":0,"formula":"brief"},"fajr":{"utc":0,"formul\#
a":"brief"},"isha":{"utc":0,"formula":"brief"}},"altitudes":{"isha":-0.025},"roundings":{},"steps":[]}}]},"diy\#
anet":{"name":"Diyanet \u0130\u015fleri Ba\u015fkanl\u0131\u011f\u0131","country":"TR","versions":[{"until":"1983-01-01","cautious":{"fajrAn\#
gle":19,"ishaAngle":17,"roundings":{},"steps":[]},"closest":{"fajrAngle":19,"ishaAngle":17,"rounding":"nearest\#
","roundings":{},"steps":[]}},{"from":"1983-01-01","cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":\#
0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-7,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":4,"maghribSafetyMi\#
nutes":7,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"sunPosition":"daily_0h_ut","roundin\#
gs":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":-0.18,"sunr\#
iseSafetyMinutes":-7.02,"dhuhrSafetyMinutes":5.07,"asrSafetyMinutes":4.02,"maghribSafetyMinutes":6.91,"ishaSaf\#
etyMinutes":-0.03,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"daily_0h_ut","sunAt":{"sunrise"\#
:{"utc":0,"formula":"exact"},"sunset":{"utc":0,"formula":"exact"},"dhuhr":{"utc":0,"formula":"exact"},"asr":{"\#
utc":0,"formula":"exact"},"fajr":{"utc":0,"formula":"exact"},"isha":{"utc":0,"formula":"exact"}},"altitudes":{\#
"sunrise":0.03,"sunset":-0.04,"asr":-0.02,"fajr":0.05,"isha":-0.02},"roundings":{"sunset":"safe"},"steps":[],"\#
towns":[{"lat":39.91987,"lng":32.85427,"fajrSafetyMinutes":0.08,"sunriseSafetyMinutes":-7.01,"dhuhrSafetyMinut\#
es":5.03,"asrSafetyMinutes":4.11,"maghribSafetyMinutes":7.04,"ishaSafetyMinutes":0.02,"altitudes":{"sunrise":0\#
.011,"asr":0.007,"fajr":-0.007,"isha":-0.005},"latitudes":{"sunrise":39.939,"sunset":39.939,"asr":39.935,"fajr\#
":39.935,"isha":39.935}},{"lat":36.90812,"lng":30.69556,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":-6.79,\#
"dhuhrSafetyMinutes":5.08,"asrSafetyMinutes":4.13,"maghribSafetyMinutes":7.09,"ishaSafetyMinutes":0.06,"altitu\#
des":{"sunrise":-0.022,"asr":0.003,"fajr":0.015,"isha":-0.005},"latitudes":{"sunrise":36.878,"sunset":36.878,"\#
asr":36.878,"fajr":36.886,"isha":36.878}},{"lat":41.005,"lng":39.72694,"fajrSafetyMinutes":0.08,"sunriseSafety\#
Minutes":-6.84,"dhuhrSafetyMinutes":5.15,"asrSafetyMinutes":4.15,"maghribSafetyMinutes":7.16,"ishaSafetyMinute\#
s":0.17,"altitudes":{"asr":-0.008,"fajr":0.015,"isha":-0.001},"latitudes":{"isha":40.998}}],"atTown":true}}]},\#
"dum-rf":{"name":"Spiritual Administration of Muslims of the Russian Federation","country":"RU","versions":[{"\#
cautious":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-5,"d\#
huhrSafetyMinutes":6,"maghribSafetyMinutes":6,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.\#
833,"sunPosition":"instant","asrSafetyMinutes":1,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAng\#
le":15,"maghribMinutes":0,"fajrSafetyMinutes":2.06,"sunriseSafetyMinutes":-3.82,"dhuhrSafetyMinutes":4.99,"mag\#
hribSafetyMinutes":4.96,"ishaSafetyMinutes":-0.03,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":\#
"instant","sunAt":{"sunrise":{"formula":"brief"},"sunset":{"utc":21,"formula":"exact"},"dhuhr":{"utc":21,"form\#
ula":"exact"},"asr":{"utc":21,"formula":"exact"},"fajr":{"local":5,"formula":"brief"},"isha":{"utc":21,"formul\#
a":"exact"}},"altitudes":{"sunrise":-0.095,"asr":0.025,"fajr":-0.235},"asrSafetyMinutes":0.61,"roundings":{},"\#
steps":[]}}]},"egypt":{"name":"Egyptian General Survey Authority","country":"EG","versions":[{"cautious":{"faj\#
rAngle":19.5,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"dhuhrSafetyMi\#
nutes":0,"asrSafetyMinutes":0,"maghribSafetyMinutes":0,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitud\#
e":-0.833,"sunPosition":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":19.5,"ishaAngle":17.5,"mag\#
hribMinutes":0,"fajrSafetyMinutes":0.21,"sunriseSafetyMinutes":0.34,"dhuhrSafetyMinutes":-0.08,"asrSafetyMinut\#
es":-0.05,"maghribSafetyMinutes":0.3,"ishaSafetyMinutes":-0.06,"rounding":"nearest","sunriseAltitude":-0.833,"\#
sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{"formula":\#
"exact"},"asr":{"formula":"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact"}},"altitudes":{"sunris\#
e":-0.095,"sunset":0.065,"asr":0.01,"fajr":-0.06},"asrShadow":"noon","roundings":{"sunset":"safe"},"steps":[],\#
"towns":[{"lat":30.06263,"lng":31.24967,"fajrSafetyMinutes":-0.13,"sunriseSafetyMinutes":-0.32,"dhuhrSafetyMin\#
utes":-0.1,"asrSafetyMinutes":-0.1,"maghribSafetyMinutes":-0.04,"ishaSafetyMinutes":-0.16,"altitudes":{"sunris\#
e":0.034,"fajr":0.003,"isha":-0.015},"latitudes":{"sunrise":30.074,"sunset":30.074,"asr":30.074,"fajr":30.074,\#
"isha":30.074}},{"lat":24.09082,"lng":32.89942,"fajrSafetyMinutes":-0.22,"sunriseSafetyMinutes":0.07,"dhuhrSaf\#
etyMinutes":-0.06,"asrSafetyMinutes":-0.06,"maghribSafetyMinutes":-0.02,"ishaSafetyMinutes":-0.01,"altitudes":\#
{"sunrise":-0.041,"fajr":0.033,"isha":0.015},"latitudes":{"sunrise":23.933,"sunset":23.94,"asr":23.94,"fajr":2\#
3.94,"isha":23.94}},{"lat":31.20176,"lng":29.91582,"fajrSafetyMinutes":-0.23,"sunriseSafetyMinutes":-0.25,"dhu\#
hrSafetyMinutes":-0.2,"asrSafetyMinutes":-0.2,"maghribSafetyMinutes":-0.15,"ishaSafetyMinutes":-0.29,"altitude\#
s":{"fajr":0.003,"isha":-0.019},"latitudes":{"sunrise":31.228,"sunset":31.228,"asr":31.228,"fajr":31.228,"isha\#
":31.228}},{"lat":22.22273,"lng":36.64679,"fajrSafetyMinutes":-0.25,"sunriseSafetyMinutes":-0.08,"dhuhrSafetyM\#
inutes":-0.01,"asrSafetyMinutes":0,"maghribSafetyMinutes":0.05,"ishaSafetyMinutes":-0.01,"altitudes":{"fajr":0\#
.052}},{"lat":31.55371,"lng":25.15793,"fajrSafetyMinutes":-0.15,"sunriseSafetyMinutes":-0.09,"dhuhrSafetyMinut\#
es":-0.03,"asrSafetyMinutes":-0.03,"maghribSafetyMinutes":-0.07,"ishaSafetyMinutes":-0.03,"altitudes":{"sunset\#
":-0.019,"fajr":0.022},"latitudes":{"sunrise":31.524,"sunset":31.539,"asr":31.539,"fajr":31.539,"isha":31.539}\#
}],"atTown":true}}]},"grande-mosquee-paris":{"name":"Grande Mosqu\u00e9e de Paris","country":"FR","versions":[{"cau\#
tious":{"ishaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinute\#
s":5,"asrSafetyMinutes":1,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"up","seasonalRule":"moons\#
ighting_committee","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"ishaMinutes":90,"maghribMin\#
utes":0,"fajrSafetyMinutes":-0.01,"sunriseSafetyMinutes":0.01,"dhuhrSafetyMinutes":4.96,"asrSafetyMinutes":-1.\#
94,"maghribSafetyMinutes":2.95,"ishaSafetyMinutes":-0.05,"rounding":"nearest","seasonalRule":"moonsighting_com\#
mittee","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{\#
"formula":"exact"},"asr":{"utc":24,"formula":"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact"}},"\#
altitudes":{"asr":-0.31},"asrShadow":"noon","roundings":{"sunset":"up"},"steps":[]}}]},"iraq":{"name":"Sunni E\#
ndowment Diwan (Iraq)","country":"IQ","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":\#
0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":3,"maghribSafetyMi\#
nutes":3,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest"\#
:{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.01,"dhuhr\#
SafetyMinutes":5.03,"asrSafetyMinutes":3.11,"maghribSafetyMinutes":2.25,"ishaSafetyMinutes":0.11,"rounding":"n\#
earest","sunriseAltitude":-0.833,"year":2021,"sunAt":{"sunrise":{"formula":"brief"},"sunset":{"formula":"brief\#
"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"formula":"brief"},"isha":{"formula":"brief"}\#
},"altitudes":{"sunrise":-0.175,"sunset":-0.135,"asr":-0.02,"isha":0.015},"asrShadow":"noon","roundings":{"sun\#
set":"safe"},"steps":[]}}]},"isna":{"name":"Islamic Society of North America (ISNA)","country":null,"versions"\#
:[{"until":"2011-09-25","cautious":{"fajrAngle":15,"ishaAngle":15,"maghribMinutes":0,"roundings":{},"steps":[]\#
}},{"from":"2011-09-25","until":"2017-10-27","cautious":{"fajrAngle":17.5,"ishaAngle":15,"maghribMinutes":0,"r\#
oundings":{},"steps":[]}},{"from":"2017-10-27","cautious":{"fajrAngle":15,"ishaAngle":15,"maghribMinutes":0,"r\#
oundings":{},"steps":[]}}]},"jakim":{"name":"JAKIM (Department of Islamic Development Malaysia)","country":"MY\#
","versions":[{"until":"2020-04-24","cautious":{"fajrAngle":20,"ishaAngle":18,"roundings":{},"steps":[]},"clos\#
est":{"fajrAngle":20,"ishaAngle":18,"rounding":"nearest","roundings":{},"steps":[]}},{"from":"2020-04-24","cau\#
tious":{"fajrAngle":18,"ishaAngle":18,"fajrSafetyMinutes":5,"sunriseSafetyMinutes":-4,"dhuhrSafetyMinutes":5,"\#
asrSafetyMinutes":5,"maghribSafetyMinutes":5,"ishaSafetyMinutes":5,"rounding":"nearest","roundings":{},"steps"\#
:[],"towns":[{"lat":4.4155,"lng":101.3836,"sunriseSafetyMinutes":-7,"maghribSafetyMinutes":7}]},"closest":{"fa\#
jrAngle":18,"ishaAngle":18,"fajrSafetyMinutes":1.09,"sunriseSafetyMinutes":-0.46,"dhuhrSafetyMinutes":2.2,"asr\#
SafetyMinutes":1.19,"maghribSafetyMinutes":1.3,"ishaSafetyMinutes":1.19,"rounding":"nearest","sunAt":{"sunrise\#
":{"local":6,"formula":"exact"},"sunset":{"local":18,"formula":"exact"},"dhuhr":{"local":12,"formula":"exact"}\#
,"asr":{"local":13,"formula":"exact"},"fajr":{"local":5,"formula":"exact"},"isha":{"local":18,"formula":"exact\#
"}},"roundings":{},"steps":[],"towns":[{"lat":1.4655,"lng":103.7578,"fajrSafetyMinutes":1.59,"sunriseSafetyMin\#
utes":0.19,"dhuhrSafetyMinutes":2.48,"asrSafetyMinutes":2.14,"maghribSafetyMinutes":1.61,"ishaSafetyMinutes":1\#
.02,"altitudes":{"sunrise":0.052,"sunset":0.055,"asr":0.156,"fajr":-0.047,"isha":-0.086},"latitudes":{"sunrise\#
":1.715,"sunset":1.715,"asr":1.715,"fajr":1.719,"isha":1.704}},{"lat":6.4414,"lng":100.19862,"fajrSafetyMinute\#
s":2.71,"sunriseSafetyMinutes":-3.55,"dhuhrSafetyMinutes":1.88,"asrSafetyMinutes":0.81,"maghribSafetyMinutes":\#
3.08,"ishaSafetyMinutes":2.37,"altitudes":{"sunrise":0.798,"sunset":0.54,"fajr":-0.511,"isha":0.37},"latitudes\#
":{"sunrise":6.475,"sunset":6.449,"asr":6.457,"fajr":6.66,"isha":6.449}},{"lat":5.9749,"lng":116.0724,"fajrSaf\#
etyMinutes":-1.52,"sunriseSafetyMinutes":-1.68,"dhuhrSafetyMinutes":2.14,"asrSafetyMinutes":1.46,"maghribSafet\#
yMinutes":2.45,"ishaSafetyMinutes":2.39,"altitudes":{"sunrise":0.415,"sunset":0.325,"asr":0.087,"fajr":0.616,"\#
isha":0.314},"latitudes":{"sunrise":5.76,"sunset":5.738,"asr":5.692,"fajr":5.786,"isha":5.76}},{"lat":1.55,"ln\#
g":110.33333,"fajrSafetyMinutes":1.01,"sunriseSafetyMinutes":0.28,"dhuhrSafetyMinutes":3.84,"asrSafetyMinutes"\#
:2.85,"maghribSafetyMinutes":4.33,"ishaSafetyMinutes":3.46,"altitudes":{"sunrise":0.36,"sunset":0.374,"asr":0.\#
021,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":1.828,"sunset":1.828,"asr":1.798,"fajr":1.828,"isha":1.8\#
4}},{"lat":3.1412,"lng":101.68653,"fajrSafetyMinutes":-1.04,"sunriseSafetyMinutes":-2.3,"dhuhrSafetyMinutes":2\#
.77,"asrSafetyMinutes":0.7,"maghribSafetyMinutes":1.03,"ishaSafetyMinutes":1.42,"altitudes":{"sunrise":0.36,"s\#
unset":0.055,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":3.205,"sunset":2.69,"asr":2.58,"fajr":2.62,"ish\#
a":2.64},"second":{"sunset":{"latitude":3.67,"minutes":1,"keep":"later"},"asr":{"latitude":3.75,"minutes":1,"k\#
eep":"later"},"fajr":{"latitude":3.75,"minutes":1,"keep":"later"},"isha":{"latitude":3.74,"minutes":1,"keep":"\#
later"}}},{"lat":2.03046,"lng":103.31689,"fajrSafetyMinutes":1.07,"sunriseSafetyMinutes":-0.17,"dhuhrSafetyMin\#
utes":2.06,"asrSafetyMinutes":0.98,"maghribSafetyMinutes":1.21,"ishaSafetyMinutes":1.09,"altitudes":{"sunrise"\#
:0.035,"sunset":0.062,"fajr":-0.025,"isha":0.036},"latitudes":{"sunrise":1.653,"sunset":1.653,"asr":1.653,"faj\#
r":1.653,"isha":1.653}},{"lat":2.0442,"lng":102.5689,"fajrSafetyMinutes":0.56,"sunriseSafetyMinutes":-0.33,"dh\#
uhrSafetyMinutes":1.72,"asrSafetyMinutes":1.72,"maghribSafetyMinutes":0.62,"ishaSafetyMinutes":0.54,"altitudes\#
":{"sunrise":-0.006,"asr":0.23,"fajr":0.019,"isha":-0.019},"latitudes":{"sunrise":2.267,"sunset":2.267,"asr":2\#
.267,"fajr":2.267,"isha":2.267}},{"lat":6.12104,"lng":100.36014,"fajrSafetyMinutes":-1.96,"sunriseSafetyMinute\#
s":-3.22,"dhuhrSafetyMinutes":2.29,"asrSafetyMinutes":-0.41,"maghribSafetyMinutes":1.36,"ishaSafetyMinutes":0.\#
86,"altitudes":{"sunrise":0.36,"sunset":0.026,"asr":-0.362,"fajr":0.757,"isha":-0.079},"latitudes":{"sunrise":\#
6.31,"sunset":6.195,"asr":6.21,"fajr":6.34,"isha":6.21}},{"lat":5.58822,"lng":100.37085,"fajrSafetyMinutes":-1\#
.26,"sunriseSafetyMinutes":-3.11,"dhuhrSafetyMinutes":1.34,"asrSafetyMinutes":0.06,"maghribSafetyMinutes":0.65\#
,"ishaSafetyMinutes":-1.14,"altitudes":{"sunrise":0.36,"sunset":0.055,"asr":-0.242,"fajr":0.419,"isha":-0.49},\#
"latitudes":{"sunrise":5.56,"sunset":5.09,"asr":5.658,"fajr":5.35,"isha":5.807},"second":{"sunrise":{"latitude\#
":6.35,"minutes":0,"keep":"earlier"},"sunset":{"latitude":6.19,"minutes":-0.12,"keep":"later"},"fajr":{"latitu\#
de":6.26,"minutes":-0.06,"keep":"later"}}},{"lat":5.83333,"lng":100.75,"fajrSafetyMinutes":-1.53,"sunriseSafet\#
yMinutes":-3.65,"dhuhrSafetyMinutes":2.85,"asrSafetyMinutes":0.4,"maghribSafetyMinutes":2.04,"ishaSafetyMinute\#
s":1.43,"altitudes":{"sunrise":0.36,"sunset":0.055,"asr":-0.311,"fajr":0.791,"isha":-0.068},"latitudes":{"sunr\#
ise":6.303,"sunset":6.192,"asr":6.233,"fajr":6.352,"isha":6.233}},{"lat":5.6,"lng":100.65,"fajrSafetyMinutes":\#
-0.75,"sunriseSafetyMinutes":-5.66,"dhuhrSafetyMinutes":1.45,"asrSafetyMinutes":0.76,"maghribSafetyMinutes":2.\#
2,"ishaSafetyMinutes":3.65,"altitudes":{"sunrise":0.36,"sunset":0.31,"asr":-0.06,"fajr":0.419,"isha":0.674},"l\#
atitudes":{"sunrise":4.8,"sunset":5.378,"asr":5.404,"fajr":5.593,"isha":5.578},"second":{"sunrise":{"latitude"\#
:6.32,"minutes":1.59,"keep":"later"}}},{"lat":5.36499,"lng":100.56177,"fajrSafetyMinutes":-0.66,"sunriseSafety\#
Minutes":-4.44,"dhuhrSafetyMinutes":2.1,"asrSafetyMinutes":2.01,"maghribSafetyMinutes":-1.36,"ishaSafetyMinute\#
s":1.95,"altitudes":{"sunrise":0.36,"sunset":-0.62,"asr":0.193,"fajr":0.419,"isha":0.166},"latitudes":{"sunris\#
e":4.56,"sunset":5.235,"asr":5.028,"fajr":5.27,"isha":5.127},"second":{"sunrise":{"latitude":5.82,"minutes":0.\#
88,"keep":"later"},"fajr":{"latitude":6.16,"minutes":-0.94,"keep":"later"}}},{"lat":6.32649,"lng":99.8432,"faj\#
rSafetyMinutes":-0.7,"sunriseSafetyMinutes":-2.35,"dhuhrSafetyMinutes":2.22,"asrSafetyMinutes":1.03,"maghribSa\#
fetyMinutes":1.09,"ishaSafetyMinutes":1.56,"altitudes":{"sunrise":0.377,"sunset":0.055,"fajr":0.419,"isha":0.1\#
66},"latitudes":{"sunrise":6.307,"sunset":5.94,"asr":5.73,"fajr":6.25,"isha":5.96},"second":{"sunset":{"latitu\#
de":7.02,"minutes":0,"keep":"later"},"asr":{"latitude":7.01,"minutes":0,"keep":"later"},"fajr":{"latitude":7.1\#
3,"minutes":0,"keep":"later"},"isha":{"latitude":6.92,"minutes":0,"keep":"later"}}},{"lat":6.12361,"lng":102.2\#
4333,"fajrSafetyMinutes":-0.22,"sunriseSafetyMinutes":-1.38,"dhuhrSafetyMinutes":2.61,"asrSafetyMinutes":1.53,\#
"maghribSafetyMinutes":3.44,"ishaSafetyMinutes":-1.6,"altitudes":{"sunrise":0.46,"sunset":0.451,"fajr":0.419,"\#
isha":0.166},"latitudes":{"sunrise":6.035,"sunset":6.035,"asr":6.009,"fajr":6.061,"isha":5.7},"second":{"isha"\#
:{"latitude":6.37,"minutes":0,"keep":"earlier"}}},{"lat":4.88441,"lng":101.96857,"fajrSafetyMinutes":0.5,"sunr\#
iseSafetyMinutes":-0.13,"dhuhrSafetyMinutes":3.44,"asrSafetyMinutes":2.38,"maghribSafetyMinutes":4.2,"ishaSafe\#
tyMinutes":-0.72,"altitudes":{"sunrise":0.36,"sunset":0.435,"fajr":0.449,"isha":0.166},"latitudes":{"sunrise":\#
4.955,"sunset":4.974,"asr":4.94,"fajr":4.978,"isha":4.62},"second":{"isha":{"latitude":5.3,"minutes":0,"keep":\#
"earlier"}}},{"lat":2.196,"lng":102.2405,"fajrSafetyMinutes":-0.18,"sunriseSafetyMinutes":-1.19,"dhuhrSafetyMi\#
nutes":2.65,"asrSafetyMinutes":1.89,"maghribSafetyMinutes":3.28,"ishaSafetyMinutes":3.4,"altitudes":{"sunrise"\#
:0.426,"sunset":0.41,"asr":0.07,"fajr":0.419,"isha":0.432},"latitudes":{"sunrise":2.407,"sunset":2.407,"asr":2\#
.407,"fajr":2.407,"isha":2.407}},{"lat":2.7083,"lng":102.5047,"fajrSafetyMinutes":0.09,"sunriseSafetyMinutes":\#
0.3,"dhuhrSafetyMinutes":2.76,"asrSafetyMinutes":-1.72,"maghribSafetyMinutes":1.89,"ishaSafetyMinutes":2.3,"al\#
titudes":{"sunrise":-0.398,"sunset":0.055,"asr":-0.799,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":2.742\#
,"sunset":2.45,"fajr":2.61,"isha":2.42},"second":{"sunset":{"latitude":3.02,"minutes":-0.12,"keep":"later"},"f\#
ajr":{"latitude":3.5,"minutes":-1,"keep":"later"},"isha":{"latitude":3.02,"minutes":-0.03,"keep":"later"}}},{"\#
lat":2.5897,"lng":102.0913,"fajrSafetyMinutes":-1.5,"sunriseSafetyMinutes":-0.03,"dhuhrSafetyMinutes":2.23,"as\#
rSafetyMinutes":-2.23,"maghribSafetyMinutes":-1.69,"ishaSafetyMinutes":-2.05,"altitudes":{"sunrise":-0.416,"su\#
nset":-0.71,"asr":-0.799,"fajr":0.419,"isha":-0.798},"latitudes":{"sunrise":2.787,"sunset":2.943,"asr":2.843,"\#
fajr":2.22,"isha":2.92},"second":{"fajr":{"latitude":3,"minutes":1,"keep":"later"}}},{"lat":2.7297,"lng":101.9\#
381,"fajrSafetyMinutes":0.06,"sunriseSafetyMinutes":1.75,"dhuhrSafetyMinutes":2.5,"asrSafetyMinutes":-1.43,"ma\#
ghribSafetyMinutes":-0.25,"ishaSafetyMinutes":-0.58,"altitudes":{"sunrise":-0.694,"sunset":-0.415,"asr":-0.668\#
,"fajr":0.345,"isha":-0.498},"latitudes":{"sunrise":2.682,"sunset":2.656,"asr":2.581,"fajr":2.656,"isha":2.656\#
}},{"lat":2.8147,"lng":104.1592,"fajrSafetyMinutes":0.55,"sunriseSafetyMinutes":-0.37,"dhuhrSafetyMinutes":1.6\#
1,"asrSafetyMinutes":-1.02,"maghribSafetyMinutes":0.49,"ishaSafetyMinutes":0.51,"altitudes":{"sunrise":-0.021,\#
"sunset":-0.008,"asr":-0.344,"fajr":-0.004},"latitudes":{"sunrise":2.804,"sunset":2.804,"asr":2.857,"fajr":2.8\#
04,"isha":2.804}},{"lat":3.8077,"lng":103.326,"fajrSafetyMinutes":2.39,"sunriseSafetyMinutes":1.83,"dhuhrSafet\#
yMinutes":3.75,"asrSafetyMinutes":1.44,"maghribSafetyMinutes":2.88,"ishaSafetyMinutes":2.39,"altitudes":{"sunr\#
ise":-0.036,"sunset":0.055,"asr":-0.256,"fajr":0.064,"isha":-0.06},"latitudes":{"sunrise":3.084,"sunset":3.08,\#
"asr":3.084,"fajr":3.084,"isha":3.084}},{"lat":3.586,"lng":102.773,"fajrSafetyMinutes":2.33,"sunriseSafetyMinu\#
tes":2.09,"dhuhrSafetyMinutes":4.2,"asrSafetyMinutes":3.14,"maghribSafetyMinutes":3.33,"ishaSafetyMinutes":2.7\#
1,"altitudes":{"sunrise":0.009,"sunset":0.055,"fajr":0.189,"isha":-0.094},"latitudes":{"sunrise":3.472,"sunset\#
":3.464,"asr":3.402,"fajr":3.464,"isha":3.464}},{"lat":3.52229,"lng":101.90866,"fajrSafetyMinutes":1.2,"sunris\#
eSafetyMinutes":0.28,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":0.97,"maghribSafetyMinutes":1.33,"ishaSafety\#
Minutes":0.94,"altitudes":{"sunrise":-0.018,"sunset":0.036,"asr":-0.067,"isha":-0.06},"latitudes":{"sunrise":3\#
.981,"sunset":3.981,"asr":3.981,"fajr":3.981,"isha":3.974}},{"lat":4.4155,"lng":101.3836,"fajrSafetyMinutes":0\#
.49,"sunriseSafetyMinutes":-7.45,"dhuhrSafetyMinutes":1.51,"asrSafetyMinutes":-0.73,"maghribSafetyMinutes":6.1\#
5,"ishaSafetyMinutes":0.18,"altitudes":{"sunrise":0.36,"sunset":0.055,"asr":-0.252,"fajr":-0.014,"isha":-0.056\#
},"latitudes":{"sunrise":4.12,"sunset":4.21,"asr":4.501,"fajr":4.501,"isha":4.501},"second":{"sunrise":{"latit\#
ude":4.91,"minutes":0,"keep":"earlier"},"sunset":{"latitude":4.78,"minutes":0,"keep":"later"}}},{"lat":2.81667\#
,"lng":103.48333,"fajrSafetyMinutes":1.57,"sunriseSafetyMinutes":0.31,"dhuhrSafetyMinutes":2.6,"asrSafetyMinut\#
es":0.66,"maghribSafetyMinutes":1.4,"ishaSafetyMinutes":1.27,"altitudes":{"sunrise":0.052,"sunset":-0.026,"asr\#
":-0.189,"fajr":-0.01,"isha":-0.056},"latitudes":{"sunrise":2.887,"sunset":2.887,"asr":2.887,"fajr":2.895,"ish\#
a":2.887}},{"lat":5.37278,"lng":100.27972,"fajrSafetyMinutes":-0.4,"sunriseSafetyMinutes":1.31,"dhuhrSafetyMin\#
utes":1.97,"asrSafetyMinutes":-1.24,"maghribSafetyMinutes":-0.62,"ishaSafetyMinutes":-0.78,"altitudes":{"sunri\#
se":-0.731,"sunset":-0.382,"asr":-0.53,"fajr":0.336,"isha":-0.423},"latitudes":{"sunrise":5.311,"sunset":5.362\#
,"asr":5.258,"fajr":5.377,"isha":5.366}},{"lat":3.681,"lng":101.5198,"fajrSafetyMinutes":0.57,"sunriseSafetyMi\#
nutes":0.58,"dhuhrSafetyMinutes":3.34,"asrSafetyMinutes":-1.17,"maghribSafetyMinutes":2.31,"ishaSafetyMinutes"\#
:1.14,"altitudes":{"sunrise":-0.38,"sunset":0.009,"asr":-0.799,"fajr":0.419,"isha":-0.276},"latitudes":{"sunri\#
se":3.84,"sunset":4.223,"asr":4.193,"fajr":4.193,"isha":4.193}},{"lat":4.5841,"lng":101.0829,"fajrSafetyMinute\#
s":1.6,"sunriseSafetyMinutes":0.89,"dhuhrSafetyMinutes":3.04,"asrSafetyMinutes":-1.31,"maghribSafetyMinutes":0\#
.75,"ishaSafetyMinutes":0.63,"altitudes":{"sunrise":-0.698,"sunset":-0.301,"asr":-0.78,"fajr":0.093,"isha":-0.\#
326},"latitudes":{"sunrise":4.762,"sunset":4.543,"asr":4.543,"fajr":4.536,"isha":4.543}},{"lat":5.41667,"lng":\#
101.13333,"fajrSafetyMinutes":-0.15,"sunriseSafetyMinutes":-1.44,"dhuhrSafetyMinutes":2.61,"asrSafetyMinutes":\#
-1.65,"maghribSafetyMinutes":1.72,"ishaSafetyMinutes":2.13,"altitudes":{"sunrise":-0.084,"sunset":0.055,"asr":\#
-0.773,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":5.018,"sunset":4.94,"asr":5.208,"fajr":5.05,"isha":4.\#
9},"second":{"sunset":{"latitude":5.63,"minutes":-0.06,"keep":"later"},"fajr":{"latitude":5.5,"minutes":0,"kee\#
p":"later"},"isha":{"latitude":5.67,"minutes":0,"keep":"later"}}},{"lat":4.02219,"lng":101.02083,"fajrSafetyMi\#
nutes":1.37,"sunriseSafetyMinutes":1.03,"dhuhrSafetyMinutes":3.51,"asrSafetyMinutes":-0.95,"maghribSafetyMinut\#
es":1.6,"ishaSafetyMinutes":1.36,"altitudes":{"sunrise":-0.637,"sunset":-0.204,"asr":-0.799,"fajr":0.27,"isha"\#
:-0.265},"latitudes":{"sunrise":3.8,"sunset":4.211,"asr":4.059,"fajr":4.211,"isha":4.238}},{"lat":4.85,"lng":1\#
00.73333,"fajrSafetyMinutes":1.55,"sunriseSafetyMinutes":-0.93,"dhuhrSafetyMinutes":3.01,"asrSafetyMinutes":-0\#
.8,"maghribSafetyMinutes":2.17,"ishaSafetyMinutes":1.51,"altitudes":{"sunrise":-0.11,"sunset":0.055,"asr":-0.6\#
52,"fajr":0.096,"isha":-0.097},"latitudes":{"sunrise":5.203,"sunset":5.073,"asr":5.045,"fajr":5.073,"isha":5.0\#
73}},{"lat":5.8402,"lng":118.1179,"fajrSafetyMinutes":0.01,"sunriseSafetyMinutes":-1.17,"dhuhrSafetyMinutes":2\#
.84,"asrSafetyMinutes":1.76,"maghribSafetyMinutes":3.91,"ishaSafetyMinutes":3.42,"altitudes":{"sunrise":0.464,\#
"sunset":0.509,"fajr":0.419,"isha":0.392},"latitudes":{"sunrise":5.529,"sunset":5.514,"asr":5.529,"fajr":5.537\#
,"isha":5.529}},{"lat":5.8956,"lng":117.5557,"fajrSafetyMinutes":1.56,"sunriseSafetyMinutes":0.95,"dhuhrSafety\#
Minutes":4.53,"asrSafetyMinutes":3.57,"maghribSafetyMinutes":5.58,"ishaSafetyMinutes":5.17,"altitudes":{"sunri\#
se":0.36,"sunset":0.506,"asr":0.026,"fajr":0.453,"isha":0.407},"latitudes":{"sunrise":5.228,"sunset":5.228,"as\#
r":5.247,"fajr":5.247,"isha":5.247}},{"lat":5.02298,"lng":118.32897,"fajrSafetyMinutes":-1.15,"sunriseSafetyMi\#
nutes":-1.9,"dhuhrSafetyMinutes":1.68,"asrSafetyMinutes":0.62,"maghribSafetyMinutes":2.69,"ishaSafetyMinutes":\#
2.45,"altitudes":{"sunrise":0.36,"sunset":0.493,"fajr":0.419,"isha":0.438},"latitudes":{"sunrise":5.038,"sunse\#
t":5.038,"asr":5.038,"fajr":5.049,"isha":5.049}},{"lat":4.24482,"lng":117.89115,"fajrSafetyMinutes":0.01,"sunr\#
iseSafetyMinutes":-0.44,"dhuhrSafetyMinutes":3.13,"asrSafetyMinutes":2.06,"maghribSafetyMinutes":3.89,"ishaSaf\#
etyMinutes":3.41,"altitudes":{"sunrise":0.36,"sunset":0.437,"fajr":0.489,"isha":0.321},"latitudes":{"sunrise":\#
4.438,"sunset":4.438,"asr":4.419,"fajr":4.453,"isha":4.438}},{"lat":6.88732,"lng":116.82364,"fajrSafetyMinutes\#
":-1.59,"sunriseSafetyMinutes":-2.97,"dhuhrSafetyMinutes":1.54,"asrSafetyMinutes":0.48,"maghribSafetyMinutes":\#
1.9,"ishaSafetyMinutes":1.2,"altitudes":{"sunrise":0.575,"sunset":0.34,"fajr":0.49,"isha":0.166},"latitudes":{\#
"sunrise":6.902,"sunset":6.902,"asr":6.902,"fajr":6.928,"isha":6.902}},{"lat":5.3378,"lng":116.1602,"fajrSafet\#
yMinutes":-1.86,"sunriseSafetyMinutes":-3.59,"dhuhrSafetyMinutes":1.57,"asrSafetyMinutes":0.49,"maghribSafetyM\#
inutes":1.94,"ishaSafetyMinutes":1.69,"altitudes":{"sunrise":0.73,"sunset":0.344,"fajr":0.56,"isha":0.277}},{"\#
lat":5.07903,"lng":115.54964,"fajrSafetyMinutes":-1.65,"sunriseSafetyMinutes":-2.3,"dhuhrSafetyMinutes":1.57,"\#
asrSafetyMinutes":0.51,"maghribSafetyMinutes":2.07,"ishaSafetyMinutes":2.22,"altitudes":{"sunrise":0.43,"sunse\#
t":0.374,"fajr":0.511,"isha":0.403},"latitudes":{"sunrise":5.109,"sunset":5.102,"asr":5.124,"fajr":5.124,"isha\#
":5.124}},{"lat":3.15,"lng":101.53333,"fajrSafetyMinutes":-1.68,"sunriseSafetyMinutes":-3.76,"dhuhrSafetyMinut\#
es":2.16,"asrSafetyMinutes":0.08,"maghribSafetyMinutes":0.43,"ishaSafetyMinutes":0.82,"altitudes":{"sunrise":0\#
.43,"sunset":0.055,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":2.961,"sunset":2.71,"asr":2.59,"fajr":2.6\#
1,"isha":2.65},"second":{"sunset":{"latitude":3.65,"minutes":1,"keep":"later"},"asr":{"latitude":3.74,"minutes\#
":1,"keep":"later"},"fajr":{"latitude":3.78,"minutes":1,"keep":"later"},"isha":{"latitude":3.72,"minutes":1.03\#
,"keep":"later"}}},{"lat":3.31667,"lng":101.4,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-2.53,"dhuhrSafetyM\#
inutes":3.96,"asrSafetyMinutes":2.89,"maghribSafetyMinutes":4.94,"ishaSafetyMinutes":4.62,"altitudes":{"sunris\#
e":0.405,"sunset":0.489,"fajr":0.453,"isha":0.411},"latitudes":{"sunrise":3.22,"sunset":3.843,"asr":3.843,"faj\#
r":3.843,"isha":3.843}},{"lat":3.13333,"lng":101.38333,"fajrSafetyMinutes":-0.88,"sunriseSafetyMinutes":-3.48,\#
"dhuhrSafetyMinutes":2.1,"asrSafetyMinutes":0.99,"maghribSafetyMinutes":1.38,"ishaSafetyMinutes":1.86,"altitud\#
es":{"sunrise":0.457,"sunset":0.055,"fajr":0.419,"isha":0.166},"latitudes":{"sunrise":2.824,"sunset":3.13,"asr\#
":2.96,"fajr":2.95,"isha":3.14},"second":{"sunset":{"latitude":3.34,"minutes":-0.06,"keep":"later"},"asr":{"la\#
titude":3.4,"minutes":-0.03,"keep":"later"},"fajr":{"latitude":3.55,"minutes":-0.09,"keep":"later"},"isha":{"l\#
atitude":3.93,"minutes":-1,"keep":"later"}}},{"lat":4.75477,"lng":115.01011,"fajrSafetyMinutes":-0.57,"sunrise\#
SafetyMinutes":-1.28,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":1.44,"maghribSafetyMinutes":2.68,"ishaSafety\#
Minutes":2.85,"altitudes":{"sunrise":0.36,"sunset":0.355,"asr":0.053,"fajr":0.419,"isha":0.396},"latitudes":{"\#
sunrise":4.796,"sunset":4.796,"asr":4.796,"fajr":4.826,"isha":4.796}},{"lat":4.39928,"lng":113.99163,"fajrSafe\#
tyMinutes":-0.16,"sunriseSafetyMinutes":-0.91,"dhuhrSafetyMinutes":2.68,"asrSafetyMinutes":1.6,"maghribSafetyM\#
inutes":3.58,"ishaSafetyMinutes":2.72,"altitudes":{"sunrise":0.36,"sunset":0.474,"fajr":0.419,"isha":0.266},"l\#
atitudes":{"sunrise":3.895,"sunset":3.895,"asr":3.88,"fajr":3.903,"isha":3.91}},{"lat":3.16667,"lng":113.03333\#
,"fajrSafetyMinutes":-0.6,"sunriseSafetyMinutes":-1.33,"dhuhrSafetyMinutes":2.23,"asrSafetyMinutes":1.17,"magh\#
ribSafetyMinutes":3.09,"ishaSafetyMinutes":2.81,"altitudes":{"sunrise":0.36,"sunset":0.459,"fajr":0.419,"isha"\#
:0.394},"latitudes":{"sunrise":2.897,"sunset":2.897,"asr":2.874,"fajr":2.908,"isha":2.919}},{"lat":2.3,"lng":1\#
11.81667,"fajrSafetyMinutes":-1.04,"sunriseSafetyMinutes":-1.84,"dhuhrSafetyMinutes":2.03,"asrSafetyMinutes":1\#
.16,"maghribSafetyMinutes":3,"ishaSafetyMinutes":2.42,"altitudes":{"sunrise":0.435,"sunset":0.485,"asr":0.044,\#
"fajr":0.485,"isha":0.347},"latitudes":{"sunrise":2.83,"sunset":2.845,"asr":2.845,"fajr":2.849,"isha":2.845}},\#
{"lat":2.11667,"lng":111.51667,"fajrSafetyMinutes":-0.43,"sunriseSafetyMinutes":-1.07,"dhuhrSafetyMinutes":2.7\#
8,"asrSafetyMinutes":1.71,"maghribSafetyMinutes":3.24,"ishaSafetyMinutes":3.31,"altitudes":{"sunrise":0.426,"s\#
unset":0.37,"fajr":0.507,"isha":0.381},"latitudes":{"sunrise":2.247,"sunset":2.247,"asr":2.232,"fajr":2.255,"i\#
sha":2.277}},{"lat":1.24722,"lng":111.45278,"fajrSafetyMinutes":-0.04,"sunriseSafetyMinutes":-1.46,"dhuhrSafet\#
yMinutes":2.91,"asrSafetyMinutes":2.37,"maghribSafetyMinutes":3.8,"ishaSafetyMinutes":3.67,"altitudes":{"sunri\#
se":0.556,"sunset":0.47,"asr":0.123,"fajr":0.451,"isha":0.434},"latitudes":{"sunrise":1.796,"sunset":1.796,"as\#
r":1.796,"fajr":1.804,"isha":1.811}},{"lat":1.16667,"lng":110.56667,"fajrSafetyMinutes":-0.94,"sunriseSafetyMi\#
nutes":-2.22,"dhuhrSafetyMinutes":1.91,"asrSafetyMinutes":0.83,"maghribSafetyMinutes":2.63,"ishaSafetyMinutes"\#
:2.18,"altitudes":{"sunrise":0.494,"sunset":0.429,"fajr":0.419,"isha":0.321},"latitudes":{"sunrise":1.475,"sun\#
set":1.482,"asr":1.482,"fajr":1.482,"isha":1.482}},{"lat":5.3302,"lng":103.1408,"fajrSafetyMinutes":-0.58,"sun\#
riseSafetyMinutes":-1.64,"dhuhrSafetyMinutes":2.26,"asrSafetyMinutes":1.21,"maghribSafetyMinutes":2.39,"ishaSa\#
fetyMinutes":2.76,"altitudes":{"sunrise":0.437,"sunset":0.281,"fajr":0.423,"isha":0.374},"latitudes":{"sunrise\#
":5.268,"sunset":5.268,"asr":5.268,"fajr":5.283,"isha":5.279}},{"lat":5.7336,"lng":102.4897,"fajrSafetyMinutes\#
":-0.96,"sunriseSafetyMinutes":-1.71,"dhuhrSafetyMinutes":1.85,"asrSafetyMinutes":0.91,"maghribSafetyMinutes":\#
2.51,"ishaSafetyMinutes":2.33,"altitudes":{"sunrise":0.36,"sunset":0.41,"asr":0.026,"fajr":0.419,"isha":0.366}\#
,"latitudes":{"sunrise":5.441,"sunset":5.441,"asr":5.441,"fajr":5.46,"isha":5.441}},{"lat":5.0829,"lng":103.08\#
57,"fajrSafetyMinutes":0.95,"sunriseSafetyMinutes":0.2,"dhuhrSafetyMinutes":3.78,"asrSafetyMinutes":3.02,"magh\#
ribSafetyMinutes":4.47,"ishaSafetyMinutes":4.56,"altitudes":{"sunrise":0.36,"sunset":0.421,"asr":0.068,"fajr":\#
0.419,"isha":0.441},"latitudes":{"sunrise":5.021,"sunset":5.021,"asr":5.021,"fajr":5.036,"isha":5.032}},{"lat"\#
:4.25,"lng":103.41667,"fajrSafetyMinutes":0.61,"sunriseSafetyMinutes":-0.22,"dhuhrSafetyMinutes":3.76,"asrSafe\#
tyMinutes":2.69,"maghribSafetyMinutes":4.52,"ishaSafetyMinutes":4.3,"altitudes":{"sunrise":0.456,"sunset":0.43\#
6,"fajr":0.498,"isha":0.381},"latitudes":{"sunrise":4.516,"sunset":4.516,"asr":4.516,"fajr":4.539,"isha":4.524\#
}},{"lat":5.28028,"lng":115.2475,"fajrSafetyMinutes":-0.84,"sunriseSafetyMinutes":-2.73,"dhuhrSafetyMinutes":2\#
,"asrSafetyMinutes":1.33,"maghribSafetyMinutes":2.79,"ishaSafetyMinutes":2.43,"altitudes":{"sunrise":0.439,"su\#
nset":0.444,"asr":0.094,"fajr":0.419,"isha":0.355},"latitudes":{"sunrise":5.31,"sunset":5.269,"asr":5.209}}],"\#
atTown":true}}]},"jordan":{"name":"Ministry of Awqaf, Islamic Affairs and Holy Places (Jordan)","country":"JO"\#
,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"sunriseSafetyMinutes":-2,"asrSafetyMinutes":1,"maghri\#
bSafetyMinutes":2,"ishaSafetyMinutes":1,"rounding":"safe","elevationCorrection":true,"roundings":{},"steps":[]\#
},"closest":{"fajrAngle":18,"ishaAngle":18,"sunriseSafetyMinutes":-1.61,"asrSafetyMinutes":1.02,"maghribSafety\#
Minutes":1.77,"ishaSafetyMinutes":-0.6,"rounding":"nearest","elevationCorrection":true,"sunAt":{"sunrise":{"fo\#
rmula":"brief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"fo\#
rmula":"brief"},"isha":{"formula":"brief"}},"dhuhrSafetyMinutes":0.4,"altitudes":{"asr":0.08,"fajr":-0.155,"is\#
ha":-0.205},"asrShadow":"noon","fajrSafetyMinutes":0.41,"roundings":{"sunset":"safe"},"steps":[],"towns":[{"la\#
t":31.95,"lng":35.93,"sunriseSafetyMinutes":-0.28,"asrSafetyMinutes":0.31,"maghribSafetyMinutes":0.01,"ishaSaf\#
etyMinutes":0.39,"altitudes":{"sunrise":-0.281,"sunset":-0.36,"asr":-0.041},"fajrSafetyMinutes":-0.28,"latitud\#
es":{"sunrise":32.02,"sunset":32.013,"asr":32.02,"fajr":32.02,"isha":32.02}}],"atTown":true}}]},"karachi":{"na\#
me":"University of Islamic Sciences, Karachi","country":null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngl\#
e":18,"maghribMinutes":0,"roundings":{},"steps":[]}}]},"kazakhstan":{"name":"Spiritual Administration of Musli\#
ms of Kazakhstan","country":"KZ","highLatitude":"angle-based","versions":[{"cautious":{"fajrAngle":15,"ishaAng\#
le":15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-5,"dhuhrSafetyMinutes":5,"asrSafetyMin\#
utes":5,"maghribSafetyMinutes":5,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":\#
{},"steps":[{"kind":"angle_based","prayers":"both"}]},"closest":{"fajrAngle":15,"ishaAngle":15,"maghribMinutes\#
":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-3,"dhuhrSafetyMinutes":3,"asrSafetyMinutes":3,"maghribSafety\#
Minutes":3,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,"north":{"latitude":48,"minutes\#
":2},"sunAt":{"sunrise":{"local":6,"formula":"brief"},"sunset":{"local":18,"formula":"brief"},"dhuhr":{"local"\#
:12,"formula":"brief"},"asr":{"local":13,"formula":"brief"},"fajr":{"local":5,"formula":"brief"},"isha":{"loca\#
l":18,"formula":"brief"}},"roundings":{"sunset":"safe"},"steps":[{"kind":"angle_based","prayers":"both"}]}}]},\#
"kemenag":{"name":"Kementerian Agama Republik Indonesia","country":"ID","versions":[{"cautious":{"fajrAngle":2\#
0,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":3,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":4,"as\#
rSafetyMinutes":3,"maghribSafetyMinutes":2,"ishaSafetyMinutes":3,"rounding":"safe","sunriseAltitude":-1,"round\#
ings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":2.54,"sun\#
riseSafetyMinutes":-2.46,"dhuhrSafetyMinutes":3.45,"asrSafetyMinutes":2.4,"maghribSafetyMinutes":2.34,"ishaSaf\#
etyMinutes":2.37,"rounding":"nearest","sunriseAltitude":-1,"sunAt":{"sunrise":{"utc":0},"sunset":{"utc":0},"dh\#
uhr":{"utc":0},"asr":{"utc":0},"fajr":{"utc":0},"isha":{"utc":0}},"roundings":{"sunset":"safe"},"steps":[]}}]}\#
,"kuwait":{"name":"Ministry of Awqaf and Islamic Affairs (Kuwait)","country":"KW","versions":[{"cautious":{"fa\#
jrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"maghribSafety\#
Minutes":1,"ishaSafetyMinutes":1,"rounding":"safe","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaA\#
ngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":-0.9,"sunriseSafetyMinutes":-0.55,"maghribSafetyMinutes":-1.\#
05,"ishaSafetyMinutes":-0.1,"rounding":"nearest","year":2007,"sunAt":{"sunrise":{"utc":0},"sunset":{"utc":0},"\#
dhuhr":{"utc":0},"asr":{"utc":0},"fajr":{"utc":0},"isha":{"utc":0}},"altitudes":{"sunrise":0.07,"sunset":-0.16\#
,"asr":-0.23,"fajr":0.16},"dhuhrSafetyMinutes":-0.06,"asrSafetyMinutes":-1.35,"roundings":{"sunset":"safe"},"s\#
teps":[]}}]},"libya-awqaf":{"name":"General Authority of Awqaf and Islamic Affairs (Libya)","country":"LY","ve\#
rsions":[{"cautious":{"fajrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":-2,"sunriseSafety\#
Minutes":-2,"dhuhrSafetyMinutes":4,"maghribSafetyMinutes":5,"ishaSafetyMinutes":5,"rounding":"nearest","roundi\#
ngs":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":-3.24,"s\#
unriseSafetyMinutes":0.89,"dhuhrSafetyMinutes":3.06,"maghribSafetyMinutes":6.01,"ishaSafetyMinutes":3.1,"round\#
ing":"nearest","year":1998,"sunAt":{"sunrise":{"local":6},"sunset":{"local":18},"dhuhr":{"local":12},"asr":{"l\#
ocal":13},"fajr":{"local":5},"isha":{"local":18}},"altitudes":{"sunrise":-0.335,"sunset":0.555,"asr":-0.16,"fa\#
jr":0.185,"isha":-0.07},"asrSafetyMinutes":-1.81,"roundings":{},"steps":[]}}]},"mjc":{"name":"Muslim Judicial \#
Council (Cape Town)","country":"ZA","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,\#
"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMinut\#
es":0,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":false,"sunPosi\#
tion":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSa\#
fetyMinutes":0.02,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0.04,"asrSafetyMinutes":-0.49,"maghribSafetyMi\#
nutes":-0.04,"ishaSafetyMinutes":-0.12,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":fal\#
se,"sunPosition":"instant","roundings":{},"steps":[]}}]},"moonsighting-committee":{"name":"Moonsighting Commit\#
tee Worldwide","country":null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"dhuhr\#
SafetyMinutes":5,"maghribSafetyMinutes":3,"rounding":"safe","seasonalRule":"moonsighting_committee","shafaq":"\#
general","sunriseAltitude":-0.833,"elevationCorrection":false,"roundings":{},"steps":[]},"closest":{"fajrAngle\#
":18,"ishaAngle":18,"maghribMinutes":0,"dhuhrSafetyMinutes":4.98,"maghribSafetyMinutes":3,"rounding":"nearest"\#
,"seasonalRule":"moonsighting_committee","shafaq":"general","sunriseAltitude":-0.833,"elevationCorrection":fal\#
se,"sunAt":{"sunrise":{"local":6,"formula":"brief"},"sunset":{"local":18,"formula":"brief"},"dhuhr":{"local":1\#
2,"formula":"brief"},"asr":{"local":13,"formula":"brief"},"fajr":{"local":5,"formula":"brief"},"isha":{"local"\#
:18,"formula":"brief"}},"sunriseSafetyMinutes":0,"asrSafetyMinutes":0,"fajrSafetyMinutes":0,"ishaSafetyMinutes\#
":0,"roundings":{"sunset":"safe"},"steps":[]}}]},"morocco":{"name":"Ministry of Habous and Islamic Affairs (Mo\#
rocco)","country":"MA","versions":[{"cautious":{"fajrAngle":19,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMi\#
nutes":0,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":6,"asrSafetyMinutes":1,"maghribSafetyMinutes":3,"ishaS\#
afetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":true,"roundings":{},"steps\#
":[]},"closest":{"fajrAngle":19,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":-0.24,"sunriseSafetyMinu\#
tes":0.19,"dhuhrSafetyMinutes":5.1,"asrSafetyMinutes":-0.03,"maghribSafetyMinutes":-0.46,"ishaSafetyMinutes":0\#
.08,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":true,"sunAt":{"sunrise":{"formula":"br\#
ief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"formula":"br\#
ief"},"isha":{"formula":"brief"}},"altitudes":{"sunrise":-0.375,"sunset":-0.6,"asr":-0.035,"fajr":-0.03},"roun\#
dings":{},"steps":[],"towns":[{"lat":34.01325,"lng":-6.83255,"fajrSafetyMinutes":-0.22,"sunriseSafetyMinutes":\#
-0.96,"dhuhrSafetyMinutes":5.08,"asrSafetyMinutes":-0.11,"maghribSafetyMinutes":1.91,"ishaSafetyMinutes":-0.03\#
,"altitudes":{"sunrise":-0.151,"sunset":-0.175,"asr":-0.045,"fajr":-0.034,"isha":-0.019}},{"lat":31.63416,"lng\#
":-7.99994,"fajrSafetyMinutes":-0.34,"sunriseSafetyMinutes":0.01,"dhuhrSafetyMinutes":5.14,"asrSafetyMinutes":\#
-0.08,"maghribSafetyMinutes":1.88,"ishaSafetyMinutes":0.14,"altitudes":{"sunrise":-0.27,"sunset":-0.083,"asr":\#
-0.045}},{"lat":23.68477,"lng":-15.95798,"fajrSafetyMinutes":-0.37,"sunriseSafetyMinutes":-1.29,"asrSafetyMinu\#
tes":-0.09,"maghribSafetyMinutes":1.27,"ishaSafetyMinutes":0.09,"altitudes":{"sunrise":0.396,"sunset":0.136,"a\#
sr":-0.045}},{"lat":27.1418,"lng":-13.18797,"fajrSafetyMinutes":-0.32,"sunriseSafetyMinutes":-0.08,"dhuhrSafet\#
yMinutes":5.18,"asrSafetyMinutes":-0.43,"maghribSafetyMinutes":2.26,"ishaSafetyMinutes":0.18,"altitudes":{"sun\#
rise":0.229,"sunset":0.406,"asr":-0.115}},{"lat":35.76727,"lng":-5.79975,"fajrSafetyMinutes":-0.42,"sunriseSaf\#
etyMinutes":-0.2,"dhuhrSafetyMinutes":5.06,"asrSafetyMinutes":-0.12,"maghribSafetyMinutes":1.89,"ishaSafetyMin\#
utes":0.06,"altitudes":{"sunset":0.136,"asr":-0.045}}],"atTown":true}}]},"muftiyat-kg":{"name":"Spiritual Admi\#
nistration of Muslims of Kyrgyzstan (Muftiyat)","country":"KG","versions":[{"cautious":{"fajrAngle":18,"ishaAn\#
gle":16,"maghribMinutes":7,"sunriseSafetyMinutes":-1,"asrSafetyMinutes":2,"rounding":"nearest","sunriseAltitud\#
e":-0.833,"roundings":{},"steps":[]}}]},"muhammadiyah":{"name":"Muhammadiyah","country":"ID","versions":[{"unt\#
il":"2021-03-24","cautious":{"fajrAngle":20,"ishaAngle":18,"roundings":{},"steps":[]}},{"from":"2021-03-24","c\#
autious":{"fajrAngle":18,"ishaAngle":18,"roundings":{},"steps":[]}}]},"muis":{"name":"Majlis Ugama Islam Singa\#
pura (MUIS)","country":"SG","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"fajrSafetyMinutes":1,"dhuh\#
rSafetyMinutes":2,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding":"safe","round\#
ings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngle":18,"fajrSafetyMinutes":1.17,"dhuhrSafetyMinutes":1.\#
7,"asrSafetyMinutes":0.64,"maghribSafetyMinutes":0.65,"ishaSafetyMinutes":0.64,"rounding":"nearest","maghribRa\#
madanMinutes":1,"sunAt":{"sunrise":{"utc":30,"formula":"brief"},"sunset":{"utc":30,"formula":"brief"},"dhuhr":\#
{"utc":30,"formula":"brief"},"asr":{"utc":30,"formula":"brief"},"fajr":{"utc":30,"formula":"brief"},"isha":{"u\#
tc":30,"formula":"brief"}},"altitudes":{"sunrise":0.055,"fajr":-0.135},"sunriseSafetyMinutes":0.43,"roundings"\#
:{"sunset":"safe"},"steps":[],"towns":[{"lat":1.28967,"lng":103.85007,"fajrSafetyMinutes":0.63,"maghribSafetyM\#
inutes":0.63,"altitudes":{"sunrise":-0.041},"sunriseSafetyMinutes":0.8,"latitudes":{"sunrise":1.264,"sunset":1\#
.264,"asr":1.279,"fajr":1.264,"isha":1.275}}],"atTown":true}}]},"mwl":{"name":"Muslim World League","country":\#
null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"roundings":{},"steps":[]}}]},"\#
oman-mara":{"name":"Ministry of Endowments and Religious Affairs (Oman)","country":"OM","versions":[{"cautious\#
":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":1,"dhuhrSafetyMinutes":6,"asrSafetyMin\#
utes":6,"maghribSafetyMinutes":6,"ishaSafetyMinutes":1,"rounding":"nearest","roundings":{},"steps":[]},"closes\#
t":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":0.43,"dhuhrSafetyMinutes":5.41,"asrSa\#
fetyMinutes":5.39,"maghribSafetyMinutes":5.4,"ishaSafetyMinutes":0.4,"rounding":"nearest","sunAt":{"sunrise":{\#
"utc":0,"formula":"brief"},"sunset":{"utc":0,"formula":"brief"},"dhuhr":{"utc":0,"formula":"brief"},"asr":{"ut\#
c":0,"formula":"brief"},"fajr":{"utc":0,"formula":"brief"},"isha":{"utc":0,"formula":"brief"}},"sunriseSafetyM\#
inutes":0.41,"roundings":{},"steps":[]}}]},"qatar":{"name":"Qatar Calendar House","country":"QA","versions":[{\#
"cautious":{"fajrAngle":18,"ishaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":-1,"sunriseSafetyMinutes":0\#
,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSafetyMinutes":2,"ishaSafetyMinutes":2,"rounding":"safe",\#
"sunPosition":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaMinutes":90,"maghribMinutes"\#
:0,"fajrSafetyMinutes":-1.14,"sunriseSafetyMinutes":-0.08,"dhuhrSafetyMinutes":0.96,"asrSafetyMinutes":0.24,"m\#
aghribSafetyMinutes":5.46,"ishaSafetyMinutes":5.46,"rounding":"nearest","sunPosition":"instant","altitudes":{"\#
sunset":0.725,"asr":-0.145},"roundings":{"sunset":"safe"},"steps":[]}}]},"qmi-azerbaijan":{"name":"Caucasus Mu\#
slims Board (Azerbaijan)","country":"AZ","versions":[{"cautious":{"fajrAngle":16,"ishaAngle":15,"maghribAngle"\#
:3.5,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSafet\#
yMinutes":1,"ishaSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"cl\#
osest":{"fajrAngle":16,"ishaAngle":15,"maghribAngle":3.5,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.55,\#
"dhuhrSafetyMinutes":0.12,"asrSafetyMinutes":0.92,"maghribSafetyMinutes":-1.54,"ishaSafetyMinutes":-0.74,"roun\#
ding":"nearest","sunriseAltitude":-0.833,"year":1956,"sunAt":{"sunrise":{"utc":21,"formula":"brief"},"maghrib"\#
:{"utc":30},"dhuhr":{"utc":21},"asr":{"utc":30},"fajr":{"utc":21,"formula":"brief"},"isha":{"utc":30}},"altitu\#
des":{"sunrise":-0.09,"maghrib":-0.285,"asr":0.14,"fajr":-0.015,"isha":-0.135},"roundings":{},"steps":[],"town\#
s":[{"lat":40.37767,"lng":49.89201,"fajrSafetyMinutes":0.01,"sunriseSafetyMinutes":0.32,"asrSafetyMinutes":-0.\#
26,"maghribSafetyMinutes":-0.11,"ishaSafetyMinutes":-0.37,"altitudes":{"sunrise":-0.045,"maghrib":-0.028,"asr"\#
:-0.062,"fajr":-0.015,"isha":-0.066},"latitudes":{"sunrise":40.356,"maghrib":40.445,"asr":40.489,"fajr":40.374\#
,"isha":40.408}}],"atTown":true}}]},"tatarstan":{"name":"Spiritual Administration of Muslims of the Republic o\#
f Tatarstan","country":"RU","highLatitude":"tatarstan","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":15,\#
"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":2\#
,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"i\#
nstant","roundings":{},"steps":[{"kind":"fixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"},{"\#
kind":"fixed_minutes","anchor":"sunset","minutes":90,"triggerAngle":18,"prayers":"isha"}]},"closest":{"fajrAng\#
le":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":-0.58,"sunriseSafetyMinutes":0.39,"dhuhrSafetyMin\#
utes":0.5,"asrSafetyMinutes":0.14,"maghribSafetyMinutes":0.51,"ishaSafetyMinutes":0.49,"rounding":"nearest","s\#
unriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exa\#
ct"},"dhuhr":{"formula":"exact"},"asr":{"formula":"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact\#
"}},"altitudes":{"sunset":-0.01,"asr":-0.09,"fajr":0.01},"asrShadow":"noon","roundings":{},"steps":[{"kind":"f\#
ixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"},{"kind":"fixed_minutes","anchor":"sunset","m\#
inutes":90,"triggerAngle":17.9,"prayers":"isha"}],"towns":[{"lat":55.78874,"lng":49.12214,"sunriseSafetyMinute\#
s":0.43,"dhuhrSafetyMinutes":0.48,"asrSafetyMinutes":0.2,"maghribSafetyMinutes":0.42,"ishaSafetyMinutes":0.43,\#
"altitudes":{"sunrise":-0.011,"sunset":-0.026,"asr":-0.081,"fajr":0.011,"isha":-0.007},"latitudes":{"sunrise":\#
55.778,"sunset":55.778,"asr":55.778,"fajr":55.786,"isha":55.778}},{"lat":54.85821,"lng":53.08006,"fajrSafetyMi\#
nutes":-0.49,"sunriseSafetyMinutes":0.51,"ishaSafetyMinutes":0.51,"altitudes":{"sunrise":-0.011,"sunset":-0.01\#
1,"isha":0.004},"latitudes":{"sunset":54.854,"fajr":54.862,"isha":54.869}},{"lat":54.5378,"lng":52.7985,"fajrS\#
afetyMinutes":-0.43,"sunriseSafetyMinutes":0.56,"dhuhrSafetyMinutes":0.51,"maghribSafetyMinutes":0.45,"ishaSaf\#
etyMinutes":0.44,"altitudes":{"sunrise":-0.011,"sunset":-0.011,"fajr":-0.007,"isha":-0.007},"latitudes":{"sunr\#
ise":54.534,"sunset":54.53,"fajr":54.534,"isha":54.534}},{"lat":55.72792,"lng":53.1022,"fajrSafetyMinutes":-0.\#
57,"sunriseSafetyMinutes":0.43,"dhuhrSafetyMinutes":0.47,"ishaSafetyMinutes":0.51,"altitudes":{"sunrise":-0.01\#
1,"sunset":-0.011,"fajr":0.008,"isha":0.008},"latitudes":{"sunrise":55.721,"sunset":55.721,"fajr":55.729,"isha\#
":55.725}}],"atTown":true}}]},"tunisia":{"name":"Institut National de la M\u00e9t\u00e9orologie (Tunisia)","country":"TN\#
","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"dhuhrSafetyMinutes":8,"asrSafetyMinutes":1,"maghribS\#
afetyMinutes":5,"ishaSafetyMinutes":4,"rounding":"nearest","roundings":{},"steps":[]},"closest":{"fajrAngle":1\#
8,"ishaAngle":18,"dhuhrSafetyMinutes":7,"asrSafetyMinutes":0,"maghribSafetyMinutes":2.53,"ishaSafetyMinutes":0\#
.21,"rounding":"nearest","altitudes":{"sunset":-0.07,"fajr":-0.115,"isha":-0.13},"sunAt":{"dhuhr":{"utc":0},"a\#
sr":{"utc":0}},"fajrSafetyMinutes":-0.29,"roundings":{},"steps":[],"towns":[{"lat":36.8,"lng":10.183,"maghribS\#
afetyMinutes":1.61,"ishaSafetyMinutes":-0.01,"altitudes":{"sunset":-0.164,"fajr":-0.097,"isha":-0.1},"fajrSafe\#
tyMinutes":0.03,"latitudes":{"sunset":36.796}},{"lat":33.924,"lng":8.131,"maghribSafetyMinutes":1.88,"ishaSafe\#
tyMinutes":0.03,"altitudes":{"sunset":-0.235,"fajr":-0.245,"isha":-0.211},"fajrSafetyMinutes":0.17},{"lat":37.\#
276,"lng":9.873,"maghribSafetyMinutes":2.02,"ishaSafetyMinutes":0.01,"altitudes":{"sunset":-0.164,"fajr":-0.15\#
6,"isha":-0.166},"fajrSafetyMinutes":-0.05},{"lat":32.933,"lng":10.45,"dhuhrSafetyMinutes":7.01,"maghribSafety\#
Minutes":1.94,"ishaSafetyMinutes":0.06,"altitudes":{"sunset":-0.505,"fajr":-0.482,"isha":-0.485},"fajrSafetyMi\#
nutes":-0.06,"latitudes":{"fajr":32.941}}],"atTown":true}}]},"umm-al-qura":{"name":"Umm al-Qura (Saudi Arabia)\#
","country":"SA","versions":[{"until":"2008-12-29","cautious":{"fajrAngle":19,"roundings":{},"steps":[]},"clos\#
est":{"fajrAngle":19,"rounding":"nearest","roundings":{},"steps":[]}},{"from":"2008-12-29","cautious":{"fajrAn\#
gle":18.5,"ishaMinutes":90,"ishaRamadanMinutes":120,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMin\#
utes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding"\#
:"safe","sunriseAltitude":-0.833,"sunPosition":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":18.\#
5,"ishaMinutes":90,"ishaRamadanMinutes":120,"maghribMinutes":0,"fajrSafetyMinutes":0.79,"sunriseSafetyMinutes"\#
:-0.55,"dhuhrSafetyMinutes":0.51,"asrSafetyMinutes":0.97,"maghribSafetyMinutes":0.51,"ishaSafetyMinutes":0.51,\#
"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact"},"\#
sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"utc":21,"formula":"exact"},"fajr":{"utc":21,"f\#
ormula":"exact"},"isha":{"formula":"exact"}},"altitudes":{"sunrise":0.015,"asr":0.09,"fajr":-0.05},"roundings"\#
:{"sunset":"safe"},"steps":[],"towns":[{"lat":21.4225,"lng":39.8262,"fajrSafetyMinutes":2.72,"sunriseSafetyMin\#
utes":-0.47,"asrSafetyMinutes":1.55,"maghribSafetyMinutes":0.65,"ishaSafetyMinutes":0.65,"altitudes":{"sunset"\#
:0.03,"asr":0.215,"fajr":-0.492},"latitudes":{"fajr":21.322}},{"lat":24.7136,"lng":46.6753,"fajrSafetyMinutes"\#
:3.2,"sunriseSafetyMinutes":-0.48,"asrSafetyMinutes":2.34,"altitudes":{"asr":0.36,"fajr":-0.589},"latitudes":{\#
"sunrise":24.71,"sunset":24.71,"asr":24.621,"fajr":24.572}},{"lat":28.3835,"lng":36.5662,"fajrSafetyMinutes":2\#
.48,"sunriseSafetyMinutes":-0.61,"dhuhrSafetyMinutes":0.5,"asrSafetyMinutes":2.44,"maghribSafetyMinutes":0.52,\#
"ishaSafetyMinutes":0.52,"altitudes":{"sunrise":0.026,"asr":0.364,"fajr":-0.418},"latitudes":{"asr":28.254,"fa\#
jr":28.269}},{"lat":30.9753,"lng":41.0381,"fajrSafetyMinutes":2.63,"sunriseSafetyMinutes":-0.47,"asrSafetyMinu\#
tes":2.26,"altitudes":{"asr":0.32,"fajr":-0.444},"latitudes":{"asr":30.845,"fajr":30.835}},{"lat":16.8892,"lng\#
":42.5511,"fajrSafetyMinutes":3.44,"sunriseSafetyMinutes":-0.48,"dhuhrSafetyMinutes":0.49,"asrSafetyMinutes":1\#
.28,"altitudes":{"asr":0.173,"fajr":-0.671},"latitudes":{"asr":16.938,"fajr":16.774}}],"atTown":true}}]},"uoif\#
":{"name":"UOIF (Musulmans de France)","country":"FR","versions":[{"cautious":{"fajrAngle":12,"ishaAngle":12,"\#
maghribMinutes":0,"fajrSafetyMinutes":-5,"dhuhrSafetyMinutes":5,"maghribSafetyMinutes":5,"roundings":{},"steps\#
":[]}}]},"uzbekistan":{"name":"Muslims Board of Uzbekistan","country":"UZ","versions":[{"until":"2025-06-26","\#
cautious":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-\#
1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":0,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"neare\#
st","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribM\#
inutes":0,"fajrSafetyMinutes":0.54,"sunriseSafetyMinutes":0.44,"dhuhrSafetyMinutes":4.92,"asrSafetyMinutes":-0\#
.05,"maghribSafetyMinutes":2.39,"ishaSafetyMinutes":-0.56,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt\#
":{"sunrise":{"local":6},"sunset":{"local":18},"dhuhr":{"local":12},"asr":{"local":13},"fajr":{"local":5},"ish\#
a":{"local":18}},"altitudes":{"sunrise":-0.11,"sunset":-0.09,"asr":0.02,"fajr":0.04},"roundings":{},"steps":[]\#
}},{"from":"2025-06-26","cautious":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":1\#
,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":0,"maghribSafetyMinutes":4,"ishaSafetyMin\#
utes":0,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":15.6,"\#
ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":0.31,"sunriseSafetyMinutes":0.73,"dhuhrSafetyMinutes":4\#
.9,"asrSafetyMinutes":-0.17,"maghribSafetyMinutes":3.79,"ishaSafetyMinutes":-0.43,"rounding":"nearest","sunris\#
eAltitude":-0.833,"sunAt":{"sunrise":{"local":6},"sunset":{"local":18},"dhuhr":{"local":12},"asr":{"local":13}\#
,"fajr":{"local":5},"isha":{"local":18}},"altitudes":{"sunrise":-0.14,"fajr":0.075,"isha":0.03},"roundings":{}\#
,"steps":[]}}]},"wifaq-ul-ulama":{"name":"Wifaq ul Ulama","country":"GB","highLatitude":"wifaq-ul-ulama","vers\#
ions":[{"cautious":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinut\#
es":0,"dhuhrSafetyMinutes":4,"asrSafetyMinutes":1,"maghribSafetyMinutes":5,"ishaSafetyMinutes":0,"rounding":"s\#
afe","sunriseAltitude":-0.833,"roundings":{},"steps":[{"kind":"night_fraction","fraction":0.14285714285714285,\#
"prayers":"isha"},{"kind":"night_fraction","fraction":0.496,"prayers":"fajr"}]},"closest":{"fajrAngle":18,"ish\#
aAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":-0.07,"sunriseSafetyMinutes":-0.1,"dhuhrSafetyMinutes":3.9,"\#
asrSafetyMinutes":-0.06,"maghribSafetyMinutes":4.9,"ishaSafetyMinutes":-0.09,"rounding":"nearest","sunriseAlti\#
tude":-0.833,"sunAt":{"sunrise":{"formula":"brief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"\#
asr":{"utc":24,"formula":"exact"},"fajr":{"formula":"brief"},"isha":{"formula":"brief"}},"roundings":{"sunset"\#
:"safe"},"steps":[{"kind":"night_fraction","fraction":0.14285714285714285,"night":"coming","prayers":"isha"},{\#
"kind":"night_fraction","fraction":0.5,"prayers":"fajr"}],"towns":[{"lat":51.50853,"lng":-0.12574,"asrSafetyMi\#
nutes":0.7,"ishaSafetyMinutes":-0.1,"altitudes":{"asr":0.105,"isha":0.011},"latitudes":{"asr":51.442,"isha":51\#
.468}}],"atTown":true}}]},"yemen-awqaf":{"name":"General Authority for Awqaf and Guidance (Yemen)","country":"\#
YE","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"dhuhrSafetyMinutes":10,"maghrib\#
SafetyMinutes":10,"rounding":"nearest","roundings":{},"steps":[]}}]}},"highLatitudeRules":{"angle-based":[{"ki\#
nd":"angle_based","prayers":"both"}],"one-seventh":[{"kind":"night_fraction","fraction":0.14285714285714285,"p\#
rayers":"both"}],"middle-of-night":[{"kind":"night_fraction","fraction":0.5,"prayers":"both"}],"one-seventh-is\#
ha-summer":[{"kind":"night_fraction","fraction":0.14285714285714285,"prayers":"isha","appliesFrom":"05-15","ap\#
pliesUntil":"07-31"}],"tatarstan":[{"kind":"fixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"}\#
,{"kind":"fixed_minutes","anchor":"sunset","minutes":90,"triggerAngle":18,"prayers":"isha"}],"wifaq-ul-ulama":\#
[{"kind":"night_fraction","fraction":0.14285714285714285,"prayers":"isha"},{"kind":"night_fraction","fraction"\#
:0.496,"prayers":"fajr"}],"nearest-latitude":[{"kind":"nearest_latitude","latitude":45,"prayers":"both"}]},"ra\#
madan":[[-31590,30],[-31235,29],[-30881,30],[-30526,29],[-30172,30],[-29818,30],[-29464,30],[-29109,29],[-2875\#
5,30],[-28400,29],[-28046,30],[-27691,29],[-27337,30],[-26983,30],[-26629,30],[-26274,29],[-25920,30],[-25565,\#
29],[-25211,30],[-24857,30],[-24503,30],[-24149,30],[-23794,29],[-23440,30],[-23085,29],[-22730,29],[-22376,29\#
],[-22022,30],[-21668,30],[-21314,30],[-20959,29],[-20604,29],[-20250,30],[-19895,29],[-19541,30],[-19187,30],\#
[-18833,30],[-18478,29],[-18124,30],[-17769,30],[-17414,29],[-17060,29],[-16706,29],[-16352,29],[-15998,30],[-\#
15643,29],[-15288,29],[-14934,30],[-14580,30],[-14226,30],[-13872,30],[-13517,29],[-13162,29],[-12808,29],[-12\#
453,29],[-12099,29],[-11745,29],[-11391,29],[-11037,30],[-10682,29],[-10327,29],[-9973,29],[-9619,30],[-9265,3\#
0],[-8911,30],[-8556,29],[-8202,30],[-7847,29],[-7493,30],[-7138,29],[-6784,29],[-6430,30],[-6076,30],[-5721,2\#
9],[-5366,29],[-5012,30],[-4657,29],[-4303,29],[-3949,29],[-3595,30],[-3240,29],[-2886,30],[-2531,29],[-2177,3\#
0],[-1823,30],[-1469,30],[-1114,29],[-760,30],[-405,29],[-50,29],[304,29],[658,30],[1012,30],[1366,30],[1721,2\#
9],[2075,30],[2430,29],[2785,29],[3139,29],[3493,29],[3847,29],[4201,29],[4556,29],[4910,30],[5265,29],[5619,3\#
0],[5973,30],[6327,30],[6682,29],[7036,30],[7391,29],[7746,29],[8100,30],[8454,30],[8808,30],[9162,30],[9517,2\#
9],[9871,30],[10226,29],[10580,30],[10934,30],[11288,30],[11642,30],[11997,29],[12351,30],[12706,30],[13060,30\#
],[13415,29],[13769,30],[14123,30],[14478,29],[14832,30],[15187,29],[15541,30],[15895,30],[16249,30],[16604,29\#
],[16958,30],[17313,29],[17667,30],[18022,29],[18376,30],[18730,30],[19084,30],[19439,29],[19793,30],[20148,29\#
],[20502,30],[20857,29],[21211,29],[21565,29],[21919,30],[22274,29],[22629,29],[22983,30],[23337,30],[23691,30\#
],[24045,30],[24400,29],[24754,30],[25109,29],[25463,30],[25818,29],[26172,30],[26526,30],[26880,30],[27235,29\#
],[27590,29],[27944,30],[28299,29],[28653,30],[29007,30],[29361,30],[29716,29],[30070,30],[30425,29],[30779,30\#
],[31134,29],[31488,29],[31842,29],[32196,30],[32551,29],[32906,29],[33260,30],[33614,30],[33968,30],[34322,30\#
],[34677,29],[35031,30],[35386,29],[35741,29],[36095,29],[36449,29],[36803,29],[37157,29],[37512,29],[37866,30\#
],[38221,29],[38575,30],[38929,30],[39283,30],[39637,30],[39992,29],[40347,29],[40701,30],[41056,29],[41410,30\#
],[41764,30],[42118,30],[42473,29],[42828,29],[43182,30],[43537,29],[43891,29],[44245,29],[44599,30],[44953,30\#
],[45308,29],[45663,29],[46017,30],[46371,30],[46725,30],[47080,29],[47434,29],[47789,29],[48143,30],[48498,29\#
],[48852,30],[49206,30],[49560,30],[49915,29],[50269,30],[50624,29],[50978,30],[51333,29],[51687,29],[52041,29\#
],[52395,29],[52750,29],[53104,30],[53459,29],[53813,30],[54167,30],[54521,30],[54876,29],[55230,30],[55585,29\#
],[55939,30],[56294,29],[56648,30],[57002,30],[57356,30],[57710,30],[58065,30],[58420,29],[58774,30],[59128,30\#
],[59482,30],[59836,30],[60191,30],[60546,29],[60901,29],[61255,30],[61609,30],[61963,30],[62317,30],[62672,29\#
],[63027,29],[63381,30],[63736,29],[64090,30],[64444,30],[64798,30],[65152,30],[65507,29],[65862,29],[66216,30\#
],[66570,30],[66924,30],[67279,29],[67633,29],[67987,30],[68342,30],[68697,29],[69051,30],[69405,30],[69759,30\#
],[70113,30],[70468,29],[70822,30],[71177,29],[71531,30],[71885,30],[72239,30],[72593,30],[72948,29],[73303,29\#
],[73657,30],[74012,29],[74366,30],[74720,30]]}
"""# }
// END DATA
