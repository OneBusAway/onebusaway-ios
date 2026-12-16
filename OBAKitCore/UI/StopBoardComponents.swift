//
//  StopBoardComponents.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI

/// Portable complication family mirroring WidgetKit's Lock Screen and StandBy
/// accessory families so `OBAKitCore` views can be rendered and tested directly.
public enum StopBoardFamily: Equatable, Hashable, CaseIterable, Sendable {
    case accessoryRectangular
    case accessoryCircular
    case accessoryInline
}

/// Portable rendering mode mirroring WidgetKit's `WidgetRenderingMode` for
/// Lock Screen tinting and StandBy Night/Vibrant rendering adaptation.
public enum StopBoardRenderingMode: Equatable, Hashable, CaseIterable, Sendable {
    case fullColor
    case accented
    case vibrant
}

/// A single upcoming departure formatted for the configurable multi-route & offline
/// Lock Screen / StandBy stop board accessory widget.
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
        let countdown = Self.dimmedCountdownText(
            for: arrivalDeparture.arrivalDepartureDate,
            formatters: formatters,
            now: now,
            defaultText: formatters.shortFormattedTime(until: arrivalDeparture, now: now)
        )
        let clock = formatters.formattedClockTime(arrivalDeparture.arrivalDepartureDate)
        let explanation = formatters.explanation(from: arrivalDeparture, now: now)
        let deviation = formatters.deviationLabel(for: arrivalDeparture, now: now)

        self.init(
            id: "\(arrivalDeparture.tripID)-\(Int64(arrivalDeparture.arrivalDepartureDate.timeIntervalSince1970))",
            routeName: route,
            headsign: headsign,
            departureDate: arrivalDeparture.arrivalDepartureDate,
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
        let countdown = Self.dimmedCountdownText(
            for: scheduledDeparture.date,
            formatters: formatters,
            now: now,
            defaultText: formatters.shortFormattedTime(untilMinutes: minutes, temporalState: temporalState)
        )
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

    private static func dimmedCountdownText(
        for date: Date,
        formatters: Formatters,
        now: Date,
        defaultText: String
    ) -> String {
        let remaining = date.timeIntervalSince(now)
        if remaining > 0, remaining < 60 {
            return formatters.shortFormattedTime(untilMinutes: 0, temporalState: .present)
        }
        return defaultText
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

/// Plans timeline entries for `StopBoardWidget` so lit screens tick continuously and
/// dimmed Always-On / StandBy screens advance minute-by-minute plus 59s "NOW" boundaries
/// without exceeding WidgetKit's daily reload budget or 64-entry cap.
public struct StopBoardTimelinePlanner: Sendable {
    public struct Plan: Equatable, Sendable {
        public let entryDates: [Date]
        public let reloadDate: Date
    }

    static let reloadIntervalWithDepartures: TimeInterval = 30 * 60
    static let reloadIntervalWithoutDepartures: TimeInterval = 60 * 60
    static let preDepartureNowLeadTime: TimeInterval = 59

    private let maximumEntries: Int

    public init(maximumEntries: Int = 40) {
        self.maximumEntries = max(1, maximumEntries)
    }

    /// Builds strictly monotonic entry dates combining departure instants,
    /// 59-second pre-departure "NOW" instants, and 1-minute Always-On ticks inside the reload window.
    public func plan(liveDates: [Date], scheduledDates: [Date], now: Date) -> Plan {
        let allDepartures = Set((liveDates + scheduledDates).filter { $0 > now }).sorted()
        let interval = allDepartures.isEmpty ? Self.reloadIntervalWithoutDepartures : Self.reloadIntervalWithDepartures
        let reloadDate = now.addingTimeInterval(interval)

        var candidates = Set<Date>()
        candidates.insert(now)

        for dep in allDepartures where dep < reloadDate {
            candidates.insert(dep)
            let preNow = dep.addingTimeInterval(-Self.preDepartureNowLeadTime)
            if preNow > now && preNow < reloadDate {
                candidates.insert(preNow)
            }
        }

        // Fill per-minute ticks across the active reload horizon so dimmed Always-On
        // and StandBy Night Mode update countdown minutes smoothly between departures.
        if !allDepartures.isEmpty {
            let minuteStep: TimeInterval = 60
            var tick = now.addingTimeInterval(minuteStep)
            while tick < reloadDate && candidates.count < maximumEntries {
                candidates.insert(tick)
                tick = tick.addingTimeInterval(minuteStep)
            }
        }

        let sorted = Array(candidates.sorted().prefix(maximumEntries))
        return Plan(entryDates: sorted, reloadDate: reloadDate)
    }

    public static func visibleDepartures(_ departures: [ArrivalDeparture], at date: Date) -> [ArrivalDeparture] {
        WidgetTimelinePlanner.departures(departures, visibleAt: date)
    }

    public static func visibleScheduledDepartures(_ scheduled: [ScheduledDeparture], at date: Date) -> [ScheduledDeparture] {
        scheduled.filter { $0.date > date }
    }
}

/// Resolved presentation model for the StandBy / Lock Screen Stop Board widget across
/// multi-route, single-route, empty, and offline saved timetable states.
public struct StopBoardPresentation: Equatable, Sendable {
    public let title: String
    public let departures: [StopBoardDepartureItem]
    public let fallbackMessage: String
    public let isEmptyState: Bool
    public let isStale: Bool

    public var primaryDeparture: StopBoardDepartureItem? {
        departures.first
    }

    /// True when the board surfaces departures across more than one route,
    /// switching `.accessoryRectangular` from a detailed single-route card to a compact multi-route board.
    public var isMultiRoute: Bool {
        Set(departures.prefix(2).map(\.routeName)).count > 1
    }

    /// Additional queued departures beyond the primary arrival.
    public var additionalCount: Int {
        max(0, departures.count - 1)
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
        isEmptyState: Bool = false,
        isStale: Bool = false
    ) {
        self.title = title
        self.departures = departures
        self.fallbackMessage = fallbackMessage
        self.isEmptyState = isEmptyState
        self.isStale = isStale
    }

    public init(
        bookmark: Bookmark?,
        departures: [ArrivalDeparture]?,
        scheduledDepartures: [ScheduledDeparture]?,
        formatters: Formatters,
        now: Date,
        emptyTitle: String,
        fallbackMessage: String,
        isStale: Bool = false
    ) {
        guard let bookmark else {
            self.init(
                title: emptyTitle,
                departures: [],
                fallbackMessage: fallbackMessage,
                isEmptyState: true,
                isStale: isStale
            )
            return
        }

        let liveItems = (departures ?? [])
            .filter { $0.arrivalDepartureDate > now }
            .sorted { $0.arrivalDepartureDate < $1.arrivalDepartureDate }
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

        self.init(
            title: bookmark.name,
            departures: resolvedItems,
            fallbackMessage: fallbackMessage,
            isEmptyState: false,
            isStale: resolvedStale
        )
    }
}

/// Renders configurable Lock Screen and StandBy Stop Board accessory layouts for a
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
        if isLuminanceReduced {
            Text(verbatim: item.countdownText)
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
            } else {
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

                let upcoming = presentation.departures.dropFirst().prefix(2).map(\.countdownText)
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
                    Text(primary.routeName)
                        .font(.system(.caption2, design: .rounded, weight: .bold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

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
        .accessibilityLabel(primary?.accessibilityLabel ?? "\(presentation.title), \(presentation.fallbackMessage)")
    }

    // MARK: - Accessory Inline

    private var inlineView: some View {
        HStack(spacing: 4) {
            Image(systemName: presentation.isStale ? "wifi.slash" : "bus.fill")
                .accessibilityHidden(true)

            if let primary = presentation.primaryDeparture {
                if isLuminanceReduced {
                    Text(verbatim: "\(primary.routeName) · \(primary.countdownText)")
                } else {
                    Text(verbatim: "\(primary.routeName) · ")
                        + Text(.dateRange(endingAt: primary.departureDate), format: TickingCountdownText.visibleFormat(locale: locale))
                }
            } else {
                Text(verbatim: "\(presentation.title): --")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.primaryDeparture?.accessibilityLabel ?? "\(presentation.title), \(presentation.fallbackMessage)")
    }
}
