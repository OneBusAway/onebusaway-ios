//
//  AgencyAlert.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

/// A wrapper around a Protocol Buffer alert object. ProtoBuf is somewhat unpleasant to use directly,
/// and so this class offers some Swifty niceties on top of its jank.
///
/// Every instance property is set in `init` and never mutated, and static state
/// (`warnedCorruptAlertIDs`, plus the debug-only test observer) is synchronized via `Mutex`,
/// which makes the `@unchecked Sendable` conformance sound (`@unchecked` only because
/// NSObject is not Sendable).
public final class AgencyAlert: NSObject, Identifiable, @unchecked Sendable {
    private let alert: TransitRealtime_Alert
    public let id: String

    /// Alert IDs that have already logged a corrupt active-period warning.
    /// Guards the once-per-alert log in `warnCorruptPeriod(period:)`.
    private static let warnedCorruptAlertIDs = Mutex<Set<String>>([])

    #if DEBUG
    private static let corruptWarningObserver = Mutex<(@Sendable (String) -> Void)?>(nil)

    /// Test-only observer notified when `warnCorruptPeriod(period:)` emits a
    /// warning for an alert ID.
    static var onCorruptWarningForTesting: (@Sendable (String) -> Void)? {
        get { corruptWarningObserver.withLock { $0 } }
        set { corruptWarningObserver.withLock { $0 = newValue } }
    }
    #endif

    public var affectedRouteIDs: [RouteID] {
        Array(Set(alert.informedEntity.compactMap { $0.hasRouteID && !$0.routeID.isEmpty ? $0.routeID : nil })).sorted()
    }

    public var affectedStopIDs: [StopID] {
        Array(Set(alert.informedEntity.compactMap { $0.hasStopID && !$0.stopID.isEmpty ? $0.stopID : nil })).sorted()
    }

    /// Entity selectors with agency prefixes restored from the selector's `agencyID`
    /// (or the alert's `agencyID` if the selector omits one). The OneBusAway server's
    /// alerts feed strips agency prefixes via `ServiceAlertBuilderHelper.normalizeId`,
    /// and raw IDs may contain underscores, so no underscore heuristic is used.
    var watchEntitySelectors: [WatchServiceAlertSelector] {
        var seen = Set<WatchServiceAlertSelector>()
        var result: [WatchServiceAlertSelector] = []
        for entity in alert.informedEntity {
            let effectiveAgency = (entity.hasAgencyID && !entity.agencyID.isEmpty) ? entity.agencyID : agencyID
            let routeID: RouteID? = (entity.hasRouteID && !entity.routeID.isEmpty)
                ? (effectiveAgency.isEmpty ? entity.routeID : "\(effectiveAgency)_\(entity.routeID)")
                : nil
            let stopID: StopID? = (entity.hasStopID && !entity.stopID.isEmpty)
                ? (effectiveAgency.isEmpty ? entity.stopID : "\(effectiveAgency)_\(entity.stopID)")
                : nil
            guard routeID != nil || stopID != nil else { continue }
            let selector = WatchServiceAlertSelector(routeID: routeID, stopID: stopID)
            if seen.insert(selector).inserted {
                result.append(selector)
            }
        }
        return result
    }

    public var watchSeverity: WatchServiceAlertSeverity {
        guard alert.hasSeverityLevel else { return .info }
        switch alert.severityLevel {
        case .severe:
            return .severe
        case .warning:
            return .warning
        default:
            return .info
        }
    }

    public var isHighSeverity: Bool {
        guard alert.hasSeverityLevel else {
            return false
        }

        return alert.severityLevel == .severe || alert.severityLevel == .warning
    }

    // MARK: - Agency

    public let agencyID: String

    /// Per GTFS Realtime `EntitySelector`, fields within a single selector combine
    /// with logical AND. A selector scopes the alert to the whole agency (or
    /// region when `agencyID` is empty) only when no narrower qualifier
    /// (`routeID`, `routeType`, `trip`, `stopID`, `directionID`) restricts it.
    private static func isAgencyWideSelector(_ selector: TransitRealtime_EntitySelector) -> Bool {
        selector.hasAgencyID
            && !selector.hasRouteID
            && !selector.hasRouteType
            && !selector.hasTrip
            && !selector.hasStopID
            && !selector.hasDirectionID
    }

