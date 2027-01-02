//
//  StopBoardComponents.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI

/// Portable complication family mirroring WidgetKit's Lock Screen accessory families
/// so `OBAKitCore` views can be rendered and tested directly.
public enum StopBoardFamily: Equatable, Hashable, CaseIterable, Sendable {
    case accessoryRectangular
    case accessoryCircular
    case accessoryInline
}

/// Portable rendering mode mirroring WidgetKit's `WidgetRenderingMode` for
/// Lock Screen tinting and Always-On (`isLuminanceReduced`) rendering adaptation.
public enum StopBoardRenderingMode: Equatable, Hashable, CaseIterable, Sendable {
    case fullColor
    case accented
    case vibrant
}

/// A single upcoming departure formatted for the configurable multi-route & offline
/// Lock Screen stop board accessory widget.
public struct StopBoardDepartureItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let routeName: String
    public let headsign: String?
    public let departureDate: Date
    public let countdownText: String
    public let clockTimeText: String
    public let scheduleStatus: ScheduleStatus
    public let isRealTime: Bool
    public let accessibilityLabel: String

    public init(
        id: String,
        routeName: String,
        headsign: String?,
        departureDate: Date,
        countdownText: String,
        clockTimeText: String,
        scheduleStatus: ScheduleStatus,
        isRealTime: Bool,
        accessibilityLabel: String
    ) {
        self.id = id
        self.routeName = routeName
        self.headsign = headsign
        self.departureDate = departureDate
        self.countdownText = countdownText
        self.clockTimeText = clockTimeText
        self.scheduleStatus = scheduleStatus
        self.isRealTime = isRealTime
        self.accessibilityLabel = accessibilityLabel
    }

    public init(arrivalDeparture: ArrivalDeparture, formatters: Formatters, now: Date) {
        let route = arrivalDeparture.routeShortName
        let headsign = arrivalDeparture.tripHeadsign
        let departureDate = arrivalDeparture.departureDate
        let countdown = Self.countdownSnapshot(for: departureDate, at: now, locale: formatters.locale)
        let clock = formatters.formattedClockTime(departureDate)
        let minutes = Int(floor(departureDate.timeIntervalSince(now) / 60.0))
        let temporalState = Self.temporalState(forMinutes: minutes)
        let explanation = formatters.explanationForArrivalDeparture(
            tempuraState: temporalState,
            arrivalDepartureStatus: .departing,
            arrivalDepartureMinutes: minutes
        )
        let deviation = formatters.deviationLabel(
            scheduleStatus: arrivalDeparture.scheduleStatus,
            temporalState: temporalState,
            arrivalDepartureStatus: .departing,
            scheduleDeviation: arrivalDeparture.deviationFromScheduleInMinutes
        )

        self.init(
            id: "\(arrivalDeparture.tripID)-\(Int64(departureDate.timeIntervalSince1970))",
            routeName: route,
            headsign: headsign,
            departureDate: departureDate,
            countdownText: countdown,
            clockTimeText: clock,
            scheduleStatus: arrivalDeparture.scheduleStatus,
            isRealTime: arrivalDeparture.predicted,
            accessibilityLabel: "\(arrivalDeparture.routeAndHeadsign), \(explanation), \(deviation)"
        )
    }

    public init(scheduledDeparture: ScheduledDeparture, formatters: Formatters, now: Date) {
        let routeName = scheduledDeparture.route?.shortName ?? scheduledDeparture.routeID
        let minutes = scheduledDeparture.minutes(from: now)
        let temporalState = Self.temporalState(forMinutes: minutes)
        let countdown = Self.countdownSnapshot(for: scheduledDeparture.date, at: now, locale: formatters.locale)
        let clock = formatters.timeFormatter.string(from: scheduledDeparture.date)
        let explanation = formatters.explanationForArrivalDeparture(
            tempuraState: temporalState,
            arrivalDepartureStatus: .departing,
            arrivalDepartureMinutes: minutes
        )

        self.init(
            id: "\(scheduledDeparture.tripID)-\(Int64(scheduledDeparture.date.timeIntervalSince1970))",
            routeName: routeName,
            headsign: scheduledDeparture.tripHeadsign,
            departureDate: scheduledDeparture.date,
            countdownText: countdown,
            clockTimeText: clock,
            scheduleStatus: .unknown,
            isRealTime: false,
            accessibilityLabel: "\(routeName) \(scheduledDeparture.tripHeadsign), \(explanation), \(Strings.scheduledNotRealTime)"
        )
    }

    /// `true` when less than a full minute remains before departure (shown as "NOW").
    public func isArrivingNow(at now: Date) -> Bool {
        departureDate.timeIntervalSince(now) < 60.0
    }

    /// Static countdown string for dimmed Always-On rendering and the final `"NOW"` minute,
    /// using `TickingCountdownText.snapshot` to stay aligned with `ComplicationPresentation`.
    public func countdownSnapshot(at now: Date, locale: Locale) -> String {
        Self.countdownSnapshot(for: departureDate, at: now, locale: locale)
    }

    public static func countdownSnapshot(for departureDate: Date, at now: Date, locale: Locale) -> String {
        if departureDate.timeIntervalSince(now) < 60.0 {
            return TripCountdownFormatStyle(departure: departureDate, locale: locale).format(now)
        }
        return TickingCountdownText.snapshot(departure: departureDate, now: now, locale: locale)
    }

    private static func temporalState(forMinutes minutes: Int) -> TemporalState {
        if minutes < 0 {
            return .past
        } else if minutes == 0 {
            return .present
        } else {
            return .future
        }
    }
}

