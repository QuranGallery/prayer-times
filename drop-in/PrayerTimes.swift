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
  /// sunset, Maghrib and the end of suhoor, and what a method counts from them.
  public var height: Double?
  /// Imsak as minutes before Fajr, rounded down by most methods. Without it, `imsak` is nil.
  public var imsakMinutes: Double?
  /// Overrides Ramadan detection in the Umm al-Qura calendar.
  public var ramadan: Bool?
  /// Minutes to add to each time: ["dhuhr": 2].
  public var adjustments: [String: Double]
  /// Minutes needed to pray Isha before the next Fajr, from 0 to 120. With a nearest-latitude rule, an Isha angle
  /// that leaves no more is replaced as if twilight lasted all night. Nil means 0: only one that leaves nothing.
  public var ishaRoom: Double?

  public init(
    lat: Double, lng: Double, timeZone: TimeZone, method: PrayerMethod, date: PrayerDate? = nil,
    asr: String = "standard", highLatitude: String? = nil, match: String = "cautious",
    elevation: Double? = nil, height: Double? = nil,
    imsakMinutes: Double? = nil, ramadan: Bool? = nil, adjustments: [String: Double] = [:],
    ishaRoom: Double? = nil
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
    self.ishaRoom = ishaRoom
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

  /// Parts of the night that begins at the date's sunset and ends at the next Fajr. Options as for `prayerTimes`.
  public static func nightParts(_ options: PrayerOptions) throws -> NightParts {
    let request = try Request(options)
    let day = try localDay(request, options.date)
    var known = true
    if case .local = options.date { known = !skipped(day, zone: request.zone) }
    let next = skipped(day + 1, zone: request.zone) ? day + 2 : day + 1
    guard known, let start = try uncapped(request, day)[.sunset],
      let end = try uncapped(request, next)[.fajr], end > start
    else {
      return NightParts(firstThird: nil, midnight: nil, lastThird: nil, lastSixth: nil)
    }
    let night = end - start
    return NightParts(
      firstThird: date(fromMilliseconds: ((start + night / 3) / 60_000).rounded(.down) * 60_000),
      midnight: date(fromMilliseconds: ((start + night / 2) / 60_000).rounded(.down) * 60_000),
      lastThird: date(fromMilliseconds: ((end - night / 3) / 60_000).rounded(.up) * 60_000),
      lastSixth: date(fromMilliseconds: ((end - night / 6) / 60_000).rounded(.up) * 60_000))
  }

  /// Parts of the day from the date's Fajr to its sunset. Options as for `prayerTimes`.
  public static func dayParts(_ options: PrayerOptions) throws -> DayParts {
    let request = try Request(options)
    let day = try localDay(request, options.date)
    var known = true
    if case .local = options.date { known = !skipped(day, zone: request.zone) }
    let times = known ? try timesOn(request, day) : [:]
    guard let start = times[.fajr], let end = times[.sunset], end > start else {
      return DayParts(quarter: nil, middle: nil)
    }
    let length = end - start
    return DayParts(
      quarter: date(fromMilliseconds: ((start + length / 4) / 60_000).rounded(.up) * 60_000),
      middle: date(fromMilliseconds: ((start + length / 2) / 60_000).rounded(.down) * 60_000))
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
    /// When the first third ends, rounded down.
    public let firstThird: Date?
    /// Halfway from sunset to the next Fajr, rounded down.
    public let midnight: Date?
    /// When the last third of that night begins, rounded up.
    public let lastThird: Date?
    /// When the last sixth begins, rounded up.
    public let lastSixth: Date?
  }

  /// Parts of the day from Fajr to sunset on one local date. Nil where the date has no Fajr or no sunset.
  public struct DayParts: Sendable {
    /// When a quarter has passed, rounded up.
    public let quarter: Date?
    /// Halfway, rounded down.
    public let middle: Date?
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
    fileprivate var ruleMargins: [String: Double]?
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
    out.ruleMargins = t.ruleMargins ?? ruleMargins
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
    let ishaRoom: Double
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
      if let room = options.ishaRoom { try requireNumber("ishaRoom", room, 0...120) }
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
      ishaRoom = options.ishaRoom ?? 0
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
  /// Hours between two steps of the solver that count as the same time.
  fileprivate static let settled = 1e-6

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
      var equation = 0.0
      // Cosine of the hour angle at which the sun of a moment is at the altitude.
      func cosHour(_ moment: Double) -> Double {
        let position = sun(moment)
        equation = (noonEquation ?? position.equation) / 60
        if let shadow {
          let declination = noonDeclination ?? position.declination
          // Below the horizon at noon only refraction shows the sun, and nothing casts a shadow.
          if abs(lat - declination) >= 90 { return .nan }
          sinAlt = sin(atan(1 / (shadow + tan(abs(lat - declination) * d2r))) + added)
        }
        return (sinAlt - sin(lat * d2r) * sin(position.declination * d2r))
          / (cos(lat * d2r) * cos(position.declination * d2r))
      }
      let once = atMidnight || tunedHour != nil
      var step = Double.infinity
      for _ in 0..<(once ? 1 : 4) {
        let x = cosHour(t)
        guard -1 <= x && x <= 1 else {
          if once { return nil }
          step = .infinity
          break
        }
        let hours = acos(x) / d2r / 15
        let next = noon - equation + (morning ? -hours : hours)
        step = abs(next - t)
        t = next
      }
      if once || step < settled { return t }
      // On the first and last days of an event the sun of noon does not get there, but that of the event itself may: it is
      // looked for between noon, when the sun is above the altitude, and midnight, when it is below.
      var above = transit
      var below = transit + (morning ? -12 : 12)
      guard cosHour(above) <= 1, cosHour(below) >= -1 else { return nil }
      for _ in 0..<30 {
        let middle = (above + below) / 2
        let x = cosHour(middle)
        if cos((middle - noon + equation) * 15 * d2r) > x { above = middle } else { below = middle }
      }
      return (above + below) / 2
    }

    /// The event solved with its own data where that moves it by 5 minutes or less.
    func at(_ altitude: Altitude, morning: Bool, event: String?, lat: Double) -> Double? {
      let plain = iterate(altitude, morning: morning, event: event, lat: lat, tuned: false)
      let tunable =
        lookup(sunAt, event) != nil || (lookup(altitudes, event) ?? 0) != 0
        || (event == "asr" && asrHours != nil) || (event != nil && waveAll)
      guard let plain, tunable else { return plain }
      let tuned: Double
      if let exact = iterate(altitude, morning: morning, event: event, lat: lat, tuned: true) {
        tuned = waveAll ? exact + wave : exact
      } else {
        // The sun never gets to the fitted altitude: the event is past the last moment it could be, which is outside the
        // day's middle, or towards noon for a sun that is hardly up.
        tuned = (abs(plain - transit) > 6) == morning ? -.infinity : .infinity
      }
      // Far from the authority's own country a fitted setting can move a time by hours: it is held at 5 minutes.
      return min(max(tuned, plain - 5.0 / 60), plain + 5.0 / 60)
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
    let borrowIsha: Double?
  }

  /// Some authorities' own Maghrib is up to 0.7 minutes before the sunset calculated here. Far from its authority a fitted
  /// one could fall well before: it may not. Sunset is never shown after Maghrib.
  fileprivate static func keepSunset(_ v: MethodParameters, _ times: [Moment: Double]) -> [Moment: Double] {
    guard var maghrib = times[.maghrib], let sunset = times[.sunset], maghrib < sunset else { return times }
    if sunset - maghrib > 0.7 {
      // A caller's own margin may do that; a fitted setting may not.
      if v.altitudes == nil && v.latitudes == nil && v.year == nil { return times }
      maghrib = sunset - 0.7
    }
    var out = times
    out[.maghrib] = maghrib
    out[.sunset] = maghrib
    return out
  }

  /// Unrounded minutes after local midnight, one per time that exists. Empty on a polar day or night.
  fileprivate static func compute(_ v: MethodParameters, _ day: Int, _ place: Place) -> [Moment: Double] {
    if let monthly = v.monthly { return monthlyTimes(v, monthly, day, place) }
    let times = computeOn(v, day, place)
    guard let year = v.year, !times.isEmpty else { return times }
    // The authority prints the table of one year every year. Another year's sun may only move a time a little, also far
    // north, where it would move it further.
    let date = civil(fromDays: day)
    let tableDay = daysFromCivil(year, date.month, 1) + date.day - 1
    let printed = computeOn(v, tableDay, place)
    var out: [Moment: Double] = [:]
    for (moment, x) in times {
      out[moment] = x + min(max((printed[moment] ?? x) - x, -5), 5)
    }
    return keepSunset(v, out)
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
      steps: place.steps, elevation: place.elevation, height: place.height, imsakMinutes: place.imsakMinutes,
      borrowIsha: place.borrowIsha)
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
      elevation: nil, height: nil, imsakMinutes: nil, borrowIsha: nil)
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
    return keepSunset(v, times)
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
          steps: place.steps, elevation: place.elevation, height: 0, imsakMinutes: place.imsakMinutes,
          borrowIsha: place.borrowIsha)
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
        imsakMinutes: place.imsakMinutes, borrowIsha: place.borrowIsha)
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
    let dawn = fajr
    var isha: Double?
    if let angle = v.ishaAngle {
      isha = solveLocal(.degrees(-angle), morning: false, event: "isha")
    } else if var minutes = v.ishaMinutes {
      if place.ramadan, let ramadanMinutes = v.ishaRamadanMinutes {
        minutes = ramadanMinutes
      }
      isha = sunset + minutes
    }

    r = keepSunset(v, r)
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

    let (fajrByAngle, ishaByAngle) = (fajr, isha)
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
          let night = sunrise + 1440 - sunset
          let first = v.fajrAngle.flatMap { there.solve(.degrees(-$0), morning: true) }
          let last = v.ishaAngle.flatMap { there.solve(.degrees(-$0), morning: false) }
          let morning = first.map { rise - $0 } ?? 0
          let evening = last.map { $0 - set } ?? 0
          // As many minutes as there, or the same share of the night: also where the minutes do not fit beside the other sign.
          let setIsha = place.borrowIsha == nil ? isha : nil
          let dusk = setIsha.map { $0 - sunset } ?? evening * 60
          let dawnLength = fajr.map { sunrise - $0 } ?? morning * 60
          let fits = step.take == "minutes" && dusk + dawnLength + (place.borrowIsha ?? 0) < night
          let scale = fits ? 60 : night / (rise + 24 - set)
          if fajr == nil, first != nil { fajr = sunrise - morning * scale }
          if setIsha == nil, last != nil { isha = sunset + evening * scale }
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

    // A rule the caller chose takes the authority's own margins: the fitted ones belong to a twilight not used then.
    if let fajrTime = fajr {
      let margin = (v.ruleMargins == nil || fajr == fajrByAngle ? v.fajrSafetyMinutes : v.ruleMargins?["fajr"]) ?? 0
      r[.fajr] = fajrTime + margin
      if let minutes = place.imsakMinutes {
        r[.imsak] = fajrTime + margin - minutes
      }
      // Whoever is high up sees the dawn earlier too. Only the end of eating follows it: Fajr is the dawn on the ground.
      // Where no night is dark enough for that, eating ends when the sun is lowest.
      var seen = fajrTime
      if lower > 0, fajr == dawn, let angle = v.fajrAngle {
        seen = solveLocal(.degrees(-angle - lower), morning: true, event: "fajr") ?? (solver.transit + place.offset) * 60 - 720
      }
      r[.suhoorEnd] = min(r[.imsak] ?? .infinity, seen + min(0, margin))
    }
    if let ishaTime = isha {
      r[.isha] = ishaTime + ((v.ruleMargins == nil || isha == ishaByAngle ? v.ishaSafetyMinutes : v.ruleMargins?["isha"]) ?? 0)
    }
    return r
  }

  /// The times of one day: the settings of that day, the capped Isha, and the Fajr that ends the night.
  fileprivate static func timesOn(_ request: Request, _ day: Int) throws -> [Moment: Double] {
    var times = try uncapped(request, day)
    guard var isha = times[.isha] else { return times }
    // On short nights both can fall near the middle of the night, and margins can push Isha past the next day's Fajr.
    if let dhuhr = times[.dhuhr], isha - dhuhr < 9 * 3_600_000 { return times }
    guard let fajr = try uncapped(request, day + 1)[.fajr] else { return times }
    if fajr - isha <= request.ishaRoom * 60_000 {
      // Too little is left to pray it in: a rule that borrows a twilight borrows this one too.
      times[.isha] = try uncapped(request, day, borrowIsha: request.ishaRoom)[.isha]
      guard let borrowed = times[.isha] else { return times }
      isha = borrowed
    }
    if fajr >= isha { return times }
    // No Isha is left where the next Fajr comes before this evening's Maghrib.
    if let evening = times[.maghrib] ?? times[.sunset], fajr > evening {
      times[.isha] = fajr
    } else {
      times[.isha] = nil
    }
    return times
  }

  /// The times of one day before the cap on Isha, in milliseconds since 1970.
  fileprivate static func uncapped(_ request: Request, _ day: Int, borrowIsha: Double? = nil) throws -> [Moment: Double] {
    var (v, lat, lng) = try settingsOn(request, day)
    if request.highLatitude == nil || request.highLatitude == request.registryHighLatitude { v.ruleMargins = nil }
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
      elevation: request.elevation, height: request.height, imsakMinutes: request.imsakMinutes,
      borrowIsha: borrowIsha)
    var t = compute(v, solarDay, place)

    let late = (t[.maghrib] ?? -.infinity) >= (t[.sunset] ?? .infinity)
    let roundings = v.roundings ?? [:]
    for (moment, x) in t {
      let rule = moment == .suhoorEnd ? "down" : roundings[moment.rawValue] ?? v.rounding ?? "nearest"
      t[moment] = roundTime(x, moment, rule)
    }
    // Sunset rounds up, and Maghrib may not.
    if late, let maghrib = t[.maghrib], let sunset = t[.sunset], maghrib < sunset {
      t[.sunset] = maghrib
    }
    // Near the polar circles, on the shortest days and nights, a rule or a margin can push one time past the next.
    // Such a time means nothing.
    if let asr = t[.asr], let dhuhr = t[.dhuhr],
      asr <= dhuhr || asr >= min(t[.maghrib] ?? .infinity, t[.sunset] ?? .infinity)
    {
      t[.asr] = nil
    }
    if let sunrise = t[.sunrise], let dhuhr = t[.dhuhr] {
      if let fajr = t[.fajr], fajr >= sunrise {
        t[.fajr] = nil
        t[.suhoorEnd] = nil
        t[.imsak] = nil
      }
      if dhuhr <= sunrise || dhuhr >= (t[.sunset] ?? .infinity) {
        t[.dhuhr] = nil
      }
      if let isha = t[.isha], isha <= (t[.maghrib] ?? t[.sunset] ?? -.infinity) {
        t[.isha] = nil
      }
      if sunrise >= (t[.sunset] ?? .infinity) {
        t[.sunrise] = nil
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
    let take: String?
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
      out.ruleMargins = try read("ruleMargins")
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
"sunriseAltitude":-0.833,"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":3,"isha":5}}}]},"alger\#
ia":{"name":"Ministry of Religious Affairs and Wakfs (Algeria)","country":"DZ","versions":[{"cautious":{"fajrA\#
ngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes"\#
:1,"asrSafetyMinutes":1,"maghribSafetyMinutes":4,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":\#
-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinut\#
es":0.99,"sunriseSafetyMinutes":1,"dhuhrSafetyMinutes":0.63,"asrSafetyMinutes":0.88,"maghribSafetyMinutes":3.8\#
4,"ishaSafetyMinutes":0.19,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"equation":"noon"\#
},"sunset":{"equation":"noon"},"dhuhr":{},"asr":{"equation":"noon"},"fajr":{"equation":"noon"},"isha":{"equati\#
on":"noon"}},"altitudes":{"sunrise":-0.08,"sunset":0.045,"asr":0.045,"fajr":-0.075,"isha":-0.085},"roundings":\#
{},"steps":[],"ruleMargins":{"fajr":1,"isha":1},"towns":[{"lat":36.73225,"lng":3.08746,"fajrSafetyMinutes":0.7\#
2,"sunriseSafetyMinutes":0.62,"asrSafetyMinutes":0.54,"maghribSafetyMinutes":3.63,"ishaSafetyMinutes":0.63,"al\#
titudes":{"asr":-0.015,"fajr":-0.019},"latitudes":{"sunrise":36.762,"sunset":36.758,"asr":36.78,"fajr":36.758,\#
"isha":36.766}}],"atTown":true}}]},"awqaf-ae":{"name":"General Authority of Islamic Affairs, Endowments and Za\#
kat (UAE)","country":"AE","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafet\#
yMinutes":1,"sunriseSafetyMinutes":-5,"dhuhrSafetyMinutes":3,"asrSafetyMinutes":2,"maghribSafetyMinutes":4,"is\#
haSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","roundings":{},"steps\#
":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":-0.94,"sunriseSafetyMinu\#
tes":-3.38,"dhuhrSafetyMinutes":2.25,"asrSafetyMinutes":0.62,"maghribSafetyMinutes":1.21,"ishaSafetyMinutes":0\#
.29,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact\#
"},"sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"formula":"exact"},"fajr":{"formula":"exact\#
"},"isha":{"formula":"exact"}},"altitudes":{"sunset":-0.365,"asr":0.025},"asrShadow":"noon","roundings":{},"st\#
eps":[],"ruleMargins":{"fajr":1,"isha":2},"towns":[{"lat":24.45118,"lng":54.39696,"fajrSafetyMinutes":-1.01,"s\#
unriseSafetyMinutes":-0.96,"dhuhrSafetyMinutes":2.38,"asrSafetyMinutes":0.29,"maghribSafetyMinutes":0.52,"isha\#
SafetyMinutes":0.28,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.044,"isha":-0.026},"latitudes":{"as\#
r":24.467}},{"lat":25.40177,"lng":55.47878,"fajrSafetyMinutes":-0.41,"sunriseSafetyMinutes":-0.59,"dhuhrSafety\#
Minutes":2.18,"asrSafetyMinutes":0.11,"maghribSafetyMinutes":0.12,"ishaSafetyMinutes":-0.02,"altitudes":{"sunr\#
ise":-0.549,"sunset":-0.559,"asr":-0.04,"fajr":-0.041,"isha":-0.045},"latitudes":{"asr":25.417}},{"lat":24.191\#
67,"lng":55.76056,"fajrSafetyMinutes":-1.06,"sunriseSafetyMinutes":-2.23,"dhuhrSafetyMinutes":2.92,"asrSafetyM\#
inutes":0.85,"maghribSafetyMinutes":1.12,"ishaSafetyMinutes":0.92,"altitudes":{"sunrise":-0.549,"sunset":-0.57\#
,"asr":-0.04,"fajr":-0.041},"latitudes":{"sunrise":24.207,"sunset":24.207,"asr":24.215,"fajr":24.207,"isha":24\#
.211}},{"lat":25.07725,"lng":55.30927,"fajrSafetyMinutes":-1.95,"sunriseSafetyMinutes":-0.92,"dhuhrSafetyMinut\#
es":2.89,"asrSafetyMinutes":0.88,"maghribSafetyMinutes":2.87,"ishaSafetyMinutes":2.68,"altitudes":{"sunrise":-\#
0.549,"sunset":-0.14,"asr":-0.031,"isha":0.361},"latitudes":{"sunrise":25.085,"sunset":25.13,"asr":25.1,"fajr"\#
:24.77,"isha":25.204},"second":{"fajr":{"latitude":25.19,"minutes":1,"keep":"later"}}},{"lat":25.11641,"lng":5\#
6.34141,"fajrSafetyMinutes":0.13,"sunriseSafetyMinutes":0.15,"dhuhrSafetyMinutes":2.13,"asrSafetyMinutes":0.05\#
,"maghribSafetyMinutes":0.27,"ishaSafetyMinutes":0.13,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.0\#
4},"latitudes":{"sunrise":25.494,"sunset":25.49,"asr":25.501,"fajr":25.501,"isha":25.501}},{"lat":25.78953,"ln\#
g":55.9432,"fajrSafetyMinutes":-0.62,"sunriseSafetyMinutes":-0.74,"dhuhrSafetyMinutes":2.23,"asrSafetyMinutes"\#
:0.16,"maghribSafetyMinutes":0.37,"ishaSafetyMinutes":0.3,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":\#
-0.04,"fajr":-0.03,"isha":0.015},"latitudes":{"sunrise":25.735,"sunset":25.731,"asr":25.735,"fajr":25.735,"ish\#
a":25.743}},{"lat":25.3342,"lng":55.41221,"sunriseSafetyMinutes":-0.92,"asrSafetyMinutes":0.18,"maghribSafetyM\#
inutes":0.39,"ishaSafetyMinutes":0.25,"altitudes":{"sunrise":-0.549,"sunset":-0.514,"asr":-0.04},"latitudes":{\#
"sunrise":25.308,"sunset":25.308,"asr":25.316,"fajr":25.316,"isha":25.316}}],"atTown":true}}]},"awqaf-quds":{"\#
name":"Islamic Awqaf Department, Jerusalem","country":"PS","versions":[{"cautious":{"fajrAngle":18,"ishaAngle"\#
:17.9,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":0,"asrSafetyMinu\#
tes":0,"maghribSafetyMinutes":3,"ishaSafetyMinutes":1,"rounding":"up","sunriseAltitude":-1.6,"elevationCorrect\#
ion":false,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.9,"maghribMinutes":0,"fajrSafet\#
yMinutes":0.54,"sunriseSafetyMinutes":0.91,"dhuhrSafetyMinutes":-0.42,"asrSafetyMinutes":-0.09,"maghribSafetyM\#
inutes":2.31,"ishaSafetyMinutes":0.1,"rounding":"nearest","sunriseAltitude":-1.6,"elevationCorrection":false,"\#
year":1972,"sunAt":{"sunrise":{"utc":21,"equation":"noon"},"sunset":{"utc":21,"equation":"noon"},"dhuhr":{"utc\#
":0,"formula":"exact"},"asr":{"utc":21,"equation":"noon"},"fajr":{"utc":18,"formula":"exact","equation":"noon"\#
},"isha":{"utc":21,"equation":"noon"}},"altitudes":{"asr":0.035,"fajr":-0.205},"roundings":{"sunset":"up"},"st\#
eps":[],"ruleMargins":{"fajr":0,"isha":1},"towns":[{"lat":31.7761,"lng":35.2358,"fajrSafetyMinutes":-3.66,"sun\#
riseSafetyMinutes":-0.31,"asrSafetyMinutes":-1.39,"maghribSafetyMinutes":3.67,"ishaSafetyMinutes":3.31,"altitu\#
des":{"asr":-0.208},"latitudes":{"sunrise":31.31,"sunset":31.16,"asr":31.97,"fajr":30.98,"isha":30.99},"second\#
":{"sunrise":{"latitude":32.11,"minutes":1.13,"keep":"later"},"sunset":{"latitude":31.97,"minutes":-1,"keep":"\#
earlier"},"fajr":{"latitude":32.01,"minutes":3,"keep":"later"},"isha":{"latitude":32.01,"minutes":-3,"keep":"e\#
arlier"}}}],"atTown":true}}]},"bangladesh":{"name":"Islamic Foundation Bangladesh","country":"BD","versions":[\#
{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":2,"sunriseSafetyMinutes":0,"\#
dhuhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMinutes":2,"ishaSafetyMinutes":0,"rounding":"safe","s\#
unriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,\#
"fajrSafetyMinutes":2.44,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMi\#
nutes":4.39,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunset":{"utc":0,"eq\#
uation":"noon"},"fajr":{"utc":0,"equation":"noon"}},"altitudes":{"sunset":0.575,"fajr":-0.09},"roundings":{"su\#
nrise":"safe","dhuhr":"safe","asr":"safe","sunset":"safe","isha":"safe"},"steps":[],"ruleMargins":{"fajr":2,"i\#
sha":0},"towns":[{"lat":22.3384,"lng":91.83168,"fajrSafetyMinutes":2.17,"maghribSafetyMinutes":2.15,"altitudes\#
":{}},{"lat":24.374,"lng":88.60114,"fajrSafetyMinutes":1.74,"maghribSafetyMinutes":1.79,"altitudes":{}}],"atTo\#
wn":true}}]},"bosnia":{"name":"Rijaset of the Islamic Community in Bosnia and Herzegovina","country":"BA","ver\#
sions":[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"sunriseSafetyMinutes":-7,"dhuhrSafetyMi\#
nutes":1,"asrSafetyMinutes":1,"maghribSafetyMinutes":7,"ishaSafetyMinutes":1,"rounding":"safe","sunriseAltitud\#
e":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"sunriseSafet\#
yMinutes":-3.54,"dhuhrSafetyMinutes":1.03,"asrSafetyMinutes":0.64,"maghribSafetyMinutes":6.43,"ishaSafetyMinut\#
es":-0.11,"rounding":"nearest","sunriseAltitude":-0.833,"year":1954,"sunAt":{"sunrise":{"equation":"noon"},"su\#
nset":{"utc":18},"dhuhr":{"utc":11},"asr":{"utc":18},"fajr":{"utc":18,"formula":"exact","equation":"noon"}},"a\#
ltitudes":{"sunrise":-0.43,"sunset":0.065,"asr":0.09,"fajr":0.085,"isha":-0.025},"fajrSafetyMinutes":-0.41,"ro\#
undings":{"sunset":"safe"},"steps":[],"ruleMargins":{"isha":1},"towns":[{"lat":43.86667,"lng":18.43333,"sunris\#
eSafetyMinutes":-5.99,"asrSafetyMinutes":-0.02,"maghribSafetyMinutes":6.52,"ishaSafetyMinutes":0,"altitudes":{\#
"sunset":0.081,"fajr":0.1,"isha":-0.007},"fajrSafetyMinutes":-0.49,"latitudes":{"sunrise":43.98,"sunset":43.87\#
5,"asr":43.845,"fajr":43.875,"isha":43.875},"second":{"sunrise":{"latitude":44.63,"minutes":2.13,"keep":"earli\#
er"}},"asrHours":[0,11,0]}],"atTown":true}}]},"brunei":{"name":"Ministry of Religious Affairs (Brunei)","count\#
ry":"BN","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunr\#
iseSafetyMinutes":-1,"dhuhrSafetyMinutes":2,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyMinutes":\#
1,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngl\#
e":18,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.02,"dhuhrSafetyMinutes":1.09,"asrSa\#
fetyMinutes":0.02,"maghribSafetyMinutes":0.02,"ishaSafetyMinutes":-0.09,"rounding":"nearest","sunriseAltitude"\#
:-0.833,"sunAt":{"sunrise":{"utc":0,"formula":"brief"},"sunset":{"utc":0,"formula":"brief"},"dhuhr":{"utc":0,"\#
formula":"brief"},"asr":{"utc":0,"formula":"brief"},"fajr":{"utc":0,"formula":"brief"},"isha":{"utc":0,"formul\#
a":"brief"}},"altitudes":{"isha":-0.025},"roundings":{},"steps":[],"ruleMargins":{"fajr":1,"isha":1}}}]},"diya\#
net":{"name":"Diyanet \u0130\u015fleri Ba\u015fkanl\u0131\u011f\u0131","country":"TR","versions":[{"until":"1983-01-01","cautious":{"fajrAng\#
le":19,"ishaAngle":17,"roundings":{},"steps":[]},"closest":{"fajrAngle":19,"ishaAngle":17,"rounding":"nearest"\#
,"roundings":{},"steps":[],"ruleMargins":{}}},{"from":"1983-01-01","cautious":{"fajrAngle":18,"ishaAngle":17,"\#
maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-7,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":4,\#
"maghribSafetyMinutes":7,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"sunPosition":"daily\#
_0h_ut","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinu\#
tes":-0.18,"sunriseSafetyMinutes":-7.02,"dhuhrSafetyMinutes":5.07,"asrSafetyMinutes":4.02,"maghribSafetyMinute\#
s":6.91,"ishaSafetyMinutes":-0.03,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"daily_0h_ut","s\#
unAt":{"sunrise":{"utc":0,"formula":"exact"},"sunset":{"utc":0,"formula":"exact"},"dhuhr":{"utc":0,"formula":"\#
exact"},"asr":{"utc":0,"formula":"exact"},"fajr":{"utc":0,"formula":"exact"},"isha":{"utc":0,"formula":"exact"\#
}},"altitudes":{"sunrise":0.03,"sunset":-0.04,"asr":-0.02,"fajr":0.05,"isha":-0.02},"roundings":{"sunset":"saf\#
e"},"steps":[],"ruleMargins":{"fajr":0,"isha":0},"towns":[{"lat":39.91987,"lng":32.85427,"fajrSafetyMinutes":0\#
.08,"sunriseSafetyMinutes":-7.01,"dhuhrSafetyMinutes":5.03,"asrSafetyMinutes":4.11,"maghribSafetyMinutes":7.04\#
,"ishaSafetyMinutes":0.02,"altitudes":{"sunrise":0.011,"asr":0.007,"fajr":-0.007,"isha":-0.005},"latitudes":{"\#
sunrise":39.939,"sunset":39.939,"asr":39.935,"fajr":39.935,"isha":39.935}},{"lat":36.90812,"lng":30.69556,"faj\#
rSafetyMinutes":0.02,"sunriseSafetyMinutes":-6.79,"dhuhrSafetyMinutes":5.08,"asrSafetyMinutes":4.13,"maghribSa\#
fetyMinutes":7.09,"ishaSafetyMinutes":0.06,"altitudes":{"sunrise":-0.022,"asr":0.003,"fajr":0.015,"isha":-0.00\#
5},"latitudes":{"sunrise":36.878,"sunset":36.878,"asr":36.878,"fajr":36.886,"isha":36.878}},{"lat":41.005,"lng\#
":39.72694,"fajrSafetyMinutes":0.08,"sunriseSafetyMinutes":-6.84,"dhuhrSafetyMinutes":5.15,"asrSafetyMinutes":\#
4.15,"maghribSafetyMinutes":7.16,"ishaSafetyMinutes":0.17,"altitudes":{"asr":-0.008,"fajr":0.015,"isha":-0.001\#
},"latitudes":{"isha":40.998}}],"atTown":true}}]},"dum-rf":{"name":"Spiritual Administration of Muslims of the\#
 Russian Federation","country":"RU","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,\#
"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-5,"dhuhrSafetyMinutes":6,"maghribSafetyMinutes":6,"ishaSafetyMin\#
utes":0,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","asrSafetyMinutes":1,"roundings"\#
:{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":-0.06,"sunrise\#
SafetyMinutes":-5.22,"dhuhrSafetyMinutes":4.99,"maghribSafetyMinutes":5.01,"ishaSafetyMinutes":0,"rounding":"n\#
earest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"local":12,"formula":"exact"},"su\#
nset":{"local":24,"formula":"exact"},"dhuhr":{"local":24,"formula":"exact"},"asr":{"local":24,"formula":"exact\#
"},"fajr":{"utc":9,"equation":"noon"},"isha":{"local":24,"formula":"exact"}},"altitudes":{"sunrise":0.025},"as\#
rHours":[12,12,24],"asrSafetyMinutes":-0.31,"roundings":{},"steps":[],"ruleMargins":{"fajr":1,"isha":0}}}]},"e\#
gypt":{"name":"Egyptian General Survey Authority","country":"EG","versions":[{"cautious":{"fajrAngle":19.5,"is\#
haAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":0,"asrSaf\#
etyMinutes":0,"maghribSafetyMinutes":0,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"sunPo\#
sition":"instant","roundings":{},"steps":[]},"closest":{"fajrAngle":19.5,"ishaAngle":17.5,"maghribMinutes":0,"\#
fajrSafetyMinutes":0.21,"sunriseSafetyMinutes":0.34,"dhuhrSafetyMinutes":-0.08,"asrSafetyMinutes":-0.05,"maghr\#
ibSafetyMinutes":0.3,"ishaSafetyMinutes":-0.06,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"in\#
stant","sunAt":{"sunrise":{"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{\#
"formula":"exact"},"fajr":{"formula":"exact"},"isha":{"formula":"exact"}},"altitudes":{"sunrise":-0.095,"sunse\#
t":0.065,"asr":0.01,"fajr":-0.06},"asrShadow":"noon","roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"\#
fajr":0,"isha":0},"towns":[{"lat":30.06263,"lng":31.24967,"fajrSafetyMinutes":-0.13,"sunriseSafetyMinutes":-0.\#
32,"dhuhrSafetyMinutes":-0.1,"asrSafetyMinutes":-0.1,"maghribSafetyMinutes":-0.04,"ishaSafetyMinutes":-0.16,"a\#
ltitudes":{"sunrise":0.034,"fajr":0.003,"isha":-0.015},"latitudes":{"sunrise":30.074,"sunset":30.074,"asr":30.\#
074,"fajr":30.074,"isha":30.074}},{"lat":24.09082,"lng":32.89942,"fajrSafetyMinutes":-0.22,"sunriseSafetyMinut\#
es":0.07,"dhuhrSafetyMinutes":-0.06,"asrSafetyMinutes":-0.06,"maghribSafetyMinutes":-0.02,"ishaSafetyMinutes":\#
-0.01,"altitudes":{"sunrise":-0.041,"fajr":0.033,"isha":0.015},"latitudes":{"sunrise":23.933,"sunset":23.94,"a\#
sr":23.94,"fajr":23.94,"isha":23.94}},{"lat":31.20176,"lng":29.91582,"fajrSafetyMinutes":-0.23,"sunriseSafetyM\#
inutes":-0.25,"dhuhrSafetyMinutes":-0.2,"asrSafetyMinutes":-0.2,"maghribSafetyMinutes":-0.15,"ishaSafetyMinute\#
s":-0.29,"altitudes":{"fajr":0.003,"isha":-0.019},"latitudes":{"sunrise":31.228,"sunset":31.228,"asr":31.228,"\#
fajr":31.228,"isha":31.228}},{"lat":22.22273,"lng":36.64679,"fajrSafetyMinutes":-0.25,"sunriseSafetyMinutes":-\#
0.08,"dhuhrSafetyMinutes":-0.01,"asrSafetyMinutes":0,"maghribSafetyMinutes":0.05,"ishaSafetyMinutes":-0.01,"al\#
titudes":{"fajr":0.052}},{"lat":31.55371,"lng":25.15793,"fajrSafetyMinutes":-0.15,"sunriseSafetyMinutes":-0.09\#
,"dhuhrSafetyMinutes":-0.03,"asrSafetyMinutes":-0.03,"maghribSafetyMinutes":-0.07,"ishaSafetyMinutes":-0.03,"a\#
ltitudes":{"sunset":-0.019,"fajr":0.022},"latitudes":{"sunrise":31.524,"sunset":31.539,"asr":31.539,"fajr":31.\#
539,"isha":31.539}}],"atTown":true}}]},"grande-mosquee-paris":{"name":"Grande Mosqu\u00e9e de Paris","country":"FR"\#
,"versions":[{"cautious":{"ishaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-1,\#
"dhuhrSafetyMinutes":5,"asrSafetyMinutes":1,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"up","se\#
asonalRule":"moonsighting_committee","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"ishaMinut\#
es":90,"maghribMinutes":0,"fajrSafetyMinutes":0.07,"sunriseSafetyMinutes":0.09,"dhuhrSafetyMinutes":4.96,"asrS\#
afetyMinutes":-0.08,"maghribSafetyMinutes":2.91,"ishaSafetyMinutes":-0.09,"rounding":"nearest","seasonalRule":\#
"moonsighting_committee","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"equation":"noon"},"sunset":{"equation":\#
"noon"},"dhuhr":{},"asr":{"utc":24,"equation":"noon"},"fajr":{"equation":"noon"},"isha":{"equation":"noon"}},"\#
asrShadow":"noon","roundings":{"sunset":"up"},"steps":[],"ruleMargins":{"fajr":0,"isha":0}}}]},"iraq":{"name":\#
"Sunni Endowment Diwan (Iraq)","country":"IQ","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribM\#
inutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":3,"maghrib\#
SafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"\#
closest":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0.0\#
1,"dhuhrSafetyMinutes":5.03,"asrSafetyMinutes":3.11,"maghribSafetyMinutes":2.25,"ishaSafetyMinutes":0.11,"roun\#
ding":"nearest","sunriseAltitude":-0.833,"year":2021,"sunAt":{"sunrise":{"formula":"brief"},"sunset":{"formula\#
":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"formula":"brief"},"isha":{"formula":\#
"brief"}},"altitudes":{"sunrise":-0.175,"sunset":-0.135,"asr":-0.02,"isha":0.015},"asrShadow":"noon","rounding\#
s":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":0,"isha":0}}}]},"isna":{"name":"Islamic Society of North\#
 America (ISNA)","country":null,"versions":[{"until":"2011-09-25","cautious":{"fajrAngle":15,"ishaAngle":15,"m\#
aghribMinutes":0,"roundings":{},"steps":[]}},{"from":"2011-09-25","until":"2017-10-27","cautious":{"fajrAngle"\#
:17.5,"ishaAngle":15,"maghribMinutes":0,"roundings":{},"steps":[]}},{"from":"2017-10-27","cautious":{"fajrAngl\#
e":15,"ishaAngle":15,"maghribMinutes":0,"roundings":{},"steps":[]}}]},"jakim":{"name":"JAKIM (Department of Is\#
lamic Development Malaysia)","country":"MY","versions":[{"until":"2020-04-24","cautious":{"fajrAngle":20,"isha\#
Angle":18,"roundings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngle":18,"rounding":"nearest","roundings"\#
:{},"steps":[],"ruleMargins":{}}},{"from":"2020-04-24","cautious":{"fajrAngle":18,"ishaAngle":18,"fajrSafetyMi\#
nutes":5,"sunriseSafetyMinutes":-4,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":5,"maghribSafetyMinutes":5,"ishaS\#
afetyMinutes":5,"rounding":"nearest","roundings":{},"steps":[],"towns":[{"lat":4.4155,"lng":101.3836,"sunriseS\#
afetyMinutes":-7,"maghribSafetyMinutes":7}]},"closest":{"fajrAngle":18,"ishaAngle":18,"fajrSafetyMinutes":1.14\#
,"sunriseSafetyMinutes":-0.44,"dhuhrSafetyMinutes":2.21,"asrSafetyMinutes":1.21,"maghribSafetyMinutes":1.28,"i\#
shaSafetyMinutes":1.23,"rounding":"nearest","sunAt":{"sunrise":{"local":6,"formula":"exact"},"sunset":{"local"\#
:18,"formula":"exact"},"dhuhr":{"local":12,"formula":"exact"},"asr":{"local":13,"formula":"exact"},"fajr":{"lo\#
cal":5,"formula":"exact"},"isha":{"local":18,"formula":"exact"}},"roundings":{},"steps":[],"ruleMargins":{"faj\#
r":4,"isha":4},"towns":[{"lat":1.4655,"lng":103.7578,"fajrSafetyMinutes":1.45,"sunriseSafetyMinutes":0.29,"dhu\#
hrSafetyMinutes":2.47,"asrSafetyMinutes":1.38,"maghribSafetyMinutes":1.43,"ishaSafetyMinutes":1.04,"altitudes"\#
:{"sunrise":0.029,"sunset":0.013,"fajr":-0.011,"isha":-0.08},"latitudes":{"sunrise":1.715,"sunset":1.715,"asr"\#
:1.715,"fajr":1.715,"isha":1.708},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8,8]},{"lat":5.9\#
749,"lng":116.0724,"fajrSafetyMinutes":-0.85,"sunriseSafetyMinutes":-1.89,"dhuhrSafetyMinutes":2.14,"asrSafety\#
Minutes":0.87,"maghribSafetyMinutes":2.88,"ishaSafetyMinutes":2.61,"altitudes":{"sunrise":0.466,"sunset":0.432\#
,"asr":-0.045,"fajr":0.453,"isha":0.366},"latitudes":{"sunrise":5.749,"sunset":5.749,"asr":5.742,"fajr":5.764,\#
"isha":5.764},"asrHours":[7,4,4]},{"lat":1.55,"lng":110.33333,"fajrSafetyMinutes":0.89,"sunriseSafetyMinutes":\#
-0.03,"dhuhrSafetyMinutes":3.83,"asrSafetyMinutes":2.92,"maghribSafetyMinutes":4.53,"ishaSafetyMinutes":4.17,"\#
altitudes":{"sunrise":0.434,"sunset":0.424,"asr":0.038,"fajr":0.446,"isha":0.337},"latitudes":{"sunrise":1.824\#
,"sunset":1.824,"asr":1.806,"fajr":1.839,"isha":1.843}},{"lat":2.03046,"lng":103.31689,"fajrSafetyMinutes":0.9\#
8,"sunriseSafetyMinutes":-0.17,"dhuhrSafetyMinutes":2.05,"asrSafetyMinutes":0.95,"maghribSafetyMinutes":1,"ish\#
aSafetyMinutes":0.79,"altitudes":{"sunrise":0.034,"sunset":0.013,"fajr":-0.003,"isha":-0.038},"latitudes":{"su\#
nrise":1.649,"sunset":1.649,"asr":1.649,"fajr":1.649,"isha":1.642},"noonWave":{"minutes":0.28,"from":0,"to":18\#
0},"asrHours":[0,8,8]},{"lat":2.0442,"lng":102.5689,"fajrSafetyMinutes":0.72,"sunriseSafetyMinutes":-0.32,"dhu\#
hrSafetyMinutes":1.72,"asrSafetyMinutes":0.51,"maghribSafetyMinutes":0.68,"ishaSafetyMinutes":0.44,"altitudes"\#
:{"sunrise":-0.007,"sunset":0.013,"asr":-0.026,"fajr":-0.018,"isha":-0.042},"latitudes":{"sunrise":2.263,"suns\#
et":2.263,"asr":2.263,"fajr":2.263,"isha":2.263},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8\#
,8]},{"lat":6.12104,"lng":100.36014,"fajrSafetyMinutes":-1.83,"sunriseSafetyMinutes":-3.04,"dhuhrSafetyMinutes\#
":2.27,"asrSafetyMinutes":1.07,"maghribSafetyMinutes":1.59,"noonWave":{"minutes":-0.3,"from":180,"to":272,"all\#
":true},"altitudes":{"sunrise":0.303,"sunset":0.087,"asr":-0.03,"fajr":0.725,"isha":0.007},"latitudes":{"sunri\#
se":6.261,"sunset":6.21,"asr":6.21,"fajr":6.34,"isha":6.225},"asrHours":[0,0,8]},{"lat":5.83333,"lng":100.75,"\#
fajrSafetyMinutes":-1.33,"sunriseSafetyMinutes":-3.46,"dhuhrSafetyMinutes":2.83,"asrSafetyMinutes":1.34,"maghr\#
ibSafetyMinutes":2.2,"ishaSafetyMinutes":2.13,"noonWave":{"minutes":-0.3,"from":180,"to":272,"all":true},"alti\#
tudes":{"sunrise":0.299,"sunset":0.098,"asr":-0.1,"fajr":0.74,"isha":0.086},"latitudes":{"sunrise":6.262,"suns\#
et":6.207,"asr":6.207,"fajr":6.337,"isha":6.23},"asrHours":[0,0,8]},{"lat":6.12361,"lng":102.24333,"fajrSafety\#
Minutes":-0.13,"sunriseSafetyMinutes":-1.09,"dhuhrSafetyMinutes":2.6,"asrSafetyMinutes":1.62,"maghribSafetyMin\#
utes":3.64,"ishaSafetyMinutes":-2.02,"altitudes":{"sunrise":0.389,"sunset":0.498,"asr":0.02,"fajr":0.397,"isha\#
":0.062},"latitudes":{"sunrise":6.035,"sunset":6.035,"asr":6.017,"fajr":6.05,"isha":5.69},"second":{"isha":{"l\#
atitude":6.37,"minutes":-0.03,"keep":"earlier"}}},{"lat":4.88441,"lng":101.96857,"fajrSafetyMinutes":0.26,"sun\#
riseSafetyMinutes":-0.25,"dhuhrSafetyMinutes":3.44,"asrSafetyMinutes":2.38,"maghribSafetyMinutes":4.11,"ishaSa\#
fetyMinutes":-1.22,"altitudes":{"sunrise":0.389,"sunset":0.417,"fajr":0.506,"isha":0.062},"latitudes":{"sunris\#
e":4.965,"sunset":4.969,"asr":4.965,"fajr":4.976,"isha":4.66},"second":{"isha":{"latitude":5.27,"minutes":0,"k\#
eep":"earlier"}}},{"lat":2.196,"lng":102.2405,"fajrSafetyMinutes":-0.1,"sunriseSafetyMinutes":-1.18,"dhuhrSafe\#
tyMinutes":2.64,"asrSafetyMinutes":1.73,"maghribSafetyMinutes":3.21,"ishaSafetyMinutes":3.5,"altitudes":{"sunr\#
ise":0.419,"sunset":0.394,"asr":0.038,"fajr":0.397,"isha":0.462},"latitudes":{"sunrise":2.404,"sunset":2.404,"\#
asr":2.404,"fajr":2.404,"isha":2.404}},{"lat":2.7083,"lng":102.5047,"fajrSafetyMinutes":0.19,"sunriseSafetyMin\#
utes":0.48,"dhuhrSafetyMinutes":2.76,"asrSafetyMinutes":1.69,"maghribSafetyMinutes":-1.42,"ishaSafetyMinutes":\#
1.88,"altitudes":{"sunrise":-0.44,"sunset":-0.797,"fajr":0.397,"isha":0.062},"latitudes":{"sunrise":2.745,"sun\#
set":2.686,"asr":2.47,"fajr":2.62,"isha":2.43},"asrHours":[18,29,29],"second":{"asr":{"latitude":2.91,"minutes\#
":-0.06,"keep":"later"},"fajr":{"latitude":3.42,"minutes":-1,"keep":"later"},"isha":{"latitude":3.02,"minutes"\#
:-0.06,"keep":"later"}}},{"lat":2.5897,"lng":102.0913,"fajrSafetyMinutes":-2,"sunriseSafetyMinutes":0.02,"dhuh\#
rSafetyMinutes":2.23,"asrSafetyMinutes":1.69,"maghribSafetyMinutes":-2.04,"ishaSafetyMinutes":-2.03,"altitudes\#
":{"sunrise":-0.429,"sunset":-0.797,"asr":0.111,"fajr":0.797,"isha":-0.797},"latitudes":{"sunrise":2.786,"suns\#
et":2.916,"asr":2.92,"fajr":2.894,"isha":2.905},"asrHours":[18,29,29]},{"lat":2.7297,"lng":101.9381,"fajrSafet\#
yMinutes":-0.01,"sunriseSafetyMinutes":1.81,"dhuhrSafetyMinutes":2.5,"asrSafetyMinutes":1.43,"maghribSafetyMin\#
utes":0.07,"ishaSafetyMinutes":-0.36,"altitudes":{"sunrise":-0.71,"sunset":-0.338,"fajr":0.36,"isha":-0.442},"\#
latitudes":{"sunrise":2.679,"sunset":2.664,"asr":2.664,"fajr":2.664,"isha":2.664},"asrHours":[18,29,29]},{"lat\#
":2.8147,"lng":104.1592,"fajrSafetyMinutes":0.56,"sunriseSafetyMinutes":-0.62,"dhuhrSafetyMinutes":1.61,"asrSa\#
fetyMinutes":0.52,"maghribSafetyMinutes":0.57,"ishaSafetyMinutes":0.28,"altitudes":{"sunrise":0.038,"sunset":0\#
.013,"fajr":-0.007,"isha":-0.056},"latitudes":{"sunrise":2.804,"sunset":2.8,"asr":2.804,"fajr":2.804,"isha":2.\#
793},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8,8]},{"lat":3.8077,"lng":103.326,"fajrSafety\#
Minutes":2.51,"sunriseSafetyMinutes":1.47,"dhuhrSafetyMinutes":3.75,"asrSafetyMinutes":2.65,"maghribSafetyMinu\#
tes":2.7,"ishaSafetyMinutes":2.33,"altitudes":{"sunrise":0.049,"sunset":0.013,"fajr":0.038,"isha":-0.076},"lat\#
itudes":{"sunrise":3.088,"sunset":3.08,"asr":3.08,"fajr":3.08,"isha":3.08},"noonWave":{"minutes":0.28,"from":0\#
,"to":180},"asrHours":[0,8,8]},{"lat":3.586,"lng":102.773,"fajrSafetyMinutes":3.07,"sunriseSafetyMinutes":2.01\#
,"dhuhrSafetyMinutes":4.22,"asrSafetyMinutes":2.98,"maghribSafetyMinutes":3.16,"ishaSafetyMinutes":2.87,"altit\#
udes":{"sunrise":0.03,"sunset":0.013,"asr":-0.03,"fajr":0.012,"isha":-0.056},"latitudes":{"sunrise":3.467,"sun\#
set":3.467,"asr":3.467,"fajr":3.467,"isha":3.46},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8\#
,8]},{"lat":3.52229,"lng":101.90866,"fajrSafetyMinutes":1.4,"sunriseSafetyMinutes":0.04,"dhuhrSafetyMinutes":2\#
.28,"asrSafetyMinutes":1.18,"maghribSafetyMinutes":1.24,"ishaSafetyMinutes":0.93,"altitudes":{"sunrise":0.04,"\#
sunset":0.013,"fajr":-0.048,"isha":-0.061},"latitudes":{"sunrise":3.981,"sunset":3.981,"asr":3.977,"fajr":3.97\#
7,"isha":3.977},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8,8]},{"lat":4.4155,"lng":101.3836\#
,"fajrSafetyMinutes":0.49,"sunriseSafetyMinutes":-7.56,"dhuhrSafetyMinutes":1.51,"asrSafetyMinutes":0.42,"magh\#
ribSafetyMinutes":5.94,"ishaSafetyMinutes":0.04,"altitudes":{"sunrise":0.389,"sunset":0.013,"fajr":-0.014,"ish\#
a":-0.089},"latitudes":{"sunrise":4.09,"sunset":4.18,"asr":4.494,"fajr":4.501,"isha":4.494},"second":{"sunrise\#
":{"latitude":4.93,"minutes":0,"keep":"earlier"},"sunset":{"latitude":4.82,"minutes":0,"keep":"later"}},"noonW\#
ave":{"minutes":0.28,"from":0,"to":180},"asrHours":[0,8,8]},{"lat":2.81667,"lng":103.48333,"fajrSafetyMinutes"\#
:1.6,"sunriseSafetyMinutes":0.33,"dhuhrSafetyMinutes":2.61,"asrSafetyMinutes":1.52,"maghribSafetyMinutes":1.57\#
,"ishaSafetyMinutes":1.2,"altitudes":{"sunrise":0.049,"sunset":0.013,"fajr":-0.018,"isha":-0.072},"latitudes":\#
{"sunrise":2.891,"sunset":2.891,"asr":2.891,"fajr":2.891,"isha":2.884},"noonWave":{"minutes":0.28,"from":0,"to\#
":180},"asrHours":[0,8,8]},{"lat":5.37278,"lng":100.27972,"fajrSafetyMinutes":-0.57,"sunriseSafetyMinutes":1.4\#
2,"dhuhrSafetyMinutes":1.97,"asrSafetyMinutes":0.94,"maghribSafetyMinutes":-0.48,"ishaSafetyMinutes":-0.76,"al\#
titudes":{"sunrise":-0.755,"sunset":-0.349,"fajr":0.375,"isha":-0.416},"latitudes":{"sunrise":5.321,"sunset":5\#
.359,"asr":5.396,"fajr":5.377,"isha":5.366},"asrHours":[18,29,29]},{"lat":3.681,"lng":101.5198,"fajrSafetyMinu\#
tes":1.35,"sunriseSafetyMinutes":0.69,"dhuhrSafetyMinutes":3.34,"asrSafetyMinutes":1.72,"maghribSafetyMinutes"\#
:1.84,"ishaSafetyMinutes":1.51,"altitudes":{"sunrise":-0.406,"sunset":-0.106,"asr":-0.13,"fajr":0.231,"isha":-\#
0.183},"latitudes":{"sunrise":3.852,"sunset":4.211,"asr":4.226,"fajr":4.211,"isha":4.211},"asrHours":[18,29,29\#
]},{"lat":4.5841,"lng":101.0829,"fajrSafetyMinutes":1.73,"sunriseSafetyMinutes":0.89,"dhuhrSafetyMinutes":3.04\#
,"asrSafetyMinutes":1.27,"maghribSafetyMinutes":1.77,"ishaSafetyMinutes":1.24,"altitudes":{"sunrise":-0.699,"s\#
unset":-0.049,"asr":-0.163,"fajr":0.061,"isha":-0.176},"latitudes":{"sunrise":4.764,"sunset":4.517,"asr":4.524\#
,"fajr":4.524,"isha":4.524},"asrHours":[18,29,29]},{"lat":5.41667,"lng":101.13333,"fajrSafetyMinutes":-0.05,"s\#
unriseSafetyMinutes":-0.69,"dhuhrSafetyMinutes":2.6,"asrSafetyMinutes":1.63,"maghribSafetyMinutes":-1.54,"isha\#
SafetyMinutes":1.72,"altitudes":{"sunrise":-0.264,"sunset":-0.797,"fajr":0.397,"isha":0.062},"latitudes":{"sun\#
rise":5.039,"sunset":5.213,"asr":5.12,"fajr":5.06,"isha":4.92},"asrHours":[18,29,24],"second":{"asr":{"latitud\#
e":6.05,"minutes":-0.97,"keep":"later"},"fajr":{"latitude":5.5,"minutes":0,"keep":"later"},"isha":{"latitude":\#
5.63,"minutes":0,"keep":"later"}}},{"lat":4.02219,"lng":101.02083,"fajrSafetyMinutes":1.7,"sunriseSafetyMinute\#
s":-0.22,"dhuhrSafetyMinutes":3.51,"asrSafetyMinutes":2.09,"maghribSafetyMinutes":2,"ishaSafetyMinutes":1.01,"\#
altitudes":{"sunrise":-0.329,"sunset":-0.106,"asr":-0.085,"fajr":0.185,"isha":-0.35},"latitudes":{"sunrise":3.\#
76,"sunset":4.2,"asr":4.2,"fajr":4.23,"isha":4.245},"asrHours":[18,29,29]},{"lat":4.85,"lng":100.73333,"fajrSa\#
fetyMinutes":1.77,"sunriseSafetyMinutes":-0.75,"dhuhrSafetyMinutes":3.01,"asrSafetyMinutes":1.14,"maghribSafet\#
yMinutes":1.99,"ishaSafetyMinutes":1.66,"altitudes":{"sunrise":-0.151,"sunset":0.013,"asr":-0.182,"fajr":0.041\#
,"isha":-0.064},"latitudes":{"sunrise":5.206,"sunset":5.076,"asr":5.095,"fajr":5.087,"isha":5.076},"asrHours":\#
[18,29,29]},{"lat":5.8402,"lng":118.1179,"fajrSafetyMinutes":-0.17,"sunriseSafetyMinutes":-0.99,"dhuhrSafetyMi\#
nutes":2.84,"asrSafetyMinutes":1.67,"maghribSafetyMinutes":3.78,"ishaSafetyMinutes":3.31,"altitudes":{"sunrise\#
":0.419,"sunset":0.479,"asr":-0.022,"fajr":0.461,"isha":0.366},"latitudes":{"sunrise":5.525,"sunset":5.514,"as\#
r":5.514,"fajr":5.54,"isha":5.525},"asrHours":[7,7,4]},{"lat":5.8956,"lng":117.5557,"fajrSafetyMinutes":1.8,"s\#
unriseSafetyMinutes":0.83,"dhuhrSafetyMinutes":4.53,"asrSafetyMinutes":3.46,"maghribSafetyMinutes":5.47,"ishaS\#
afetyMinutes":5.37,"altitudes":{"sunrise":0.389,"sunset":0.479,"fajr":0.397,"isha":0.454},"latitudes":{"sunris\#
e":5.236,"sunset":5.236,"asr":5.221,"fajr":5.262,"isha":5.247},"asrHours":[7,7,4]},{"lat":5.02298,"lng":118.32\#
897,"fajrSafetyMinutes":-1.07,"sunriseSafetyMinutes":-2.02,"dhuhrSafetyMinutes":1.69,"asrSafetyMinutes":0.72,"\#
maghribSafetyMinutes":2.68,"ishaSafetyMinutes":2.68,"altitudes":{"sunrise":0.389,"sunset":0.491,"asr":0.023,"f\#
ajr":0.397,"isha":0.49},"latitudes":{"sunrise":5.035,"sunset":5.027,"asr":5.05,"fajr":5.027,"isha":5.053}},{"l\#
at":4.24482,"lng":117.89115,"fajrSafetyMinutes":0.13,"sunriseSafetyMinutes":-0.69,"dhuhrSafetyMinutes":3.13,"a\#
srSafetyMinutes":1.99,"maghribSafetyMinutes":3.96,"ishaSafetyMinutes":3.63,"altitudes":{"sunrise":0.419,"sunse\#
t":0.455,"asr":-0.015,"fajr":0.461,"isha":0.373},"latitudes":{"sunrise":4.438,"sunset":4.438,"asr":4.416,"fajr\#
":4.453,"isha":4.446},"asrHours":[7,7,4]},{"lat":6.88732,"lng":116.82364,"fajrSafetyMinutes":-1.64,"sunriseSaf\#
etyMinutes":-2.35,"dhuhrSafetyMinutes":1.54,"asrSafetyMinutes":0.29,"maghribSafetyMinutes":2.45,"ishaSafetyMin\#
utes":1.87,"altitudes":{"sunrise":0.433,"sunset":0.469,"asr":-0.041,"fajr":0.502,"isha":0.33},"latitudes":{"su\#
nrise":6.902,"sunset":6.902,"asr":6.895,"fajr":6.928,"isha":6.917},"asrHours":[7,7,4]},{"lat":5.3378,"lng":116\#
.1602,"fajrSafetyMinutes":-1.67,"sunriseSafetyMinutes":-2.53,"dhuhrSafetyMinutes":1.57,"asrSafetyMinutes":0.5,\#
"maghribSafetyMinutes":2.4,"ishaSafetyMinutes":2.07,"altitudes":{"sunrise":0.483,"sunset":0.454,"fajr":0.516,"\#
isha":0.37},"latitudes":{"sunrise":5.324,"sunset":5.324,"asr":5.305,"isha":5.331},"asrHours":[7,7,4]},{"lat":5\#
.07903,"lng":115.54964,"fajrSafetyMinutes":-1.55,"sunriseSafetyMinutes":-2.48,"dhuhrSafetyMinutes":1.57,"asrSa\#
fetyMinutes":0.41,"maghribSafetyMinutes":2.33,"ishaSafetyMinutes":2.34,"altitudes":{"sunrise":0.47,"sunset":0.\#
436,"asr":-0.022,"fajr":0.487,"isha":0.44},"latitudes":{"sunrise":5.105,"sunset":5.105,"asr":5.098,"fajr":5.12\#
3,"isha":5.116},"asrHours":[7,7,4]},{"lat":4.75477,"lng":115.01011,"fajrSafetyMinutes":-0.8,"sunriseSafetyMinu\#
tes":-1.41,"dhuhrSafetyMinutes":2.28,"asrSafetyMinutes":1.44,"maghribSafetyMinutes":2.74,"ishaSafetyMinutes":2\#
.51,"altitudes":{"sunrise":0.389,"sunset":0.368,"asr":0.055,"fajr":0.471,"isha":0.317},"latitudes":{"sunrise":\#
4.785,"sunset":4.796,"asr":4.781,"fajr":4.826,"isha":4.796}},{"lat":4.39928,"lng":113.99163,"fajrSafetyMinutes\#
":-0.08,"sunriseSafetyMinutes":-1.44,"dhuhrSafetyMinutes":2.66,"asrSafetyMinutes":1.59,"maghribSafetyMinutes":\#
3.53,"ishaSafetyMinutes":3.07,"altitudes":{"sunrise":0.489,"sunset":0.461,"fajr":0.397,"isha":0.351},"latitude\#
s":{"sunrise":3.895,"sunset":3.895,"asr":3.895,"fajr":3.895,"isha":3.906}},{"lat":3.16667,"lng":113.03333,"faj\#
rSafetyMinutes":-0.76,"sunriseSafetyMinutes":-1.6,"dhuhrSafetyMinutes":2.22,"asrSafetyMinutes":1.16,"maghribSa\#
fetyMinutes":3,"ishaSafetyMinutes":2.86,"altitudes":{"sunrise":0.426,"sunset":0.438,"fajr":0.46,"isha":0.405},\#
"latitudes":{"sunrise":2.897,"sunset":2.897,"asr":2.897,"fajr":2.912,"isha":2.92}},{"lat":2.3,"lng":111.81667,\#
"fajrSafetyMinutes":-0.95,"sunriseSafetyMinutes":-2.11,"dhuhrSafetyMinutes":2.03,"asrSafetyMinutes":1.14,"magh\#
ribSafetyMinutes":2.82,"ishaSafetyMinutes":2.7,"altitudes":{"sunrise":0.497,"sunset":0.446,"asr":0.042,"fajr":\#
0.461,"isha":0.415},"latitudes":{"sunrise":2.841,"sunset":2.841,"asr":2.826,"fajr":2.856,"isha":2.856}},{"lat"\#
:2.11667,"lng":111.51667,"fajrSafetyMinutes":-0.43,"sunriseSafetyMinutes":-1.34,"dhuhrSafetyMinutes":2.76,"asr\#
SafetyMinutes":1.69,"maghribSafetyMinutes":3.46,"ishaSafetyMinutes":3.37,"altitudes":{"sunrise":0.489,"sunset"\#
:0.424,"fajr":0.509,"isha":0.4},"latitudes":{"sunrise":2.247,"sunset":2.247,"asr":2.24,"fajr":2.251,"isha":2.2\#
54}},{"lat":1.24722,"lng":111.45278,"fajrSafetyMinutes":-0.42,"sunriseSafetyMinutes":-1.2,"dhuhrSafetyMinutes"\#
:2.9,"asrSafetyMinutes":2.14,"maghribSafetyMinutes":3.95,"ishaSafetyMinutes":3.64,"altitudes":{"sunrise":0.489\#
,"sunset":0.506,"asr":0.07,"fajr":0.538,"isha":0.426},"latitudes":{"sunrise":1.796,"sunset":1.796,"asr":1.789,\#
"fajr":1.811,"isha":1.811}},{"lat":1.16667,"lng":110.56667,"fajrSafetyMinutes":-1.15,"sunriseSafetyMinutes":-2\#
.17,"dhuhrSafetyMinutes":1.89,"asrSafetyMinutes":0.82,"maghribSafetyMinutes":2.6,"ishaSafetyMinutes":2.37,"alt\#
itudes":{"sunrise":0.482,"sunset":0.424,"fajr":0.471,"isha":0.367},"latitudes":{"sunrise":1.478,"sunset":1.478\#
,"asr":1.478,"fajr":1.493,"isha":1.493}},{"lat":5.3302,"lng":103.1408,"fajrSafetyMinutes":-0.47,"sunriseSafety\#
Minutes":-1.6,"dhuhrSafetyMinutes":2.26,"asrSafetyMinutes":1.18,"maghribSafetyMinutes":2.93,"ishaSafetyMinutes\#
":2.88,"altitudes":{"sunrise":0.426,"sunset":0.413,"fajr":0.397,"isha":0.4},"latitudes":{"sunrise":5.271,"suns\#
et":5.267,"asr":5.249,"fajr":5.282,"isha":5.282}},{"lat":5.7336,"lng":102.4897,"fajrSafetyMinutes":-1.21,"sunr\#
iseSafetyMinutes":-2.18,"dhuhrSafetyMinutes":1.86,"asrSafetyMinutes":0.79,"maghribSafetyMinutes":2.44,"ishaSaf\#
etyMinutes":2.25,"altitudes":{"sunrise":0.47,"sunset":0.394,"fajr":0.476,"isha":0.347},"latitudes":{"sunrise":\#
5.441,"sunset":5.441,"asr":5.411,"fajr":5.456,"isha":5.445},"asrHours":[8,8,5]},{"lat":5.0829,"lng":103.0857,"\#
fajrSafetyMinutes":0.85,"sunriseSafetyMinutes":-0.23,"dhuhrSafetyMinutes":3.78,"asrSafetyMinutes":2.71,"maghri\#
bSafetyMinutes":4.53,"ishaSafetyMinutes":4.44,"altitudes":{"sunrise":0.463,"sunset":0.436,"fajr":0.442,"isha":\#
0.411},"latitudes":{"sunrise":5.021,"sunset":5.021,"asr":4.999,"fajr":5.04,"isha":5.032},"asrHours":[8,8,5]},{\#
"lat":4.25,"lng":103.41667,"fajrSafetyMinutes":0.91,"sunriseSafetyMinutes":-0.25,"dhuhrSafetyMinutes":3.76,"as\#
rSafetyMinutes":2.95,"maghribSafetyMinutes":4.5,"ishaSafetyMinutes":4.34,"altitudes":{"sunrise":0.466,"sunset"\#
:0.432,"asr":0.06,"fajr":0.427,"isha":0.392},"latitudes":{"sunrise":4.524,"sunset":4.517,"asr":4.509,"fajr":4.\#
539,"isha":4.524}},{"lat":6.4414,"lng":100.19862,"fajrSafetyMinutes":0.08,"sunriseSafetyMinutes":-3.07,"dhuhrS\#
afetyMinutes":1.9,"asrSafetyMinutes":0.89,"maghribSafetyMinutes":2.5,"ishaSafetyMinutes":1.89,"altitudes":{"su\#
nrise":0.457,"sunset":0.398,"fajr":0.182,"isha":0.248},"latitudes":{"sunrise":6.471},"asrHours":[5,8,5]},{"lat\#
":3.1412,"lng":101.68653,"fajrSafetyMinutes":-0.06,"sunriseSafetyMinutes":0.38,"dhuhrSafetyMinutes":2.58,"asrS\#
afetyMinutes":1.51,"maghribSafetyMinutes":0.95,"ishaSafetyMinutes":0.25,"altitudes":{"sunrise":-0.295,"sunset"\#
:-0.139,"fajr":0.149,"isha":-0.304},"latitudes":{"sunrise":3.116,"sunset":3.164,"asr":3.164,"fajr":3.164,"isha\#
":3.157},"asrHours":[5,8,8]},{"lat":3.15,"lng":101.53333,"fajrSafetyMinutes":-1.28,"sunriseSafetyMinutes":-3.6\#
4,"dhuhrSafetyMinutes":2.37,"asrSafetyMinutes":1.31,"maghribSafetyMinutes":0.52,"ishaSafetyMinutes":0,"altitud\#
es":{"sunrise":0.389,"sunset":-0.198,"fajr":0.397,"isha":-0.319},"latitudes":{"sunrise":3.33,"sunset":3.735,"a\#
sr":3.72,"fajr":3.724,"isha":3.72},"second":{"sunrise":{"latitude":3.89,"minutes":0,"keep":"later"}},"asrHours\#
":[5,8,5]},{"lat":3.31667,"lng":101.4,"fajrSafetyMinutes":-1.29,"sunriseSafetyMinutes":-4.31,"dhuhrSafetyMinut\#
es":1.42,"asrSafetyMinutes":0.16,"maghribSafetyMinutes":-0.62,"ishaSafetyMinutes":-0.56,"altitudes":{"sunrise"\#
:0.389,"sunset":-0.236,"asr":-0.052,"fajr":0.168,"isha":-0.219},"latitudes":{"sunrise":3,"sunset":3.325,"asr":\#
3.325,"fajr":3.336,"isha":3.325},"second":{"sunrise":{"latitude":3.72,"minutes":0,"keep":"later"}}},{"lat":3.1\#
3333,"lng":101.38333,"fajrSafetyMinutes":-1.28,"sunriseSafetyMinutes":-3.9,"dhuhrSafetyMinutes":1.36,"asrSafet\#
yMinutes":0.5,"maghribSafetyMinutes":-0.13,"ishaSafetyMinutes":-1,"altitudes":{"sunrise":0.389,"sunset":-0.109\#
,"asr":0.045,"fajr":0.152,"isha":-0.312},"latitudes":{"sunrise":2.74,"sunset":3.163,"asr":3.163,"fajr":3.163,"\#
isha":3.156},"second":{"sunrise":{"latitude":3.45,"minutes":0,"keep":"later"}},"asrHours":[5,8,8]},{"lat":5.28\#
028,"lng":115.2475,"fajrSafetyMinutes":-0.94,"sunriseSafetyMinutes":-2.51,"dhuhrSafetyMinutes":2,"asrSafetyMin\#
utes":0.94,"maghribSafetyMinutes":2.68,"ishaSafetyMinutes":2.86,"altitudes":{"sunrise":0.389,"sunset":0.416,"f\#
ajr":0.446,"isha":0.455},"latitudes":{"sunrise":5.31,"sunset":5.261,"asr":5.254}},{"lat":5.58822,"lng":100.370\#
85,"fajrSafetyMinutes":-1.83,"sunriseSafetyMinutes":-3.04,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":1.07,"m\#
aghribSafetyMinutes":1.59,"noonWave":{"minutes":-0.3,"from":180,"to":272,"all":true},"altitudes":{"sunrise":0.\#
303,"sunset":0.087,"asr":-0.03,"fajr":0.725,"isha":0.007},"latitudes":{"sunrise":6.261,"sunset":6.21,"asr":6.2\#
1,"fajr":6.34,"isha":6.225},"asrHours":[0,0,8],"monthly":{"lat":6.12104,"lng":100.36014,"latitudes":{"fajr":5.\#
48,"sunrise":5.81,"asr":5.41,"sunset":5.51,"isha":5.56},"minutes":{"fajr":-0.3,"sunrise":-0.34,"dhuhr":-1,"asr\#
":-0.22,"maghrib":-0.4,"isha":-0.34}}},{"lat":5.6,"lng":100.65,"fajrSafetyMinutes":-1.83,"sunriseSafetyMinutes\#
":-3.04,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":1.07,"maghribSafetyMinutes":1.59,"noonWave":{"minutes":-0\#
.3,"from":180,"to":272,"all":true},"altitudes":{"sunrise":0.303,"sunset":0.087,"asr":-0.03,"fajr":0.725,"isha"\#
:0.007},"latitudes":{"sunrise":6.261,"sunset":6.21,"asr":6.21,"fajr":6.34,"isha":6.225},"asrHours":[0,0,8],"mo\#
nthly":{"lat":6.12104,"lng":100.36014,"latitudes":{"fajr":5.35,"sunrise":5.9,"asr":5.37,"sunset":5.44,"isha":5\#
.47},"minutes":{"fajr":-1.46,"sunrise":-1.82,"dhuhr":-2,"asr":-1.48,"maghrib":-1.52,"isha":-1.48}}},{"lat":5.3\#
6499,"lng":100.56177,"fajrSafetyMinutes":-1.83,"sunriseSafetyMinutes":-3.04,"dhuhrSafetyMinutes":2.27,"asrSafe\#
tyMinutes":1.07,"maghribSafetyMinutes":1.59,"noonWave":{"minutes":-0.3,"from":180,"to":272,"all":true},"altitu\#
des":{"sunrise":0.303,"sunset":0.087,"asr":-0.03,"fajr":0.725,"isha":0.007},"latitudes":{"sunrise":6.261,"suns\#
et":6.21,"asr":6.21,"fajr":6.34,"isha":6.225},"asrHours":[0,0,8],"monthly":{"lat":6.12104,"lng":100.36014,"lat\#
itudes":{"fajr":5.15,"sunrise":5.24,"asr":5.08,"sunset":5.12,"isha":5.17},"minutes":{"fajr":-0.9,"sunrise":-0.\#
9,"dhuhr":-1,"asr":-0.84,"maghrib":-0.84,"isha":-0.74}}},{"lat":6.32649,"lng":99.8432,"fajrSafetyMinutes":-1.8\#
3,"sunriseSafetyMinutes":-3.04,"dhuhrSafetyMinutes":2.27,"asrSafetyMinutes":1.07,"maghribSafetyMinutes":1.59,"\#
noonWave":{"minutes":-0.3,"from":180,"to":272,"all":true},"altitudes":{"sunrise":0.303,"sunset":0.087,"asr":-0\#
.03,"fajr":0.725,"isha":0.007},"latitudes":{"sunrise":6.261,"sunset":6.21,"asr":6.21,"fajr":6.34,"isha":6.225}\#
,"asrHours":[0,0,8],"monthly":{"lat":6.12104,"lng":100.36014,"latitudes":{"fajr":6.36,"sunrise":6.12,"asr":6.5\#
2,"sunset":6.37,"isha":6.37},"minutes":{"fajr":2.28,"sunrise":3,"dhuhr":2,"asr":2.24,"maghrib":2.26,"isha":2.2\#
}}}],"atTown":true}}]},"jordan":{"name":"Ministry of Awqaf, Islamic Affairs and Holy Places (Jordan)","country\#
":"JO","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"sunriseSafetyMinutes":-2,"asrSafetyMinutes":1,"\#
maghribSafetyMinutes":2,"ishaSafetyMinutes":1,"rounding":"safe","elevationCorrection":true,"roundings":{},"ste\#
ps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"sunriseSafetyMinutes":-1.61,"asrSafetyMinutes":1.02,"maghrib\#
SafetyMinutes":1.77,"ishaSafetyMinutes":-0.6,"rounding":"nearest","elevationCorrection":true,"sunAt":{"sunrise\#
":{"formula":"brief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr\#
":{"formula":"brief"},"isha":{"formula":"brief"}},"dhuhrSafetyMinutes":0.4,"altitudes":{"asr":0.08,"fajr":-0.1\#
55,"isha":-0.205},"asrShadow":"noon","fajrSafetyMinutes":0.41,"roundings":{"sunset":"safe"},"steps":[],"ruleMa\#
rgins":{"isha":1},"towns":[{"lat":31.95,"lng":35.93,"sunriseSafetyMinutes":-0.28,"asrSafetyMinutes":0.31,"magh\#
ribSafetyMinutes":0.01,"ishaSafetyMinutes":0.39,"altitudes":{"sunrise":-0.281,"sunset":-0.36,"asr":-0.041},"fa\#
jrSafetyMinutes":-0.28,"latitudes":{"sunrise":32.02,"sunset":32.013,"asr":32.02,"fajr":32.02,"isha":32.02}}],"\#
atTown":true}}]},"karachi":{"name":"University of Islamic Sciences, Karachi","country":null,"versions":[{"caut\#
ious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"roundings":{},"steps":[]}}]},"kazakhstan":{"name":"Sp\#
iritual Administration of Muslims of Kazakhstan","country":"KZ","highLatitude":"angle-based","versions":[{"cau\#
tious":{"fajrAngle":15,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-5,"dhuh\#
rSafetyMinutes":5,"asrSafetyMinutes":5,"maghribSafetyMinutes":5,"ishaSafetyMinutes":0,"rounding":"safe","sunri\#
seAltitude":-0.833,"roundings":{},"steps":[{"kind":"angle_based","prayers":"both"}]},"closest":{"fajrAngle":15\#
,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":-3,"dhuhrSafetyMinutes":3,"asr\#
SafetyMinutes":3,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,\#
"north":{"latitude":48,"minutes":2},"sunAt":{"sunrise":{"local":6,"formula":"brief"},"sunset":{"local":18,"for\#
mula":"brief"},"dhuhr":{"local":12,"formula":"brief"},"asr":{"local":13,"formula":"brief"},"fajr":{"local":5,"\#
formula":"brief"},"isha":{"local":18,"formula":"brief"}},"roundings":{"sunset":"safe"},"steps":[{"kind":"angle\#
_based","prayers":"both"}],"ruleMargins":{"fajr":0,"isha":0}}}]},"kemenag":{"name":"Kementerian Agama Republik\#
 Indonesia","country":"ID","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"maghribMinutes":0,"fajrSafe\#
tyMinutes":3,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":4,"asrSafetyMinutes":3,"maghribSafetyMinutes":2,"i\#
shaSafetyMinutes":3,"rounding":"safe","sunriseAltitude":-1,"roundings":{},"steps":[]},"closest":{"fajrAngle":2\#
0,"ishaAngle":18,"maghribMinutes":0,"fajrSafetyMinutes":2.54,"sunriseSafetyMinutes":-2.46,"dhuhrSafetyMinutes"\#
:3.45,"asrSafetyMinutes":2.4,"maghribSafetyMinutes":2.34,"ishaSafetyMinutes":2.37,"rounding":"nearest","sunris\#
eAltitude":-1,"sunAt":{"sunrise":{"utc":0},"sunset":{"utc":0},"dhuhr":{"utc":0},"asr":{"utc":0},"fajr":{"utc":\#
0},"isha":{"utc":0}},"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":3,"isha":3}}}]},"kuwait":{\#
"name":"Ministry of Awqaf and Islamic Affairs (Kuwait)","country":"KW","versions":[{"cautious":{"fajrAngle":18\#
,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"maghribSafetyMinutes":1,\#
"ishaSafetyMinutes":1,"rounding":"safe","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.5,\#
"maghribMinutes":0,"fajrSafetyMinutes":-1.4,"sunriseSafetyMinutes":-0.23,"maghribSafetyMinutes":-1.2,"ishaSafe\#
tyMinutes":-0.05,"rounding":"nearest","year":1949,"sunAt":{"sunrise":{"utc":0},"sunset":{"utc":0},"dhuhr":{"ut\#
c":0},"asr":{"utc":0},"fajr":{"utc":0},"isha":{"utc":0}},"altitudes":{"sunset":-0.21,"asr":-0.125,"fajr":0.27}\#
,"dhuhrSafetyMinutes":-0.11,"asrSafetyMinutes":-0.77,"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"\#
fajr":1,"isha":1}}}]},"libya-awqaf":{"name":"General Authority of Awqaf and Islamic Affairs (Libya)","country"\#
:"LY","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes":-2,"sunr\#
iseSafetyMinutes":-2,"dhuhrSafetyMinutes":4,"maghribSafetyMinutes":5,"ishaSafetyMinutes":5,"rounding":"nearest\#
","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":17.5,"maghribMinutes":0,"fajrSafetyMinutes"\#
:-5.24,"sunriseSafetyMinutes":-3.59,"dhuhrSafetyMinutes":3.17,"maghribSafetyMinutes":1.98,"ishaSafetyMinutes":\#
2.03,"rounding":"nearest","year":1954,"sunAt":{"sunrise":{"utc":22,"equation":"noon"},"sunset":{"utc":22,"equa\#
tion":"noon"},"dhuhr":{"utc":22},"asr":{"utc":22,"equation":"noon"},"fajr":{"utc":22,"equation":"noon"},"isha"\#
:{"utc":22,"equation":"noon"}},"altitudes":{"sunrise":0.525,"sunset":-0.22,"asr":-0.06,"fajr":0.515,"isha":-0.\#
28},"noonWave":{"minutes":0.28,"from":0,"to":180},"asrSafetyMinutes":-0.98,"roundings":{},"steps":[],"ruleMarg\#
ins":{"fajr":-2,"isha":5}}}]},"mjc":{"name":"Muslim Judicial Council (Cape Town)","country":"ZA","versions":[{\#
"cautious":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"d\#
huhrSafetyMinutes":0,"asrSafetyMinutes":0,"maghribSafetyMinutes":0,"ishaSafetyMinutes":0,"rounding":"nearest",\#
"sunriseAltitude":-0.833,"elevationCorrection":false,"sunPosition":"instant","roundings":{},"steps":[]},"close\#
st":{"fajrAngle":18,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":0.02,"sunriseSafetyMinutes":0,"dhuhr\#
SafetyMinutes":0.04,"asrSafetyMinutes":-0.49,"maghribSafetyMinutes":-0.04,"ishaSafetyMinutes":-0.12,"rounding"\#
:"nearest","sunriseAltitude":-0.833,"elevationCorrection":false,"sunPosition":"instant","roundings":{},"steps"\#
:[],"ruleMargins":{"fajr":0,"isha":0}}}]},"moonsighting-committee":{"name":"Moonsighting Committee Worldwide",\#
"country":null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"dhuhrSafetyMinutes":\#
5,"maghribSafetyMinutes":3,"rounding":"safe","seasonalRule":"moonsighting_committee","shafaq":"general","sunri\#
seAltitude":-0.833,"elevationCorrection":false,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle\#
":18,"maghribMinutes":0,"dhuhrSafetyMinutes":4.98,"maghribSafetyMinutes":3,"rounding":"nearest","seasonalRule"\#
:"moonsighting_committee","shafaq":"general","sunriseAltitude":-0.833,"elevationCorrection":false,"sunAt":{"su\#
nrise":{"local":6,"formula":"brief"},"sunset":{"local":18,"formula":"brief"},"dhuhr":{"local":12,"formula":"br\#
ief"},"asr":{"local":13,"formula":"brief"},"fajr":{"local":5,"formula":"brief"},"isha":{"local":18,"formula":"\#
brief"}},"sunriseSafetyMinutes":0,"asrSafetyMinutes":0,"fajrSafetyMinutes":0,"ishaSafetyMinutes":0,"roundings"\#
:{"sunset":"safe"},"steps":[],"ruleMargins":{}}}]},"morocco":{"name":"Ministry of Habous and Islamic Affairs (\#
Morocco)","country":"MA","versions":[{"cautious":{"fajrAngle":19,"ishaAngle":17,"maghribMinutes":0,"fajrSafety\#
Minutes":0,"sunriseSafetyMinutes":-2,"dhuhrSafetyMinutes":6,"asrSafetyMinutes":1,"maghribSafetyMinutes":3,"ish\#
aSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":true,"roundings":{},"ste\#
ps":[]},"closest":{"fajrAngle":19,"ishaAngle":17,"maghribMinutes":0,"fajrSafetyMinutes":-0.24,"sunriseSafetyMi\#
nutes":0.19,"dhuhrSafetyMinutes":5.1,"asrSafetyMinutes":-0.03,"maghribSafetyMinutes":-0.46,"ishaSafetyMinutes"\#
:0.08,"rounding":"nearest","sunriseAltitude":-0.833,"elevationCorrection":true,"sunAt":{"sunrise":{"formula":"\#
brief"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"formula":"brief"},"fajr":{"formula":"\#
brief"},"isha":{"formula":"brief"}},"altitudes":{"sunrise":-0.375,"sunset":-0.6,"asr":-0.035,"fajr":-0.03},"ro\#
undings":{},"steps":[],"ruleMargins":{"fajr":0,"isha":1},"towns":[{"lat":34.01325,"lng":-6.83255,"fajrSafetyMi\#
nutes":-0.22,"sunriseSafetyMinutes":-0.96,"dhuhrSafetyMinutes":5.08,"asrSafetyMinutes":-0.11,"maghribSafetyMin\#
utes":1.91,"ishaSafetyMinutes":-0.03,"altitudes":{"sunrise":-0.151,"sunset":-0.175,"asr":-0.045,"fajr":-0.034,\#
"isha":-0.019}},{"lat":31.63416,"lng":-7.99994,"fajrSafetyMinutes":-0.34,"sunriseSafetyMinutes":0.01,"dhuhrSaf\#
etyMinutes":5.14,"asrSafetyMinutes":-0.08,"maghribSafetyMinutes":1.88,"ishaSafetyMinutes":0.14,"altitudes":{"s\#
unrise":-0.27,"sunset":-0.083,"asr":-0.045}},{"lat":23.68477,"lng":-15.95798,"fajrSafetyMinutes":-0.37,"sunris\#
eSafetyMinutes":-1.29,"asrSafetyMinutes":-0.09,"maghribSafetyMinutes":1.27,"ishaSafetyMinutes":0.09,"altitudes\#
":{"sunrise":0.396,"sunset":0.136,"asr":-0.045}},{"lat":27.1418,"lng":-13.18797,"fajrSafetyMinutes":-0.32,"sun\#
riseSafetyMinutes":-0.08,"dhuhrSafetyMinutes":5.18,"asrSafetyMinutes":-0.43,"maghribSafetyMinutes":2.26,"ishaS\#
afetyMinutes":0.18,"altitudes":{"sunrise":0.229,"sunset":0.406,"asr":-0.115}},{"lat":35.76727,"lng":-5.79975,"\#
fajrSafetyMinutes":-0.42,"sunriseSafetyMinutes":-0.2,"dhuhrSafetyMinutes":5.06,"asrSafetyMinutes":-0.12,"maghr\#
ibSafetyMinutes":1.89,"ishaSafetyMinutes":0.06,"altitudes":{"sunset":0.136,"asr":-0.045}}],"atTown":true}}]},"\#
muftiyat-kg":{"name":"Spiritual Administration of Muslims of Kyrgyzstan (Muftiyat)","country":"KG","versions":\#
[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":7,"sunriseSafetyMinutes":-1,"asrSafetyMinutes":2,\#
"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle"\#
:16,"maghribMinutes":7,"sunriseSafetyMinutes":-1,"asrSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-\#
0.833,"roundings":{},"steps":[],"ruleMargins":{}}}]},"muhammadiyah":{"name":"Muhammadiyah","country":"ID","ver\#
sions":[{"until":"2021-03-24","cautious":{"fajrAngle":20,"ishaAngle":18,"roundings":{},"steps":[]}},{"from":"2\#
021-03-24","cautious":{"fajrAngle":18,"ishaAngle":18,"roundings":{},"steps":[]}}]},"muis":{"name":"Majlis Ugam\#
a Islam Singapura (MUIS)","country":"SG","versions":[{"cautious":{"fajrAngle":20,"ishaAngle":18,"fajrSafetyMin\#
utes":1,"dhuhrSafetyMinutes":2,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding":\#
"safe","roundings":{},"steps":[]},"closest":{"fajrAngle":20,"ishaAngle":18,"fajrSafetyMinutes":1.17,"dhuhrSafe\#
tyMinutes":1.7,"asrSafetyMinutes":0.64,"maghribSafetyMinutes":0.65,"ishaSafetyMinutes":0.64,"rounding":"neares\#
t","maghribRamadanMinutes":1,"sunAt":{"sunrise":{"utc":30,"formula":"brief"},"sunset":{"utc":30,"formula":"bri\#
ef"},"dhuhr":{"utc":30,"formula":"brief"},"asr":{"utc":30,"formula":"brief"},"fajr":{"utc":30,"formula":"brief\#
"},"isha":{"utc":30,"formula":"brief"}},"altitudes":{"sunrise":0.055,"fajr":-0.135},"sunriseSafetyMinutes":0.4\#
3,"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":1,"isha":1},"towns":[{"lat":1.28967,"lng":103\#
.85007,"fajrSafetyMinutes":0.63,"maghribSafetyMinutes":0.63,"altitudes":{"sunrise":-0.041},"sunriseSafetyMinut\#
es":0.8,"latitudes":{"sunrise":1.264,"sunset":1.264,"asr":1.279,"fajr":1.264,"isha":1.275}}],"atTown":true}}]}\#
,"mwl":{"name":"Muslim World League","country":null,"versions":[{"cautious":{"fajrAngle":18,"ishaAngle":17,"ma\#
ghribMinutes":0,"roundings":{},"steps":[]}}]},"oman-mara":{"name":"Ministry of Endowments and Religious Affair\#
s (Oman)","country":"OM","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafety\#
Minutes":1,"dhuhrSafetyMinutes":6,"asrSafetyMinutes":6,"maghribSafetyMinutes":6,"ishaSafetyMinutes":1,"roundin\#
g":"nearest","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"maghribMinutes":0,"fajrSafet\#
yMinutes":0.43,"dhuhrSafetyMinutes":5.41,"asrSafetyMinutes":5.39,"maghribSafetyMinutes":5.4,"ishaSafetyMinutes\#
":0.4,"rounding":"nearest","sunAt":{"sunrise":{"utc":0,"formula":"brief"},"sunset":{"utc":0,"formula":"brief"}\#
,"dhuhr":{"utc":0,"formula":"brief"},"asr":{"utc":0,"formula":"brief"},"fajr":{"utc":0,"formula":"brief"},"ish\#
a":{"utc":0,"formula":"brief"}},"sunriseSafetyMinutes":0.41,"roundings":{},"steps":[],"ruleMargins":{"fajr":1,\#
"isha":1}}}]},"qatar":{"name":"Qatar Calendar House","country":"QA","versions":[{"cautious":{"fajrAngle":18,"i\#
shaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":-1,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":1,"asrS\#
afetyMinutes":1,"maghribSafetyMinutes":2,"ishaSafetyMinutes":2,"rounding":"safe","sunPosition":"instant","roun\#
dings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaMinutes":90,"maghribMinutes":0,"fajrSafetyMinutes":-1.14,\#
"sunriseSafetyMinutes":-0.08,"dhuhrSafetyMinutes":0.96,"asrSafetyMinutes":0.24,"maghribSafetyMinutes":5.46,"is\#
haSafetyMinutes":5.46,"rounding":"nearest","sunPosition":"instant","altitudes":{"sunset":0.725,"asr":-0.145},"\#
roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":-1,"isha":2}}}]},"qmi-azerbaijan":{"name":"Cauca\#
sus Muslims Board (Azerbaijan)","country":"AZ","versions":[{"cautious":{"fajrAngle":16,"ishaAngle":15,"maghrib\#
Angle":3.5,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghri\#
bSafetyMinutes":1,"ishaSafetyMinutes":2,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[\#
]},"closest":{"fajrAngle":16,"ishaAngle":15,"maghribAngle":3.5,"fajrSafetyMinutes":0.51,"sunriseSafetyMinutes"\#
:0.09,"dhuhrSafetyMinutes":0.03,"asrSafetyMinutes":0.5,"maghribSafetyMinutes":-0.57,"ishaSafetyMinutes":-0.16,\#
"rounding":"nearest","sunriseAltitude":-0.833,"year":2016,"sunAt":{"sunrise":{"local":12,"formula":"exact","eq\#
uation":"noon"},"maghrib":{"utc":20,"formula":"exact"},"dhuhr":{"utc":20,"formula":"exact"},"asr":{"utc":20,"f\#
ormula":"exact"},"fajr":{"utc":8,"formula":"exact","equation":"noon"},"isha":{"local":24,"formula":"brief"}},"\#
altitudes":{"maghrib":-0.115,"asr":0.075,"fajr":-0.08,"isha":-0.04},"noonWave":{"minutes":-0.2,"from":180,"to"\#
:360,"phase":45},"roundings":{},"steps":[],"ruleMargins":{"fajr":1,"isha":1},"towns":[{"lat":40.37767,"lng":49\#
.89201,"fajrSafetyMinutes":0.07,"sunriseSafetyMinutes":0.06,"asrSafetyMinutes":0.07,"maghribSafetyMinutes":0.0\#
5,"ishaSafetyMinutes":0.09,"altitudes":{"fajr":-0.007},"latitudes":{"sunrise":40.408,"maghrib":40.408,"asr":40\#
.419,"fajr":40.408,"isha":40.408}}],"atTown":true}}]},"tatarstan":{"name":"Spiritual Administration of Muslims\#
 of the Republic of Tatarstan","country":"RU","highLatitude":"tatarstan","versions":[{"cautious":{"fajrAngle":\#
18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"a\#
srSafetyMinutes":2,"maghribSafetyMinutes":1,"ishaSafetyMinutes":1,"rounding":"nearest","sunriseAltitude":-0.83\#
3,"sunPosition":"instant","roundings":{},"steps":[{"kind":"fixed_minutes","anchor":"sunrise","minutes":-120,"p\#
rayers":"fajr"},{"kind":"fixed_minutes","anchor":"sunset","minutes":90,"triggerAngle":18,"prayers":"isha"}]},"\#
closest":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinutes":-0.58,"sunriseSafetyMinutes":0.\#
39,"dhuhrSafetyMinutes":0.5,"asrSafetyMinutes":0.14,"maghribSafetyMinutes":0.51,"ishaSafetyMinutes":0.49,"roun\#
ding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{"formula":"exact"},"sunse\#
t":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"formula":"exact"},"fajr":{"formula":"exact"},"isha"\#
:{"formula":"exact"}},"altitudes":{"sunset":-0.01,"asr":-0.09,"fajr":0.01},"asrShadow":"noon","roundings":{},"\#
steps":[{"kind":"fixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"},{"kind":"fixed_minutes","a\#
nchor":"sunset","minutes":90,"triggerAngle":17.9,"prayers":"isha"}],"ruleMargins":{"fajr":1,"isha":1},"towns":\#
[{"lat":55.78874,"lng":49.12214,"sunriseSafetyMinutes":0.43,"dhuhrSafetyMinutes":0.48,"asrSafetyMinutes":0.2,"\#
maghribSafetyMinutes":0.42,"ishaSafetyMinutes":0.43,"altitudes":{"sunrise":-0.011,"sunset":-0.026,"asr":-0.081\#
,"fajr":0.011,"isha":-0.007},"latitudes":{"sunrise":55.778,"sunset":55.778,"asr":55.778,"fajr":55.786,"isha":5\#
5.778}},{"lat":54.85821,"lng":53.08006,"fajrSafetyMinutes":-0.49,"sunriseSafetyMinutes":0.51,"ishaSafetyMinute\#
s":0.51,"altitudes":{"sunrise":-0.011,"sunset":-0.011,"isha":0.004,"asr":-0.09},"latitudes":{"sunset":54.854,"\#
fajr":54.862,"isha":54.869}},{"lat":54.5378,"lng":52.7985,"fajrSafetyMinutes":-0.43,"sunriseSafetyMinutes":0.5\#
6,"dhuhrSafetyMinutes":0.51,"maghribSafetyMinutes":0.45,"ishaSafetyMinutes":0.44,"altitudes":{"sunrise":-0.011\#
,"sunset":-0.011,"fajr":-0.007,"isha":-0.007,"asr":-0.09},"latitudes":{"sunrise":54.534,"sunset":54.53,"fajr":\#
54.534,"isha":54.534}},{"lat":55.72792,"lng":53.1022,"fajrSafetyMinutes":-0.57,"sunriseSafetyMinutes":0.43,"dh\#
uhrSafetyMinutes":0.47,"ishaSafetyMinutes":0.51,"altitudes":{"sunrise":-0.011,"sunset":-0.011,"fajr":0.008,"is\#
ha":0.008,"asr":-0.09},"latitudes":{"sunrise":55.721,"sunset":55.721,"fajr":55.729,"isha":55.725}}],"atTown":t\#
rue}}]},"tunisia":{"name":"Institut National de la M\u00e9t\u00e9orologie (Tunisia)","country":"TN","versions":[{"cautio\#
us":{"fajrAngle":18,"ishaAngle":18,"dhuhrSafetyMinutes":8,"asrSafetyMinutes":1,"maghribSafetyMinutes":5,"ishaS\#
afetyMinutes":4,"rounding":"nearest","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":18,"dhuh\#
rSafetyMinutes":7,"asrSafetyMinutes":0,"maghribSafetyMinutes":2.53,"ishaSafetyMinutes":0.21,"rounding":"neares\#
t","altitudes":{"sunset":-0.07,"fajr":-0.115,"isha":-0.13},"sunAt":{"dhuhr":{"utc":0},"asr":{"utc":0}},"fajrSa\#
fetyMinutes":-0.29,"roundings":{},"steps":[],"ruleMargins":{"isha":2},"towns":[{"lat":36.8,"lng":10.183,"maghr\#
ibSafetyMinutes":1.61,"ishaSafetyMinutes":-0.01,"altitudes":{"sunset":-0.164,"fajr":-0.097,"isha":-0.1},"fajrS\#
afetyMinutes":0.03,"latitudes":{"sunset":36.796}},{"lat":33.924,"lng":8.131,"maghribSafetyMinutes":1.88,"ishaS\#
afetyMinutes":0.03,"altitudes":{"sunset":-0.235,"fajr":-0.245,"isha":-0.211},"fajrSafetyMinutes":0.17},{"lat":\#
37.276,"lng":9.873,"maghribSafetyMinutes":2.02,"ishaSafetyMinutes":0.01,"altitudes":{"sunset":-0.164,"fajr":-0\#
.156,"isha":-0.166},"fajrSafetyMinutes":-0.05},{"lat":32.933,"lng":10.45,"dhuhrSafetyMinutes":7.01,"maghribSaf\#
etyMinutes":1.94,"ishaSafetyMinutes":0.06,"altitudes":{"sunset":-0.505,"fajr":-0.482,"isha":-0.485},"fajrSafet\#
yMinutes":-0.06,"latitudes":{"fajr":32.941}}],"atTown":true}}]},"umm-al-qura":{"name":"Umm al-Qura (Saudi Arab\#
ia)","country":"SA","versions":[{"until":"2008-12-29","cautious":{"fajrAngle":19,"roundings":{},"steps":[]},"c\#
losest":{"fajrAngle":19,"rounding":"nearest","roundings":{},"steps":[],"ruleMargins":{}}},{"from":"2008-12-29"\#
,"cautious":{"fajrAngle":18.5,"ishaMinutes":90,"ishaRamadanMinutes":120,"maghribMinutes":0,"fajrSafetyMinutes"\#
:1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":1,"asrSafetyMinutes":1,"maghribSafetyMinutes":1,"ishaSafetyM\#
inutes":1,"rounding":"safe","sunriseAltitude":-0.833,"sunPosition":"instant","roundings":{},"steps":[]},"close\#
st":{"fajrAngle":18.5,"ishaMinutes":90,"ishaRamadanMinutes":120,"maghribMinutes":0,"fajrSafetyMinutes":0.51,"s\#
unriseSafetyMinutes":-0.55,"dhuhrSafetyMinutes":0.51,"asrSafetyMinutes":0.51,"maghribSafetyMinutes":0.51,"isha\#
SafetyMinutes":0.51,"rounding":"nearest","sunriseAltitude":-0.833,"sunPosition":"instant","sunAt":{"sunrise":{\#
"formula":"exact"},"sunset":{"formula":"exact"},"dhuhr":{"formula":"exact"},"asr":{"utc":21,"formula":"exact",\#
"equation":"noon"},"fajr":{"utc":21,"formula":"exact","equation":"noon"},"isha":{"formula":"exact"}},"altitude\#
s":{"sunrise":0.015},"roundings":{"sunset":"safe"},"steps":[],"ruleMargins":{"fajr":1,"isha":1}}}]},"uoif":{"n\#
ame":"UOIF (Musulmans de France)","country":"FR","versions":[{"cautious":{"fajrAngle":12,"ishaAngle":12,"maghr\#
ibMinutes":0,"fajrSafetyMinutes":-5,"dhuhrSafetyMinutes":5,"maghribSafetyMinutes":5,"roundings":{},"steps":[]}\#
}]},"uzbekistan":{"name":"Muslims Board of Uzbekistan","country":"UZ","versions":[{"until":"2025-06-26","cauti\#
ous":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dh\#
uhrSafetyMinutes":5,"asrSafetyMinutes":0,"maghribSafetyMinutes":3,"ishaSafetyMinutes":0,"rounding":"nearest","\#
sunriseAltitude":-0.833,"roundings":{},"steps":[]},"closest":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinute\#
s":0,"fajrSafetyMinutes":0.54,"sunriseSafetyMinutes":0.44,"dhuhrSafetyMinutes":4.92,"asrSafetyMinutes":-0.05,"\#
maghribSafetyMinutes":2.39,"ishaSafetyMinutes":-0.56,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"s\#
unrise":{"local":6},"sunset":{"local":18},"dhuhr":{"local":12},"asr":{"local":13},"fajr":{"local":5},"isha":{"\#
local":18}},"altitudes":{"sunrise":-0.11,"sunset":-0.09,"asr":0.02,"fajr":0.04},"roundings":{},"steps":[],"rul\#
eMargins":{"fajr":1,"isha":0}}},{"from":"2025-06-26","cautious":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMin\#
utes":0,"fajrSafetyMinutes":1,"sunriseSafetyMinutes":-1,"dhuhrSafetyMinutes":5,"asrSafetyMinutes":0,"maghribSa\#
fetyMinutes":4,"ishaSafetyMinutes":0,"rounding":"nearest","sunriseAltitude":-0.833,"roundings":{},"steps":[]},\#
"closest":{"fajrAngle":15.6,"ishaAngle":15.1,"maghribMinutes":0,"fajrSafetyMinutes":0.31,"sunriseSafetyMinutes\#
":0.73,"dhuhrSafetyMinutes":4.9,"asrSafetyMinutes":-0.17,"maghribSafetyMinutes":3.79,"ishaSafetyMinutes":-0.43\#
,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"local":6},"sunset":{"local":18},"dhuhr":{"\#
local":12},"asr":{"local":13},"fajr":{"local":5},"isha":{"local":18}},"altitudes":{"sunrise":-0.14,"fajr":0.07\#
5,"isha":0.03},"roundings":{},"steps":[],"ruleMargins":{"fajr":1,"isha":0}}}]},"wifaq-ul-ulama":{"name":"Wifaq\#
 ul Ulama","country":"GB","highLatitude":"wifaq-ul-ulama","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":\#
15,"maghribMinutes":0,"fajrSafetyMinutes":0,"sunriseSafetyMinutes":0,"dhuhrSafetyMinutes":4,"asrSafetyMinutes"\#
:1,"maghribSafetyMinutes":5,"ishaSafetyMinutes":0,"rounding":"safe","sunriseAltitude":-0.833,"roundings":{},"s\#
teps":[{"kind":"night_fraction","fraction":0.14285714285714285,"prayers":"isha"},{"kind":"night_fraction","fra\#
ction":0.496,"prayers":"fajr"}]},"closest":{"fajrAngle":18,"ishaAngle":15,"maghribMinutes":0,"fajrSafetyMinute\#
s":-0.07,"sunriseSafetyMinutes":-0.1,"dhuhrSafetyMinutes":3.9,"asrSafetyMinutes":-0.06,"maghribSafetyMinutes":\#
4.9,"ishaSafetyMinutes":-0.09,"rounding":"nearest","sunriseAltitude":-0.833,"sunAt":{"sunrise":{"formula":"bri\#
ef"},"sunset":{"formula":"brief"},"dhuhr":{"formula":"brief"},"asr":{"local":24,"formula":"exact"},"fajr":{"fo\#
rmula":"brief"},"isha":{"formula":"brief"}},"roundings":{"sunset":"safe"},"steps":[{"kind":"night_fraction","f\#
raction":0.14285714285714285,"night":"coming","prayers":"isha"},{"kind":"night_fraction","fraction":0.5,"night\#
":"coming","prayers":"fajr"}],"ruleMargins":{"fajr":0,"isha":0},"towns":[{"lat":51.50853,"lng":-0.12574,"asrSa\#
fetyMinutes":0.7,"ishaSafetyMinutes":-0.1,"altitudes":{"asr":0.105,"isha":0.011},"latitudes":{"asr":51.442,"is\#
ha":51.468}}],"atTown":true}}]},"yemen-awqaf":{"name":"General Authority for Awqaf and Guidance (Yemen)","coun\#
try":"YE","versions":[{"cautious":{"fajrAngle":18,"ishaAngle":16,"maghribMinutes":0,"dhuhrSafetyMinutes":10,"m\#
aghribSafetyMinutes":10,"rounding":"nearest","roundings":{},"steps":[]},"closest":{"fajrAngle":18,"ishaAngle":\#
16,"maghribMinutes":0,"dhuhrSafetyMinutes":10,"maghribSafetyMinutes":10,"rounding":"nearest","roundings":{},"s\#
teps":[],"ruleMargins":{}}}]}},"highLatitudeRules":{"angle-based":[{"kind":"angle_based","prayers":"both"}],"o\#
ne-seventh":[{"kind":"night_fraction","fraction":0.14285714285714285,"prayers":"both"}],"middle-of-night":[{"k\#
ind":"night_fraction","fraction":0.5,"prayers":"both"}],"one-seventh-isha-summer":[{"kind":"night_fraction","f\#
raction":0.14285714285714285,"prayers":"isha","appliesFrom":"05-15","appliesUntil":"07-31"}],"tatarstan":[{"ki\#
nd":"fixed_minutes","anchor":"sunrise","minutes":-120,"prayers":"fajr"},{"kind":"fixed_minutes","anchor":"suns\#
et","minutes":90,"triggerAngle":18,"prayers":"isha"}],"wifaq-ul-ulama":[{"kind":"night_fraction","fraction":0.\#
14285714285714285,"prayers":"isha"},{"kind":"night_fraction","fraction":0.496,"prayers":"fajr"}],"nearest-lati\#
tude":[{"kind":"nearest_latitude","latitude":45,"prayers":"both"}],"nearest-latitude-minutes":[{"kind":"neares\#
t_latitude","latitude":45,"take":"minutes","prayers":"both"}]},"ramadan":[[-31590,30],[-31235,29],[-30881,30],\#
[-30526,29],[-30172,30],[-29818,30],[-29464,30],[-29109,29],[-28755,30],[-28400,29],[-28046,30],[-27691,29],[-\#
27337,30],[-26983,30],[-26629,30],[-26274,29],[-25920,30],[-25565,29],[-25211,30],[-24857,30],[-24503,30],[-24\#
149,30],[-23794,29],[-23440,30],[-23085,29],[-22730,29],[-22376,29],[-22022,30],[-21668,30],[-21314,30],[-2095\#
9,29],[-20604,29],[-20250,30],[-19895,29],[-19541,30],[-19187,30],[-18833,30],[-18478,29],[-18124,30],[-17769,\#
30],[-17414,29],[-17060,29],[-16706,29],[-16352,29],[-15998,30],[-15643,29],[-15288,29],[-14934,30],[-14580,30\#
],[-14226,30],[-13872,30],[-13517,29],[-13162,29],[-12808,29],[-12453,29],[-12099,29],[-11745,29],[-11391,29],\#
[-11037,30],[-10682,29],[-10327,29],[-9973,29],[-9619,30],[-9265,30],[-8911,30],[-8556,29],[-8202,30],[-7847,2\#
9],[-7493,30],[-7138,29],[-6784,29],[-6430,30],[-6076,30],[-5721,29],[-5366,29],[-5012,30],[-4657,29],[-4303,2\#
9],[-3949,29],[-3595,30],[-3240,29],[-2886,30],[-2531,29],[-2177,30],[-1823,30],[-1469,30],[-1114,29],[-760,30\#
],[-405,29],[-50,29],[304,29],[658,30],[1012,30],[1366,30],[1721,29],[2075,30],[2430,29],[2785,29],[3139,29],[\#
3493,29],[3847,29],[4201,29],[4556,29],[4910,30],[5265,29],[5619,30],[5973,30],[6327,30],[6682,29],[7036,30],[\#
7391,29],[7746,29],[8100,30],[8454,30],[8808,30],[9162,30],[9517,29],[9871,30],[10226,29],[10580,30],[10934,30\#
],[11288,30],[11642,30],[11997,29],[12351,30],[12706,30],[13060,30],[13415,29],[13769,30],[14123,30],[14478,29\#
],[14832,30],[15187,29],[15541,30],[15895,30],[16249,30],[16604,29],[16958,30],[17313,29],[17667,30],[18022,29\#
],[18376,30],[18730,30],[19084,30],[19439,29],[19793,30],[20148,29],[20502,30],[20857,29],[21211,29],[21565,29\#
],[21919,30],[22274,29],[22629,29],[22983,30],[23337,30],[23691,30],[24045,30],[24400,29],[24754,30],[25109,29\#
],[25463,30],[25818,29],[26172,30],[26526,30],[26880,30],[27235,29],[27590,29],[27944,30],[28299,29],[28653,30\#
],[29007,30],[29361,30],[29716,29],[30070,30],[30425,29],[30779,30],[31134,29],[31488,29],[31842,29],[32196,30\#
],[32551,29],[32906,29],[33260,30],[33614,30],[33968,30],[34322,30],[34677,29],[35031,30],[35386,29],[35741,29\#
],[36095,29],[36449,29],[36803,29],[37157,29],[37512,29],[37866,30],[38221,29],[38575,30],[38929,30],[39283,30\#
],[39637,30],[39992,29],[40347,29],[40701,30],[41056,29],[41410,30],[41764,30],[42118,30],[42473,29],[42828,29\#
],[43182,30],[43537,29],[43891,29],[44245,29],[44599,30],[44953,30],[45308,29],[45663,29],[46017,30],[46371,30\#
],[46725,30],[47080,29],[47434,29],[47789,29],[48143,30],[48498,29],[48852,30],[49206,30],[49560,30],[49915,29\#
],[50269,30],[50624,29],[50978,30],[51333,29],[51687,29],[52041,29],[52395,29],[52750,29],[53104,30],[53459,29\#
],[53813,30],[54167,30],[54521,30],[54876,29],[55230,30],[55585,29],[55939,30],[56294,29],[56648,30],[57002,30\#
],[57356,30],[57710,30],[58065,30],[58420,29],[58774,30],[59128,30],[59482,30],[59836,30],[60191,30],[60546,29\#
],[60901,29],[61255,30],[61609,30],[61963,30],[62317,30],[62672,29],[63027,29],[63381,30],[63736,29],[64090,30\#
],[64444,30],[64798,30],[65152,30],[65507,29],[65862,29],[66216,30],[66570,30],[66924,30],[67279,29],[67633,29\#
],[67987,30],[68342,30],[68697,29],[69051,30],[69405,30],[69759,30],[70113,30],[70468,29],[70822,30],[71177,29\#
],[71531,30],[71885,30],[72239,30],[72593,30],[72948,29],[73303,29],[73657,30],[74012,29],[74366,30],[74720,30\#
]]}
"""# }
// END DATA