    private static func findAgencyInList(
        list: [TransitRealtime_EntitySelector],
        matching predicate: (String) -> Bool = { _ in true }
    ) -> TransitRealtime_EntitySelector? {
        if let unrestrictedMatch = list.first(where: { isAgencyWideSelector($0) && predicate($0.agencyID) }) {
            return unrestrictedMatch
        }
        if let scopedMatch = list.first(where: { $0.hasAgencyID && predicate($0.agencyID) }) {
            return scopedMatch
        }
        if let unrestrictedAny = list.first(where: isAgencyWideSelector) {
            return unrestrictedAny
        }
        return list.first { $0.hasAgencyID }
    }

    /// The agency this alert applies to, or `nil` for a region-wide alert.
    public let agency: AgencyWithCoverage?

    /// `true` when this alert applies to the whole region rather than a single agency.
    public var isRegionWide: Bool { agency == nil }

    /// The feed's route IDs come without their agency (`2LINE` for the 2 Line), so
    /// each gets its entity's agency, or the alert's, to make the full OBA ID.
    public var informedRouteIDs: Set<RouteID> {
        Set(alert.informedEntity.compactMap { entity -> RouteID? in
            guard entity.hasRouteID, !entity.routeID.isEmpty else { return nil }
            let entityAgencyID = entity.hasAgencyID && !entity.agencyID.isEmpty ? entity.agencyID : agencyID
            return entityAgencyID.isEmpty ? entity.routeID : "\(entityAgencyID)_\(entity.routeID)"
        })
    }

    // MARK: - Localized Content Accessors

    public func title(preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        resolveTitle(preferredLanguages: preferredLanguages, fallbackLocale: nil)
    }

    public func title(forLocale locale: Locale) -> String? {
        resolveTitle(preferredLanguages: Locale.preferredLanguages, fallbackLocale: locale)
    }

    public func title(forLocale locale: Locale, preferredLanguages: [String]) -> String? {
        resolveTitle(preferredLanguages: preferredLanguages, fallbackLocale: locale)
    }

    public func body(preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        resolveBody(preferredLanguages: preferredLanguages, fallbackLocale: nil)
    }

    public func body(forLocale locale: Locale) -> String? {
        resolveBody(preferredLanguages: Locale.preferredLanguages, fallbackLocale: locale)
    }

    public func body(forLocale locale: Locale, preferredLanguages: [String]) -> String? {
        resolveBody(preferredLanguages: preferredLanguages, fallbackLocale: locale)
    }

    public func spokenTitle(forLocale locale: Locale) -> String? {
        spokenText(alert.ttsHeaderText, for: alert.headerText, locale: locale)
    }

    public func spokenBody(forLocale locale: Locale) -> String? {
        spokenText(alert.ttsDescriptionText, for: alert.descriptionText, locale: locale)
    }

    private func spokenText(
        _ speech: TransitRealtime_TranslatedString,
        for display: TransitRealtime_TranslatedString,
        locale: Locale
    ) -> String? {
        guard !speech.translation.isEmpty else { return nil }
        let preferences = candidateLanguages(preferredLanguages: Locale.preferredLanguages, fallbackLocale: locale)
        guard let selected = localizedEntry(preferredLanguages: preferences, from: display.translation) else { return nil }
        let language = Locale.Language(identifier: selected.language)
        let candidates = speech.translation.filter { entry in
            guard !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if selected.language.isEmpty || entry.language.isEmpty { return selected.language == entry.language }
            let spoken = Locale.Language(identifier: entry.language)
            return spoken.languageCode == language.languageCode && spoken.script == language.script
        }
        return translation(preferredLanguages: [selected.language], from: candidates)
    }

    public func url(preferredLanguages: [String] = Locale.preferredLanguages) -> URL? {
        resolveURL(preferredLanguages: preferredLanguages, fallbackLocale: nil)
    }

    public func url(forLocale locale: Locale) -> URL? {
        resolveURL(preferredLanguages: Locale.preferredLanguages, fallbackLocale: locale)
    }

    public func url(forLocale locale: Locale, preferredLanguages: [String]) -> URL? {
        resolveURL(preferredLanguages: preferredLanguages, fallbackLocale: locale)
    }

    private func candidateLanguages(preferredLanguages: [String], fallbackLocale: Locale?) -> [String] {
        var languages: [String] = []
        for lang in preferredLanguages {
            let trimmed = lang.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !languages.contains(trimmed) {
                languages.append(trimmed)
            }
        }
        if let fallbackLocale {
            let fullTag = fallbackLocale.identifier.replacingOccurrences(of: "_", with: "-")
            if !fullTag.isEmpty && !languages.contains(fullTag) {
                languages.append(fullTag)
            }
            if let code = fallbackLocale.language.languageCode?.identifier, !code.isEmpty && !languages.contains(code) {
                languages.append(code)
            }
        }
        return languages
    }