/// Resolution outcome for a Stop Board widget's configured bookmark.
public enum StopBoardBookmarkResolution: Equatable, Sendable {
    case resolved(BookmarkSnapshot)
    /// A specific bookmark ID was chosen, but it no longer exists in the active region.
    case missingSelection
    /// No bookmark was chosen and no favorited bookmark exists in the active region.
    case unavailable

    /// Resolves a configured `bookmarkID` (without falling back to the top favorite
    /// when an explicit selection is deleted or belongs to a different region), or uses
    /// the top favorite only when `bookmarkID == nil`.
    public static func resolve(
        bookmarkID: UUID?,
        allBookmarks: [BookmarkSnapshot],
        favoriteBookmarks: [BookmarkSnapshot],
        regionIdentifier: Int?
    ) -> StopBoardBookmarkResolution {
        guard let regionIdentifier else { return .unavailable }
        if let bookmarkID {
            if let selected = BookmarkControlCatalog.bookmarks(
                for: [bookmarkID],
                from: allBookmarks,
                regionIdentifier: regionIdentifier
            ).first {
                return .resolved(selected)
            }
            return .missingSelection
        }

        if let topFavorite = favoriteBookmarks.first {
            return .resolved(topFavorite)
        }
        return .unavailable
    }

    public static func resolve(
        bookmarkID: UUID?,
        allBookmarks: [Bookmark],
        favoriteBookmarks: [Bookmark],
        regionIdentifier: Int?
    ) -> StopBoardBookmarkResolution {
        resolve(
            bookmarkID: bookmarkID,
            allBookmarks: allBookmarks.map(BookmarkSnapshot.init),
            favoriteBookmarks: favoriteBookmarks.map(BookmarkSnapshot.init),
            regionIdentifier: regionIdentifier
        )
    }
}

/// Resolved presentation model for the Lock Screen Stop Board widget across
/// multi-route, single-route, empty, missing-selection, and offline saved timetable states.
public struct StopBoardPresentation: Equatable, Sendable {
    public let title: String
    public let departures: [StopBoardDepartureItem]
    public let fallbackMessage: String
    public let inlineEmptyText: String?
    public let isEmptyState: Bool
    public let isStale: Bool
    public let savedAt: Date?
    public let offlineAccessibilityLabel: String?

    public var primaryDeparture: StopBoardDepartureItem? {
        departures.first
    }

    /// True when the board surfaces departures across more than one route,
    /// switching `.accessoryRectangular` from a detailed single-route card to a compact multi-route board.
    public var isMultiRoute: Bool {
        Set(departures.prefix(2).map(\.routeName)).count > 1
    }

    /// Upcoming departures matching `primaryDeparture`'s route, used by the single-route
    /// rectangular layout so another route's departure time never appears under it.
    public var sameRouteUpcomingDepartures: [StopBoardDepartureItem] {
        guard let primary = primaryDeparture else { return [] }
        return Array(departures.dropFirst().filter { $0.routeName == primary.routeName }.prefix(2))
    }

    /// Additional queued departures beyond the primary arrival.
    public var additionalCount: Int {
        max(0, departures.count - 1)
    }

