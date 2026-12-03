import CryptoKit
import Foundation

public enum CommuteSlot: String, CaseIterable, Codable, Sendable { case morning, evening }
public enum CommuteDay: String, CaseIterable, Codable, Sendable { case work, rest }

public struct CommuteOccurrence: Equatable, Sendable {
    public let day: String
    public let slot: CommuteSlot
}

public enum CommuteSchedule {
    public static let timeZone = TimeZone(identifier: "Asia/Shanghai")!
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    public static func dayKey(_ date: Date) -> String {
        let civil = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", civil.year!, civil.month!, civil.day!)
    }

    /// Weekdays are only a default, NOT a statutory calendar. Overrides take priority both ways.
    public static func occurrence(at date: Date, overrides: [String: CommuteDay]) -> CommuteOccurrence? {
        let day = dayKey(date)
        let civil = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let working = overrides[day].map { $0 == .work } ?? (2...6).contains(civil.weekday!)
        guard working else { return nil }
        switch civil.hour! * 60 + civil.minute! {
        case 510..<570: return .init(day: day, slot: .morning)
        case 1050..<1230: return .init(day: day, slot: .evening)
        default: return nil
        }
    }
}

public struct CommutePresets {
    private let queries: [CommuteSlot: String]

    public init(_ values: [String: String]) {
        queries = [.morning: values["MINI_COMMUTE_MORNING_QUERY"], .evening: values["MINI_COMMUTE_EVENING_QUERY"]]
            .compactMapValues { value in
                guard let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty,
                      !clean.contains("$("), !clean.contains("${") else { return nil }
                return clean
            }
    }

    public subscript(slot: CommuteSlot) -> String? { queries[slot] }
}

public enum PlaceSelection {
    private static var building: Regex<Substring> { /(?:[a-z]+[0-9]*|[0-9]+[a-z]*|[零〇一二两三四五六七八九十百]+)(?:-[a-z0-9]+)?(?:号楼|栋|幢|座|单元|楼|号(?!线))/ }
    private static var buildingMarker: Regex<Substring> { /(?:号楼|栋|幢|座|单元|[0-9](?:楼|号(?!线)))/ }
    private static var ambiguous: Regex<Substring> { /(?:\?|？|\||或|、|[0-9][–—~～至][0-9])/ }
    private static var vagueResult: Regex<Substring> { /(?:附近|周边|中心点|(?:东|西|南|北|正|侧|后|大)门|停车场)$/ }

    /// Distinct POIs with indistinguishable visible details cannot be selected safely.
    public static func canSelect(_ place: DriveNavigationPlace, for query: String, from candidates: [DriveNavigationPlace]) -> Bool {
        guard candidates.contains(place), canConfirm(place, for: query) else { return false }
        return !candidates.contains { other in
            other != place && normalize(other.name) == normalize(place.name) && normalize(other.address) == normalize(place.address)
        }
    }

    /// For a building query, require the provider result's NAME to contain the same building
    /// identifiers. An address merely mentioning the building does not make a parent POI safe.
    /// A match still needs the user to explicitly choose and confirm the particular SDK result.
    public static func canConfirm(_ place: DriveNavigationPlace, for query: String) -> Bool {
        guard place.isUsable else { return false }
        let query = normalize(query)
        guard !query.isEmpty, query.firstMatch(of: ambiguous) == nil else { return false }
        let expected = query.matches(of: building).map { String($0.output) }
        let name = normalize(place.name)
        if !expected.isEmpty || query.firstMatch(of: buildingMarker) != nil {
            guard !expected.isEmpty, name.firstMatch(of: vagueResult) == nil,
                  name.firstMatch(of: ambiguous) == nil else { return false }
            return name.matches(of: building).map { String($0.output) } == expected
        }
        // A bare trailing number could be an unlabeled building number. Do not discard it.
        if query.last?.isNumber == true { return name.hasSuffix(query) }
        return true
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "zh_CN"))
            .filter { !$0.isWhitespace }
    }
}

public struct CommutePreferences: Codable, Sendable {
    private struct Confirmation: Codable, Sendable {
        let presetDigest: Data?
        let place: DriveNavigationPlace
    }

    public var enabled = false
    public var overrides: [String: CommuteDay] = [:]
    private var destinations: [CommuteSlot: Confirmation] = [:]
    private var consumedThrough: [CommuteSlot: String] = [:]

    public init() {}

    public mutating func confirm(_ place: DriveNavigationPlace, for slot: CommuteSlot, query: String,
                                 presets: CommutePresets) -> Bool {
        guard PlaceSelection.canConfirm(place, for: query) else { return false }
        destinations[slot] = Confirmation(presetDigest: presets[slot].map(Self.digest), place: place)
        return true
    }

    public func confirmed(_ slot: CommuteSlot, presets: CommutePresets) -> DriveNavigationPlace? {
        guard let saved = destinations[slot], presets[slot].map(Self.digest) == saved.presetDigest,
              saved.place.isUsable else { return nil }
        return saved.place
    }

    public mutating func forgetDestinations() {
        enabled = false
        destinations.removeAll()
    }

    public mutating func suppressWindow(at now: Date) {
        if let window = CommuteSchedule.occurrence(at: now, overrides: overrides) { consume(window) }
    }

    fileprivate func consumed(_ occurrence: CommuteOccurrence) -> Bool {
        (consumedThrough[occurrence.slot] ?? "") >= occurrence.day
    }

    fileprivate mutating func consume(_ occurrence: CommuteOccurrence) {
        if !consumed(occurrence) { consumedThrough[occurrence.slot] = occurrence.day }
    }

    private static func digest(_ value: String) -> Data { Data(SHA256.hash(data: Data(value.utf8))) }
}

public struct AutomaticTrip: Sendable {
    public let occurrence: CommuteOccurrence
    public let destination: DriveNavigationPlace
}

public struct CommuteTrigger {
    private var active = false
    private var attemptedThisVisit = false

    public init() {}
    public mutating func setActive(_ value: Bool) { active = value }
    public mutating func enterBackground() {
        active = false
        attemptedThisVisit = false
    }

    /// Persist the updated preferences before handing the claim to the SDK. A failed attempt
    /// (including SDK/network failure) is still an attempt and is not retried automatically.
    public mutating func claim(at now: Date, presets: CommutePresets, isDemo: Bool, access: NavigationAccess,
                               idle: Bool, preferences: inout CommutePreferences) -> AutomaticTrip? {
        guard active, !attemptedThisVisit, idle, preferences.enabled, !isDemo, access.navigationProblem == nil,
              let occurrence = CommuteSchedule.occurrence(at: now, overrides: preferences.overrides),
              !preferences.consumed(occurrence),
              let place = preferences.confirmed(occurrence.slot, presets: presets) else { return nil }
        attemptedThisVisit = true
        preferences.consume(occurrence)
        return AutomaticTrip(occurrence: occurrence, destination: place)
    }
}