    private let defaultLanguageCode = "en"

    // MARK: - Initialization

    public convenience init(feedEntity: TransitRealtime_FeedEntity, agencies: [AgencyWithCoverage]) throws {
        let entity = feedEntity.alert.informedEntity
        let knownAgencyIDs = Set(agencies.map(\.agencyID))
        guard
            let gtfsAgency = AgencyAlert.findAgencyInList(list: entity, matching: {
                $0.isEmpty || knownAgencyIDs.contains($0)
            }),
            gtfsAgency.hasAgencyID
        else {
            throw AlertError.invalidAlert
        }

        let selectedAgency = agencies.first { $0.agencyID == gtfsAgency.agencyID }

        // Obaco marks region-wide alerts — ones that apply to every agency in the
        // region rather than to one in particular — with an empty agency ID.
        guard selectedAgency != nil || gtfsAgency.agencyID.isEmpty else {
            throw AlertError.unknownAgency
        }

        try self.init(feedEntity: feedEntity, agency: selectedAgency)
    }

    public init(feedEntity: TransitRealtime_FeedEntity, agency: AgencyWithCoverage?) throws {
        let entity = feedEntity.alert.informedEntity
        let targetAgencyID = agency?.agencyID ?? ""
        guard
            feedEntity.hasAlert,
            AgencyAlert.isAgencyWideAlert(alert: feedEntity.alert),
            let gtfsAgency = AgencyAlert.findAgencyInList(list: entity, matching: { $0 == targetAgencyID }),
            gtfsAgency.hasAgencyID,
            // A region-wide alert (no agency) must carry the empty agency ID Obaco
            // uses to mark it; an agency-specific alert's ID must match its agency.
            agency == nil ? gtfsAgency.agencyID.isEmpty : gtfsAgency.agencyID == agency?.agencyID
        else {
            throw AlertError.invalidAlert
        }
        alert = feedEntity.alert
        id = feedEntity.id
        agencyID = gtfsAgency.agencyID
        self.agency = agency
    }

    /// Serializes the underlying GTFS-RT `FeedEntity` to protobuf bytes for local caching.
    func serializedFeedEntityData() throws -> Data {
        var entity = TransitRealtime_FeedEntity()
        entity.id = id
        entity.alert = alert
        return try entity.serializedData()
    }

    // MARK: - Equality and Hashing

    public override func isEqual(_ object: Any?) -> Bool {
        guard let rhs = object as? AgencyAlert else { return false }
        return alert == rhs.alert &&
               id == rhs.id &&
               agencyID == rhs.agencyID &&
               agency == rhs.agency
    }

    override public var hash: Int {
        var hasher = Hasher()
        hasher.combine(alert)
        hasher.combine(id)
        hasher.combine(agencyID)
        hasher.combine(agency)
        return hasher.finalize()
    }

    override public var debugDescription: String {
        let desc = super.debugDescription
        let props: [String: Any] = ["id": id as Any, "agencyID": agencyID as Any, "agency": (agency?.agency.name ?? "(nil)") as Any]
        return "\(desc) \(props)"
    }
}

// MARK: - Errors

extension AgencyAlert {
    enum AlertError: Error {
        case invalidAlert, unknownAgency
    }
}

// MARK: - Timeframes

extension AgencyAlert {
    public var startDate: Date? {
        guard
            let period = alert.activePeriod.first,
            period.hasStart
            else {
                return nil
        }

        return Date(timeIntervalSince1970: TimeInterval(period.start))
    }

    public var endDate: Date? {
        guard
            let period = alert.activePeriod.first,
            period.hasEnd
            else {
                return nil
        }

        return Date(timeIntervalSince1970: TimeInterval(period.end))
    }

    /// Whether this alert has at least one `active_period` entry.
    public var hasActivePeriod: Bool {
        !alert.activePeriod.isEmpty
    }