    /// Computes the fallback message when no departures are available to display.
    ///
    /// Matches `WidgetRowView` semantics: live empty responses report "No departures",
    /// whereas failed fetches and expired offline caches read as "Tap for more information",
    /// and a deleted/cross-region chosen bookmark prompts to choose a bookmark.
    public static func fallbackMessage(
        hasBookmark: Bool,
        isMissingSelection: Bool,
        hasLoadedDepartures: Bool,
        savedAt: Date?,
        noBookmarksMessage: String,
        chooseBookmarkMessage: String,
        noDataMessage: String,
        noDeparturesMessage: String
    ) -> String {
        if isMissingSelection {
            return chooseBookmarkMessage
        }
        guard hasBookmark else {
            return noBookmarksMessage
        }
        if hasLoadedDepartures && savedAt == nil {
            return noDeparturesMessage
        }
        return noDataMessage
    }

    /// Combined VoiceOver label for a complication family, including saved/offline context when stale.
    public func accessibilityLabel(for family: StopBoardFamily) -> String {
        let emptyLabel = (isEmptyState && title == fallbackMessage) ? title : "\(title), \(fallbackMessage)"
        let base: String
        switch family {
        case .accessoryRectangular:
            if let primary = primaryDeparture {
                base = "\(title), \(primary.accessibilityLabel)"
            } else {
                base = emptyLabel
            }
        case .accessoryCircular:
            base = primaryDeparture?.accessibilityLabel ?? emptyLabel
        case .accessoryInline:
            if let primary = primaryDeparture {
                base = primary.accessibilityLabel
            } else if isEmptyState, let inlineEmptyText {
                base = "\(title), \(inlineEmptyText)"
            } else {
                base = emptyLabel
            }
        }

        if isStale, let offlineAccessibilityLabel {
            return "\(base), \(offlineAccessibilityLabel)"
        }
        return base
    }

    /// Progress fraction (`0.0...1.0`) representing immediacy within a 30-minute wait horizon.
    public func progressFraction(at now: Date) -> Double {
        guard let primary = primaryDeparture else { return 0 }
        let secondsRemaining = max(0, primary.departureDate.timeIntervalSince(now))
        let horizon: TimeInterval = 30 * 60
        return max(0.05, min(1.0, 1.0 - (secondsRemaining / horizon)))
    }

    public init(
        title: String,
        departures: [StopBoardDepartureItem],
        fallbackMessage: String,
        inlineEmptyText: String? = nil,
        isEmptyState: Bool = false,
        isStale: Bool = false,
        savedAt: Date? = nil,
        offlineAccessibilityLabel: String? = nil
    ) {
        self.title = title
        self.departures = departures
        self.fallbackMessage = fallbackMessage
        self.inlineEmptyText = inlineEmptyText
        self.isEmptyState = isEmptyState
        self.isStale = isStale
        self.savedAt = savedAt
        self.offlineAccessibilityLabel = offlineAccessibilityLabel ?? (isStale ? Strings.offlineTitle : nil)
    }

    public init(
        bookmark: BookmarkSnapshot?,
        departures: [ArrivalDeparture]?,
        scheduledDepartures: [ScheduledDeparture]?,
        formatters: Formatters,
        now: Date,
        emptyTitle: String,
        fallbackMessage: String,
        inlineEmptyText: String? = nil,
        isStale: Bool = false,
        savedAt: Date? = nil
    ) {
        guard let bookmark else {
            self.init(
                title: emptyTitle,
                departures: [],
                fallbackMessage: fallbackMessage,
                inlineEmptyText: inlineEmptyText,
                isEmptyState: true,
                isStale: isStale,
                savedAt: savedAt,
                offlineAccessibilityLabel: Self.makeOfflineAccessibilityLabel(
                    isStale: isStale,
                    savedAt: savedAt,
                    formatters: formatters
                )
            )
            return
        }

        let liveItems = WidgetTimelinePlanner.boardableDepartures(departures ?? [], visibleAt: now)
            .sorted { $0.departureDate < $1.departureDate }
            .prefix(3)
            .map { StopBoardDepartureItem(arrivalDeparture: $0, formatters: formatters, now: now) }

        let resolvedItems: [StopBoardDepartureItem]
        let resolvedStale: Bool
        if !liveItems.isEmpty {
            resolvedItems = Array(liveItems)
            resolvedStale = isStale
        } else {
            let scheduledItems = (scheduledDepartures ?? [])
                .filter { $0.date > now }
                .sorted { $0.date < $1.date }
                .prefix(3)
                .map { StopBoardDepartureItem(scheduledDeparture: $0, formatters: formatters, now: now) }
            resolvedItems = Array(scheduledItems)
            resolvedStale = isStale || !resolvedItems.isEmpty
        }

        let resolvedOfflineLabel = Self.makeOfflineAccessibilityLabel(
            isStale: resolvedStale,
            savedAt: savedAt,
            formatters: formatters
        )

        self.init(
            title: bookmark.name,
            departures: resolvedItems,
            fallbackMessage: fallbackMessage,
            isEmptyState: false,
            isStale: resolvedStale,
            savedAt: savedAt,
            offlineAccessibilityLabel: resolvedOfflineLabel
        )
    }

