//
//  FoundationExtensions.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

// MARK: - Bundle

public extension Bundle {

    /// Returns the App Group value from the OBAKitConfig dictionary in the Info.plist. This value
    /// is used for sharing data between the main app and its extensions, like the Today View widget.
    @objc var appGroup: String? {
        guard let dict = OBAKitConfig else { return nil }
        return dict["AppGroup"] as? String
    }

    /// The display name of the app. e.g. "OneBusAway".
    var appName: String {
        (object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ??
        (object(forInfoDictionaryKey: "CFBundleName") as? String) ??
        ""
    }

    /// The copyright string for the app. e.g. "© Open Transit Software Foundation".
    var copyright: String {
        (object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String) ?? ""
    }

    /// The app's version number. e.g. "19.1.0".
    var appVersion: String {
        (object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }

    /// A helper method for easily accessing the bundle's `CFBundleIdentifier`.
    var bundleIdentifier: String { value(for: "CFBundleIdentifier", type: String.self) }

    /// A helper method for easily accessing the bundle's `NSUserActivityTypes`.
    var userActivityTypes: [String]? { optionalValue(for: "NSUserActivityTypes", type: [String].self) }

    /// A helper method for accessing the bundle's `Donations.Enabled` setting
    var donationsEnabled: Bool {
        guard let dict = donationsConfig, let val = dict["Enabled"] as? Bool else {
            return false
        }

        return val
    }

    var donationManagementPortal: URL? {
        guard
            let dict = donationsConfig,
            let urlString = dict["DonationManagementPortal"] as? String
        else {
            return nil
        }

        return URL(string: urlString)
    }

    /// A helper method for accessing the bundle's `ExtensionURLScheme`.
    ///
    /// `extensionURLScheme` is used as an `init()` parameter on `URLSchemeRouter`.
    var extensionURLScheme: String? {
        OBAKitConfig?["ExtensionURLScheme"] as? String
    }

    /// The name of the bundled regions JSON file, specified as `BundledRegionsFileName`.
    var bundledRegionsFileName: String? {
        return OBAKitConfig?["BundledRegionsFileName"] as? String
    }

    /// The path to the bundled regions JSON file.
    var bundledRegionsFilePath: String? {
        path(forResource: bundledRegionsFileName, ofType: nil)
    }

    /// A helper method for accessing the bundle's `RegionsServerBaseAddress`
    var regionsServerBaseAddress: URL? {
        guard
            let dict = OBAKitConfig,
            let str = dict["RegionsServerBaseAddress"] as? String
        else { return nil }

        return URL(string: str)
    }

    /// A helper method for accessing the bundle's `RegionsServerAPIPath`
    var regionsServerAPIPath: String? {
        guard
            let dict = OBAKitConfig,
            let str = dict["RegionsServerAPIPath"] as? String
        else { return nil }

        return str
    }

    /// A helper method for accessing the bundle's `OBARESTAPIKey`
    var restServerAPIKey: String? {
        guard let dict = OBAKitConfig else { return nil }
        return dict["RESTServerAPIKey"] as? String
    }

    /// A helper method for accessing the bundle's privacy policy URL
    var privacyPolicyURL: URL? {
        guard
            let dict = OBAKitConfig,
            let str = dict["PrivacyPolicyURL"] as? String
        else { return nil }

        return URL(string: str)
    }

    var appDevelopersEmailAddress: String? {
        guard let dict = OBAKitConfig else { return nil }
        return dict["AppDevelopersEmailAddress"] as? String
    }

    /// The App Store ID for this app, used to build a write-a-review deep link.
    /// Absent in white-label builds that haven't been assigned one; callers hide
    /// the affected UI rather than constructing a broken URL.
    var appStoreID: String? {
        OBAKitConfig?["AppStoreID"] as? String
    }

    /// Whether the in-app feedback prompt is offered at all.
    ///
    /// Defaults to `true` when the key is absent, unlike `donationsEnabled`: the
    /// prompt needs no further configuration to function, so opting out is the
    /// deliberate choice rather than opting in.
    var feedbackPromptEnabled: Bool {
        OBAKitConfig?["FeedbackPromptEnabled"] as? Bool ?? true
    }

    /// The name of a fixed region to auto-select at launch, bypassing the region picker.
    /// See: https://github.com/OneBusAway/onebusaway-ios/issues/608
    var fixedRegionName: String? {
        OBAKitConfig?["FixedRegionName"] as? String
    }

    /// The OBA base URL for a fixed region, used as a fallback when `FixedRegionName` doesn't match.
    var fixedRegionOBABaseURL: URL? {
        guard let str = OBAKitConfig?["FixedRegionOBABaseURL"] as? String else { return nil }
        return URL(string: str)
    }

    /// The raw ID of a route the map should open on, from `OBAKitConfig.LaunchRouteID`.
    /// See: https://github.com/OneBusAway/onebusaway-ios/issues/617
    var launchRouteID: String? {
        OBAKitConfig?["LaunchRouteID"] as? String
    }

    /// The brand's default arrival/departure filter, from
    /// `OBAKitConfig.DefaultArrivalDepartureFilter` (`all`, `estimatedOnly`, or
    /// `scheduledOnly`). Absent or unrecognized values degrade to `.all`, which
    /// preserves the historical behavior of showing every departure.
    var defaultArrivalDepartureFilter: ArrivalDepartureFilter {
        guard let raw = OBAKitConfig?["DefaultArrivalDepartureFilter"] as? String else { return .all }
        return ArrivalDepartureFilter(rawValue: raw) ?? .all
    }

    /// The acronyms stop search knows in each region, from
    /// `OBAKitConfig.StopSearchAcronyms`: region ID, then acronym, then the
    /// names it stands for. Absent or malformed, no region has any.
    var stopSearchAcronyms: [RegionIdentifier: StopSearchAcronyms] {
        guard let config = OBAKitConfig?["StopSearchAcronyms"] as? [String: [String: [String]]] else { return [:] }
        return config.reduce(into: [:]) { result, entry in
            guard let regionID = RegionIdentifier(entry.key) else { return }
            result[regionID] = StopSearchAcronyms(entry.value)
        }
    }

    // MARK: - More Tab Configuration

    /// Returns the More tab configuration from OBAKitConfig.MoreTab, or defaults.
    var moreTabConfiguration: MoreTabConfiguration {
        guard let config = moreTabConfig else {
            return .default
        }
        return MoreTabConfiguration(from: config)
    }

    // MARK: - Bundle/Private

    private var OBAKitConfig: [AnyHashable: Any]? {
        optionalValue(for: "OBAKitConfig", type: [AnyHashable: Any].self)
    }

    private var donationsConfig: [AnyHashable: Any]? {
        guard let OBAKitConfig else {
            return nil
        }

        return OBAKitConfig["Donations"] as? [AnyHashable: Any]
    }

    private var moreTabConfig: [AnyHashable: Any]? {
        guard let OBAKitConfig else {
            return nil
        }
        return OBAKitConfig["MoreTab"] as? [AnyHashable: Any]
    }

    private func url(for key: String) -> URL? {
        guard let address = optionalValue(for: key, type: String.self) else { return nil }
        return URL(string: address)
    }

    private func value<T>(for key: String, type: T.Type) -> T {
        optionalValue(for: key, type: type)!
    }

    private func optionalValue<T>(for key: String, type: T.Type) -> T? {
        object(forInfoDictionaryKey: key) as? T
    }
}

// MARK: - Dictionary

public extension Dictionary where Key == String {

    /// Creates a new `Dictionary<String, Value>` from the XML Property List at `plistPath`.
    /// - Throws: `Data(contentsOf:)` or `PropertyListSerialization.propertyList(from:format:)` errors.
    /// - Parameter plistPath: The file path to the XML Property List file.
    init?(plistPath: String) throws {
        let url = URL(fileURLWithPath: plistPath)
        try self.init(plistData: try Data(contentsOf: url))
    }

    /// Creates a new `Dictionary<String, Value>` from the XML Property List, `data`.
    /// - Throws: `PropertyListSerialization.propertyList(from:format:)` errors.
    /// - Parameter data: The  XML Property List as Data.
    init?(plistData data: Data) throws {
        var format = PropertyListSerialization.PropertyListFormat.xml
        let decoded = try PropertyListSerialization.propertyList(from: data, format: &format)

        guard let decoded = decoded as? [String: Value] else {
            return nil
        }

        self = decoded
    }
}

// MARK: - HTTPURLResponse

public extension HTTPURLResponse {

    /// Returns true if this object has a Content-Type header field set with the value `application/json` or `text/json`.
    var hasJSONContentType: Bool {
        guard let contentType else {
            return false
        }

        let mediaType = contentType
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first?
            .trimmingCharacters(in: .whitespaces)
            .lowercased()

        return mediaType == "application/json" || mediaType == "text/json"
    }

    /// Returns the value of the `Content-Type` header field.
    var contentType: String? {
        value(forHTTPHeaderField: "Content-Type")
    }
}

// MARK: - MeasurementFormatter

public extension MeasurementFormatter {
    /// Converts `temperature` in the specified `unit` to `locale` without displaying a resulting unit.
    ///
    /// For example, converts 32ºF -> "0º" for Celsius locale, or 0ºC -> "32º" for Fahrenheit locale.
    /// - Parameter temperature: The temperature
    /// - Parameter unit: The unit for `temperature`
    /// - Parameter locale: The target locale
    class func unitlessConversion(temperature: Double, unit: UnitTemperature, to locale: Locale) -> String {
        let temp = Measurement(value: temperature, unit: unit)
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.numberFormatter.maximumFractionDigits = 0

        var formattedTemp = formatter.string(from: temp)

        if formattedTemp.hasSuffix("C") || formattedTemp.hasSuffix("F") {
            formattedTemp.removeLast()
        }

        return formattedTemp
    }
}

// MARK: - Sequence

public extension Sequence where Element == String {

    /// Sorted the way Finder sorts names, with `localizedStandardCompare`:
    /// case-insensitive and numeric-aware, so "2" comes before "10".
    func localizedStandardSorted() -> [Element] {
        return sorted { (s1, s2) -> Bool in
            return s1.localizedStandardCompare(s2) == .orderedAscending
        }
    }

    @available(*, deprecated, renamed: "localizedStandardSorted()")
    func localizedCaseInsensitiveSort() -> [Element] { localizedStandardSorted() }
}

// MARK: - Error

public extension Error {
    /// `true` when this error represents a cancelled operation that should be
    /// swallowed rather than surfaced to the user. Matches the two shapes a
    /// cancelled request can arrive as:
    ///   1. Swift Concurrency's `CancellationError`.
    ///   2. URLSession's `URLError(.cancelled)`, matched via its `NSError`
    ///      bridge (domain `NSURLErrorDomain`, code `NSURLErrorCancelled`),
    ///      which covers both Swift `URLError` values and Objective-C
    ///      `NSError`s.
    ///
    /// Callers should also check `Task.isCancelled` for the case where the
    /// enclosing Task was cancelled before the error was thrown.
    var isCancellation: Bool {
        if self is CancellationError { return true }
        let nsError = self as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }
}

public extension String {

    /// true if the string consists of the characters 0-9 exclusively, and false otherwise.
    var isNumeric: Bool {
        guard self.count > 0 else { return false }
        let nums: Set<Character> = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
        return Set(self).isSubset(of: nums)
    }

    /// Removes whitespace and newlines from `self`.
    func strip() -> String {
        return trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The receiver reduced to what a dialer accepts — digits and `+` — or
    /// nil when nothing dialable is left. Feeds publish phone numbers however
    /// they like ("(703) 746-5222", "703.746.5222").
    var dialableDigits: String? {
        let cleaned = replacingOccurrences(of: "[^0-9+]", with: "", options: .regularExpression)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// A `tel://` URL dialing `dialableDigits`, or nil when there are none.
    var telephoneURL: URL? {
        dialableDigits.flatMap { URL(string: "tel://\($0)") }
    }

    /// Converts empty string fields into `nil`s.
    ///
    /// There are some parts of the OneBusAway REST API that return empty strings
    /// where null would actually be a more appropriate value to provide. Alas,
    /// this will probably never change because of backwards compatibility concerns
    /// but that doesn't mean we can't address it here.
    ///
    /// - Parameter string: The string to inspect.
    /// - Returns: Nil if the string's character count is zero, and the string otherwise.
    static func nilifyBlankValue(_ string: String?) -> String? {
        guard let string = string else {
            return nil
        }

        return string.count > 0 ? string : nil
    }

    /// Normalizes a search field's raw text into a query suitable for `matchesQuery(_:)`.
    ///
    /// Lowercases, trims, and collapses "nothing to filter by" to nil. `.searchable`
    /// hands a view the empty string the moment its field is focused, and a
    /// whitespace-only query is the same non-intent, so both must mean "match
    /// everything" rather than "match nothing".
    ///
    /// Shared rather than reimplemented per screen: callers use the nil-ness of the
    /// result to decide between a "nothing here yet" empty state and a "no search
    /// results" one, so the definition of an *active* query has to be the same
    /// everywhere it's asked.
    ///
    /// - Parameter query: Raw text straight from the search field.
    /// - Returns: The normalized query, or nil when there is nothing to filter by.
    static func normalizedSearchQuery(_ query: String?) -> String? {
        nilifyBlankValue(query?.localizedLowercase.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - String/Regex

extension String {
    /// Perform a case-insensitive match for the specified named capture groups with the specified `pattern`.
    /// - Parameters:
    ///   - pattern: The regex pattern that will be matched.
    ///   - namedGroups: The named capture groups in the regex to extract.
    public func caseInsensitiveMatch(pattern: String, namedGroups: [String]) -> [String: String]? {
        let regex = try! NSRegularExpression(pattern: pattern, options: NSRegularExpression.Options.caseInsensitive)  // swiftlint:disable:this force_try

        return match(regex: regex, namedGroups: namedGroups)
    }

    /// Perform a match for the specified named capture groups with the specified `regex`.
    /// - Parameters:
    ///   - regex: The regular expression against which the receiver will be matched.
    ///   - namedGroups: The named capture groups for which data will be extracted.
    public func match(regex: NSRegularExpression, namedGroups: [String]) -> [String: String]? {
        let range = NSRange(self.startIndex..<self.endIndex, in: self)

        guard let match = regex.firstMatch(in: self, options: [], range: range) else {
            return nil
        }

        var groupsAndValues = [String: String]()

        for component in namedGroups {
            let nsrange = match.range(withName: component)
            if nsrange.location != NSNotFound, let range = Range(nsrange, in: self) {
                groupsAndValues[component] = String(self[range])
            }
        }

        return groupsAndValues
    }
}

// MARK: - User Defaults

public extension UserDefaults {

    enum UserDefaultsError: Error {
        case typeMismatch
    }

    /// Returns a typed object for `key`, if it exists.
    ///
    /// - Parameters:
    ///   - type: The type of the object to return.
    ///   - key: The key for the object.
    /// - Returns: The object, if it exists in the user defaults. Otherwise `nil`.
    /// - Throws: `UserDefaultsError.typeMismatch` if you passed in the wrong type `T`.
    func object<T>(type: T.Type, forKey key: String) throws -> T? {
        guard let obj = object(forKey: key) else {
            return nil
        }

        if let typedObj = obj as? T {
            return typedObj
        }
        else {
            throw UserDefaultsError.typeMismatch
        }
    }

    /// A simple way to check if this object contains a value for `key`.
    ///
    /// - Parameter key: The key to check if a value exists for.
    /// - Returns: `true` if the value exists, and `false` if it does not.
    func contains(key: String) -> Bool {
        return object(forKey: key) != nil
    }

    /// Decodes arrays of `Decodable` objects stored in user defaults.
    ///
    /// - Parameter type: the type of the object to be decoded. For example, `Bookmark.self` or `[Bookmark].self`.
    /// - Parameter key: The user defaults key that corresponds to the data type.
    /// - Returns: An object of type `T`.
    ///
    /// - throws: An error if any value throws an error during decoding.
    func decodeUserDefaultsObjects<T>(type: T.Type, key: String) throws -> T? where T: Decodable {
        guard let data = try object(type: Data.self, forKey: key) else {
            return nil
        }

        return try PropertyListDecoder().decode(T.self, from: data)
    }

    /// Encodes an `Encodable` object and stores it in user defaults.
    /// - Parameter object: An `Encodable` object. For example, a `Bookmark` or `[Bookmark]`.
    /// - Parameter key: The user defaults key that corresponds to the data being saved.
    func encodeUserDefaultsObjects<T>(_ object: T, key: String) throws where T: Encodable {
        let encoded = try PropertyListEncoder().encode(object)
        set(encoded, forKey: key)
    }
}

// MARK: - URL

public extension URL {
    init?(phoneNumber: String) {
        self.init(string: "tel:\(phoneNumber)")
    }

    /// `true` when the URL uses an `http` or `https` scheme (case-insensitive),
    /// matching the schemes accepted by `SFSafariViewController`.
    var isHTTPOrHTTPS: Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// `true` when the URL uses a scheme that must never be forwarded from untrusted
    /// external content to `UIApplication.open(_:)` (`javascript:`, `data:`, missing
    /// scheme, or this app's own deep-link scheme).
    var isBlockedExternalURL: Bool {
        guard let scheme = scheme?.lowercased() else { return true }
        if scheme == "javascript" || scheme == "data" { return true }
        if let own = Bundle.main.extensionURLScheme?.lowercased(), scheme == own { return true }
        return false
    }
}

// MARK: - URLComponents

extension URLComponents {
    /// Adds `appendedPath` to the `path` property.
    /// For example, if you have path `/api/`, calling `appendPath("foo")` will result in the `path`
    /// equaling `/api/foo`.
    /// - Parameter appendedPath: The path value to append to the receiver.
    mutating func appendPath(_ appendedPath: String) {
        if path.hasSuffix("/") && appendedPath.hasPrefix("/") {
            path = [path, appendedPath].joined(separator: "")
        }
        else {
            path = [path, appendedPath].joined(separator: "/")
        }

        path = path.replacingOccurrences(of: "//", with: "/")
    }
}

public extension URLComponents {
    /// Returns the first `URLQueryItem` with a name matching `name`.
    /// - Parameter name: The query item name to match.
    func queryItem(named name: String) -> URLQueryItem? {
        guard let queryItems = queryItems else {
            return nil
        }

        return queryItems.filter { $0.name == name }.first
    }
}

// MARK: - UUID

public extension UUID {
    init?(optionalUUIDString: String?) {
        guard let optionalUUIDString = optionalUUIDString else { return nil }
        self.init(uuidString: optionalUUIDString)
    }
}

// MARK: - Timer

public extension Timer {
    /// Schedules a timer on the current (main) run loop whose block runs on the
    /// main actor.
    ///
    /// Timers scheduled from the main actor fire on the main thread, so entering
    /// the actor with `MainActor.assumeIsolated` is safe; this wrapper carries
    /// that contract once so call sites can pass a plain `@MainActor` closure.
    @MainActor
    @discardableResult
    static func scheduledMainActorTimer(withTimeInterval interval: TimeInterval, repeats: Bool, block: @escaping @MainActor () -> Void) -> Timer {
        scheduledTimer(withTimeInterval: interval, repeats: repeats) { _ in
            MainActor.assumeIsolated(block)
        }
    }
}