    /// Whether this alert is active at the given date.
    ///
    /// An alert with **no** active periods is treated as always active, per the
    /// GTFS-RT spec: "If this field is not provided, the alert will be shown as
    /// long as it appears in the feed."
    ///
    /// Each active period follows GTFS-RT `TimeRange` half-open semantics
    /// (`[start, end)`): inclusive of `start` and exclusive of an explicitly
    /// present positive `end`. An omitted `end` or `end == 0` is treated as
    /// unbounded, matching feeds that encode "no end" as `0`. Any period with
    /// inverted bounds (`start > end` when `end > 0`) logs a warning (once per
    /// alert ID) and is treated as inactive without forming a `ClosedRange`.
    ///
    /// - Parameter date: The point in time to test against. Defaults to `now`.
    /// - Returns: `true` when at least one active period covers `date`, or when
    ///   the alert has no active periods at all.
    public func isActive(at date: Date = Date()) -> Bool {
        // No active periods ⇒ always active (GTFS-RT spec).
        guard !alert.activePeriod.isEmpty else { return true }

        return alert.activePeriod.contains { period in
            guard let bounds = normalizedBounds(for: period, logCorrupt: true) else {
                return false
            }
            return Self.isDate(date, within: bounds)
        }
    }

    /// Returns the most recent explicit start date among active periods
    /// covering `date`.
    func activeStartDate(at date: Date = Date()) -> Date? {
        latestStartDate { Self.isDate(date, within: $0) }
    }

    /// All valid normalized active periods in GTFS-RT order, treating `start <= 0`
    /// and `end <= 0` as unbounded and dropping inverted intervals.
    var normalizedActivePeriods: [(start: Date?, end: Date?)] {
        alert.activePeriod.compactMap { period in
            let start: Date? = (period.hasStart && period.start > 0)
                ? Date(timeIntervalSince1970: TimeInterval(period.start))
                : nil
            let end: Date? = (period.hasEnd && period.end > 0)
                ? Date(timeIntervalSince1970: TimeInterval(period.end))
                : nil
            if let start, let end, start > end {
                return nil
            }
            return (start, end)
        }
    }

    /// Returns the start date used to order this alert chronologically.
    ///
    /// Prefers the latest start date among periods currently active at `date`,
    /// falling back to the latest valid (non-inverted) explicit start date
    /// across all active periods.
    func sortStartDate(asOf date: Date = Date()) -> Date? {
        activeStartDate(at: date) ?? latestStartDate { _ in true }
    }

    private func latestStartDate(where predicate: ((start: Date, end: Date?)) -> Bool) -> Date? {
        alert.activePeriod.compactMap { period -> Date? in
            guard
                period.hasStart,
                let bounds = normalizedBounds(for: period, logCorrupt: false),
                predicate(bounds)
            else {
                return nil
            }
            return bounds.start
        }.max()
    }

    private func normalizedBounds(
        for period: TransitRealtime_TimeRange,
        logCorrupt: Bool
    ) -> (start: Date, end: Date?)? {
        let start = period.hasStart
            ? Date(timeIntervalSince1970: TimeInterval(period.start))
            : Date.distantPast

        // Some GTFS-RT producers serialize `end = 0` to mean "no end" rather
        // than omitting the field; treat `0` as unbounded so live alerts are
        // not hidden as having ended at the Unix epoch.
        let end: Date? = (period.hasEnd && period.end > 0)
            ? Date(timeIntervalSince1970: TimeInterval(period.end))
            : nil

        if let end, start > end {
            if logCorrupt {
                warnCorruptPeriod(period: period)
            }
            return nil
        }

        return (start, end)
    }

    /// Logs the corrupt-period warning for this alert only the first time an
    /// alert ID is seen, so repeated calls don't spam the log on every map
    /// refresh.
    private func warnCorruptPeriod(period: TransitRealtime_TimeRange) {
        let isNewWarning = Self.warnedCorruptAlertIDs.withLock { $0.insert(id).inserted }
        guard isNewWarning else {
            return
        }

        #if DEBUG
        Self.onCorruptWarningForTesting?(id)
        #endif

        Logger.warn(
            "AgencyAlert \(id): corrupt active period (start \(period.start) > end \(period.end)); treating as inactive."
        )
    }

    private static func isDate(_ date: Date, within bounds: (start: Date, end: Date?)) -> Bool {
        guard date >= bounds.start else {
            return false
        }
        if let end = bounds.end {
            // GTFS-RT TimeRange is active when start <= t < end.
            return date < end
        }
        return true
    }

    /// Every valid period, read the way `isActive(at:)` reads them: a missing or
    /// zero start or end is open, and an inverted period is left out.
    public var activePeriods: [TransitAlertActivePeriod] {
        alert.activePeriod.compactMap { period in
            guard let bounds = normalizedBounds(for: period, logCorrupt: false) else { return nil }
            let start = bounds.start.timeIntervalSince1970 > 0 ? bounds.start : nil
            return TransitAlertActivePeriod(start: start, end: bounds.end)
        }
    }
}