    public init(
        bookmark: Bookmark,
        departures: [ArrivalDeparture]?,
        scheduledDepartures: [ScheduledDeparture]?,
        formatters: Formatters,
        now: Date,
        emptyTitle: String,
        fallbackMessage: String,
        inlineEmptyText: String? = nil,
        isStale: Bool = false,
        savedAt: Date? = nil
    ) {
        self.init(
            bookmark: bookmark.snapshot,
            departures: departures,
            scheduledDepartures: scheduledDepartures,
            formatters: formatters,
            now: now,
            emptyTitle: emptyTitle,
            fallbackMessage: fallbackMessage,
            inlineEmptyText: inlineEmptyText,
            isStale: isStale,
            savedAt: savedAt
        )
    }

    private static func makeOfflineAccessibilityLabel(
        isStale: Bool,
        savedAt: Date?,
        formatters: Formatters
    ) -> String? {
        guard isStale else { return nil }
        if let savedAt {
            let time = formatters.timeFormatter.string(from: savedAt)
            let fmt = OBALoc(
                "widget.offline_saved_fmt",
                value: "Offline, saved %@",
                comment: "Home screen widget header when the device is offline and the departures shown are the last ones the widget saved. The placeholder is the time they were saved, e.g. 'Offline, saved 8:42 AM'."
            )
            return String(format: fmt, time)
        }
        return Strings.offlineTitle
    }
}

/// Renders configurable Lock Screen Stop Board accessory layouts for a
/// resolved `StopBoardPresentation`, adapting to live vs. dimmed (`isLuminanceReduced`),
/// rendering mode, multi-route rows, and offline saved timetables.
public struct StopBoardContentView: View {
    public let presentation: StopBoardPresentation
    public let family: StopBoardFamily
    public let renderingMode: StopBoardRenderingMode
    public let referenceDate: Date
    public let statusColor: (ScheduleStatus) -> Color

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.locale) private var locale

    public init(
        presentation: StopBoardPresentation,
        family: StopBoardFamily,
        renderingMode: StopBoardRenderingMode = .fullColor,
        referenceDate: Date = Date(),
        statusColor: @escaping (ScheduleStatus) -> Color = { _ in .primary }
    ) {
        self.presentation = presentation
        self.family = family
        self.renderingMode = renderingMode
        self.referenceDate = referenceDate
        self.statusColor = statusColor
    }

    private var usesColorAccents: Bool {
        renderingMode == .fullColor && !isLuminanceReduced
    }

    private func resolvedAccent(for status: ScheduleStatus) -> Color {
        usesColorAccents ? statusColor(status) : .primary
    }

    public var body: some View {
        Group {
            switch family {
            case .accessoryRectangular:
                rectangularView
            case .accessoryCircular:
                circularView
            case .accessoryInline:
                inlineView
            }
        }
        .opacity(isLuminanceReduced ? 0.8 : 1.0)
    }

    // MARK: - Countdown Rendering (Live vs. Dimmed Always-On)

    @ViewBuilder
    private func countdownLabel(
        for item: StopBoardDepartureItem,
        font: Font,
        color: Color
    ) -> some View {
        if isLuminanceReduced || item.isArrivingNow(at: referenceDate) {
            Text(verbatim: item.countdownSnapshot(at: referenceDate, locale: locale))
                .font(font)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        } else {
            TickingCountdownText(
                departure: item.departureDate,
                font: font,
                color: color,
                accessibilityLabel: item.accessibilityLabel
            )
            .minimumScaleFactor(0.75)
        }
    }

    // MARK: - Accessory Rectangular

    @ViewBuilder
    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            rectangularHeader

            if presentation.isMultiRoute {
                ForEach(presentation.departures.prefix(2)) { item in
                    multiRouteRow(item)
                }
            } else if let primary = presentation.primaryDeparture {
                singleRouteBody(primary)
            } else if !presentation.isEmptyState || presentation.title != presentation.fallbackMessage {
                Text(presentation.fallbackMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var rectangularHeader: some View {
        HStack(spacing: 4) {
            Image(systemName: presentation.isStale ? "wifi.slash" : "mappin.and.ellipse")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(presentation.title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            presentation.isStale && presentation.offlineAccessibilityLabel != nil
                ? "\(presentation.title), \(presentation.offlineAccessibilityLabel!)"
                : presentation.title
        )
    }

    private func singleRouteBody(_ primary: StopBoardDepartureItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(primary.routeName)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let headsign = primary.headsign, !headsign.isEmpty {
                    Text(headsign)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text(primary.clockTimeText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 1) {
                countdownBadge(for: primary)

                let upcoming = presentation.sameRouteUpcomingDepartures.map {
                    $0.countdownSnapshot(at: referenceDate, locale: locale)
                }
                if !upcoming.isEmpty {
                    Text(upcoming.joined(separator: ", "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(primary.clockTimeText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityLabel(primary.accessibilityLabel)
    }

    private func multiRouteRow(_ item: StopBoardDepartureItem) -> some View {
        HStack(spacing: 4) {
            Text(item.routeName)
                .font(.caption.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let headsign = item.headsign, !headsign.isEmpty {
                Text(headsign)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 2)

            countdownBadge(for: item)
        }
        .accessibilityLabel(item.accessibilityLabel)
    }

    private func countdownBadge(for item: StopBoardDepartureItem) -> some View {
        let accent = resolvedAccent(for: item.scheduleStatus)
        return HStack(spacing: 2) {
            if differentiateWithoutColor {
                Image(systemName: item.scheduleStatus.differentiateWithoutColorGlyphName(isRealTime: item.isRealTime))
                    .font(.caption2)
                    .accessibilityHidden(true)
            } else if item.isRealTime && !isLuminanceReduced {
                RealtimeGlyph(isRealTime: true, color: accent, size: 8)
            }

            countdownLabel(
                for: item,
                font: .system(.callout, design: .rounded, weight: .bold),
                color: accent
            )
        }
        .foregroundStyle(accent)
        .padding(.horizontal, usesColorAccents ? 5 : 0)
        .padding(.vertical, usesColorAccents ? 1 : 0)
        .background {
            if usesColorAccents {
                Capsule()
                    .fill(accent.opacity(0.16))
            }
        }
    }

    // MARK: - Accessory Circular

    private var circularView: some View {
        let primary = presentation.primaryDeparture
        let accent = primary.map { resolvedAccent(for: $0.scheduleStatus) } ?? .secondary
        let ringTrim = primary != nil ? presentation.progressFraction(at: referenceDate) : 0

        return ZStack {
            Circle()
                .stroke(
                    AnyShapeStyle(.quaternary),
                    lineWidth: isLuminanceReduced ? 1.5 : 2.5
                )

            if primary != nil {
                Circle()
                    .trim(from: 0, to: ringTrim)
                    .stroke(
                        accent,
                        style: StrokeStyle(lineWidth: isLuminanceReduced ? 1.5 : 2.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }

            if let primary {
                VStack(spacing: 0) {
                    HStack(spacing: 2) {
                        if presentation.isStale {
                            Image(systemName: "wifi.slash")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(primary.routeName)
                            .font(.system(.caption2, design: .rounded, weight: .bold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }

                    countdownLabel(
                        for: primary,
                        font: .system(.callout, design: .rounded, weight: .heavy),
                        color: accent
                    )

                    if presentation.additionalCount > 0 {
                        Text("+\(presentation.additionalCount)")
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 4)
            } else {
                VStack(spacing: 1) {
                    Image(systemName: presentation.isStale ? "wifi.slash" : "mappin.and.ellipse")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("--")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel(for: .accessoryCircular))
    }

    // MARK: - Accessory Inline

    private var inlineView: some View {
        HStack(spacing: 4) {
            Image(systemName: presentation.isStale ? "wifi.slash" : "bus.fill")
                .accessibilityHidden(true)

            if let primary = presentation.primaryDeparture {
                if isLuminanceReduced || primary.isArrivingNow(at: referenceDate) {
                    Text(verbatim: "\(primary.routeName) · \(primary.countdownSnapshot(at: referenceDate, locale: locale))")
                } else {
                    Text(verbatim: "\(primary.routeName) · ")
                        + Text(.currentDate, format: TickingCountdownText.tickingFormat(departure: primary.departureDate, locale: locale))
                }
            } else if presentation.isEmptyState, let inlineEmptyText = presentation.inlineEmptyText {
                Text(verbatim: inlineEmptyText)
            } else if presentation.isEmptyState, presentation.title == presentation.fallbackMessage {
                Text(verbatim: presentation.title)
            } else {
                Text(verbatim: "\(presentation.title): --")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel(for: .accessoryInline))
    }
}