// MARK: - Translated Text

extension AgencyAlert {
    private func languageCode(from identifier: String) -> String {
        Locale(identifier: identifier).language.languageCode?.identifier.lowercased() ?? identifier.lowercased()
    }

    private func resolveURL(preferredLanguages: [String], fallbackLocale: Locale?) -> URL? {
        guard
            alert.hasURL,
            let urlString = translation(
                preferredLanguages: candidateLanguages(preferredLanguages: preferredLanguages, fallbackLocale: fallbackLocale),
                from: alert.url.translation
            )
        else {
            return nil
        }

        return URL(string: urlString)
    }

    private func resolveTitle(preferredLanguages: [String], fallbackLocale: Locale?) -> String? {
        guard alert.hasHeaderText else {
            return nil
        }

        return translation(
            preferredLanguages: candidateLanguages(preferredLanguages: preferredLanguages, fallbackLocale: fallbackLocale),
            from: alert.headerText.translation
        )
    }

    private func resolveBody(preferredLanguages: [String], fallbackLocale: Locale?) -> String? {
        guard alert.hasDescriptionText else {
            return nil
        }

        return translation(
            preferredLanguages: candidateLanguages(preferredLanguages: preferredLanguages, fallbackLocale: fallbackLocale),
            from: alert.descriptionText.translation
        )
    }

    fileprivate func url(language: String) -> URL? {
        resolveURL(preferredLanguages: [language], fallbackLocale: nil)
    }

    fileprivate func title(language: String) -> String? {
        resolveTitle(preferredLanguages: [language], fallbackLocale: nil)
    }

    fileprivate func body(language: String) -> String? {
        resolveBody(preferredLanguages: [language], fallbackLocale: nil)
    }

    // A linear scan over the stored protobuf (translation lists hold a handful
    // of entries at most): pure reads of immutable `let` state, so there is
    // nothing to cache or synchronize.
    private func translation(
        preferredLanguages: [String],
        from translations: [TransitRealtime_TranslatedString.Translation]
    ) -> String? {
        localizedEntry(preferredLanguages: preferredLanguages, from: translations)?.text
    }

    private func localizedEntry(
        preferredLanguages: [String],
        from translations: [TransitRealtime_TranslatedString.Translation]
    ) -> TransitRealtime_TranslatedString.Translation? {
        guard !translations.isEmpty else { return nil }

        let normalizedLangs = preferredLanguages.map { $0.replacingOccurrences(of: "_", with: "-") }

        // 1. Language matching using Bundle.preferredLocalizations.
        // Evaluates preferred languages in priority order, matching exact tags as well as dialect
        // and script fallbacks (e.g. "es-MX" -> "es", "zh-Hant-TW" -> "zh-Hant").
        let availableLangs = translations.map { $0.language.replacingOccurrences(of: "_", with: "-") }
        let matchedLangs = Bundle.preferredLocalizations(from: availableLangs, forPreferences: normalizedLangs)
        for matched in matchedLangs {
            if let match = translations.first(where: {
                $0.language.replacingOccurrences(of: "_", with: "-").caseInsensitiveCompare(matched) == .orderedSame
            }) {
                return match
            }
        }

        // Steps 2-4 are a safety net. `availableLangs` is never empty here, and
        // `Bundle.preferredLocalizations` returns one of its entries even when no
        // preferred language matches (or `normalizedLangs` is empty), so step 1
        // returns before reaching them.

        // 2. Base language identifier fallback (e.g. "es", "fr", "zh") across preferred languages in order
        for pref in normalizedLangs {
            let prefCode = languageCode(from: pref)
            guard !prefCode.isEmpty else { continue }
            if let match = translations.first(where: {
                let transCode = languageCode(from: $0.language)
                return !transCode.isEmpty && transCode == prefCode
            }) {
                return match
            }
        }

        // 3. Fall back to English ("en")
        if let exactEn = translations.first(where: {
            $0.language.caseInsensitiveCompare(defaultLanguageCode) == .orderedSame ||
            languageCode(from: $0.language) == defaultLanguageCode
        }) {
            return exactEn
        }

        // 4. Fall back to raw / first translation
        return translations.first
    }
}

// MARK: - Static Helpers

extension AgencyAlert {
    public static func isAgencyWideAlert(alert: TransitRealtime_Alert) -> Bool {
        for sel in alert.informedEntity where sel.hasAgencyID {
            return true
        }

        return false
    }

    /// Whether this alert applies to the given stop.
    ///
    /// Per GTFS Realtime `EntitySelector`, multiple selectors in `informedEntity`
    /// combine with logical OR, while fields within a single selector combine
    /// with logical AND. An unrestricted selector applies agency-wide (or
    /// region-wide when `agencyID` is empty), whereas narrowed selectors must
    /// match every specifier they carry against the stop.
    public func applies(to stop: Stop) -> Bool {
        alert.informedEntity.contains { selectorApplies($0, to: stop) }
    }

    private func selectorApplies(_ selector: TransitRealtime_EntitySelector, to stop: Stop) -> Bool {
        guard selector.hasAgencyID
            || selector.hasRouteID
            || selector.hasRouteType
            || selector.hasTrip
            || selector.hasStopID
            || selector.hasDirectionID
        else {
            return false
        }

        if Self.isAgencyWideSelector(selector) {
            return matchesAgency(selector.agencyID, stop: stop)
        }

        // Stop doesn't expose trip membership or GTFS direction_id, so a selector
        // narrowed by trip or directionID cannot match a stop generically.
        if selector.hasTrip || selector.hasDirectionID {
            return false
        }

        if selector.hasAgencyID && !matchesAgency(selector.agencyID, stop: stop) {
            return false
        }

        let selectorAgency = selector.hasAgencyID ? selector.agencyID : nil
        if selector.hasStopID && !Self.matchesEntityID(stop.id, selectorID: selector.stopID, agencyID: selectorAgency) {
            return false
        }

        if selector.hasRouteID || selector.hasRouteType {
            return matchesRouteSpecifiers(selector, stop: stop)
        }

        return true
    }

    private func matchesAgency(_ candidateAgencyID: String, stop: Stop) -> Bool {
        if candidateAgencyID.isEmpty { return true }
        if let routes = stop.routes, !routes.isEmpty {
            return routes.contains { $0.agencyID == candidateAgencyID || $0.agency?.id == candidateAgencyID }
                || stop.routeIDs.contains { $0.hasPrefix("\(candidateAgencyID)_") }
        }
        return stop.id.hasPrefix("\(candidateAgencyID)_")
            || stop.routeIDs.contains { $0.hasPrefix("\(candidateAgencyID)_") }
    }

    private func matchesRouteSpecifiers(_ selector: TransitRealtime_EntitySelector, stop: Stop) -> Bool {
        let selectorAgency = selector.hasAgencyID ? selector.agencyID : nil

        if let routes = stop.routes, !routes.isEmpty {
            let matchedLoadedRoute = routes.contains { route in
                if let selectorAgency, !selectorAgency.isEmpty {
                    let agencyMatches = route.agencyID == selectorAgency || route.agency?.id == selectorAgency
                    if !agencyMatches { return false }
                }
                if selector.hasRouteID && !Self.matchesEntityID(route.id, selectorID: selector.routeID, agencyID: selectorAgency) {
                    return false
                }
                if selector.hasRouteType && Int32(route.routeType.rawValue) != selector.routeType {
                    return false
                }
                return true
            }
            if matchedLoadedRoute { return true }
        }

        // Also check `stop.routeIDs` when `routeType` isn't constrained, because
        // `references.routes` may be absent or only partially loaded for the stop.
        if selector.hasRouteID && !selector.hasRouteType {
            return stop.routeIDs.contains { routeID in
                if let selectorAgency, !selectorAgency.isEmpty,
                   routeID.contains("_"),
                   !routeID.hasPrefix("\(selectorAgency)_") {
                    return false
                }
                return Self.matchesEntityID(routeID, selectorID: selector.routeID, agencyID: selectorAgency)
            }
        }

        return false
    }

    /// Matches an OBA-prefixed app identifier (e.g. `"1_100223"`) against a
    /// GTFS-RT selector identifier that the server often sends unprefixed (`"100223"`).
    /// When the selector omits `agency_id`, matching falls back to the local ID
    /// segment after the first `_`, so an unprefixed ID like `"100479"` matches
    /// across agencies (e.g. both `"1_100479"` and `"40_100479"`).
    private static func matchesEntityID(_ appID: String, selectorID: String, agencyID: String?) -> Bool {
        if appID == selectorID { return true }
        if let agencyID, !agencyID.isEmpty {
            return appID == "\(agencyID)_\(selectorID)"
        }
        guard let underscore = appID.firstIndex(of: "_") else { return false }
        return appID[appID.index(after: underscore)...] == selectorID
    }
}
