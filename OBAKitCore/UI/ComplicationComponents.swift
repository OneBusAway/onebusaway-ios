//
//  ComplicationComponents.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI

/// Portable complication family mirroring WidgetKit's Lock Screen and StandBy
/// accessory families so `OBAKitCore` views can be rendered and tested directly.
public enum ComplicationFamily: Equatable, Hashable, CaseIterable, Sendable {
    case accessoryRectangular
    case accessoryCircular
    case accessoryInline
}

/// Portable rendering mode mirroring WidgetKit's `WidgetRenderingMode` for
/// Lock Screen tinting and StandBy rendering adaptation.
public enum ComplicationRenderingMode: Equatable, Hashable, CaseIterable, Sendable {
    case fullColor
    case accented
    case vibrant
}

/// A single upcoming departure formatted for compact Lock Screen and StandBy complications.
public struct ComplicationDepartureItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let routeName: String
    public let headsign: String?
    public let countdownText: String
    public let clockTimeText: String
    public let scheduleStatus: ScheduleStatus
    public let isRealTime: Bool
    public let accessibilityLabel: String

    public init(
        id: String,
        routeName: String,
        headsign: String?,
        countdownText: String,
        clockTimeText: String,
        scheduleStatus: ScheduleStatus,
        isRealTime: Bool,
        accessibilityLabel: String
    ) {
        self.id = id
        self.routeName = routeName
        self.headsign = headsign
        self.countdownText = countdownText
        self.clockTimeText = clockTimeText
        self.scheduleStatus = scheduleStatus
        self.isRealTime = isRealTime
        self.accessibilityLabel = accessibilityLabel
    }

    public init(arrivalDeparture: ArrivalDeparture, formatters: Formatters, now: Date) {
        let route = arrivalDeparture.routeShortName
        let headsign = arrivalDeparture.tripHeadsign
        let countdown = formatters.shortFormattedTime(until: arrivalDeparture, now: now)
        let clock = formatters.formattedClockTime(arrivalDeparture.arrivalDepartureDate)
        let explanation = formatters.explanation(from: arrivalDeparture, now: now)
        let deviation = formatters.deviationLabel(for: arrivalDeparture, now: now)

        self.init(
            id: "\(arrivalDeparture.tripID)-\(Int64(arrivalDeparture.arrivalDepartureDate.timeIntervalSince1970))",
            routeName: route,
            headsign: headsign,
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
        let countdown = formatters.shortFormattedTime(untilMinutes: minutes, temporalState: temporalState)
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
            countdownText: countdown,
            clockTimeText: clock,
            scheduleStatus: .unknown,
            isRealTime: false,
            accessibilityLabel: "\(routeName) \(scheduledDeparture.tripHeadsign), \(explanation), \(Strings.scheduledNotRealTime)"
        )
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

/// Resolved presentation model for accessory complication views across single-route,
/// multi-route, empty, and offline states.
public struct ComplicationPresentation: Equatable, Sendable {
    public let title: String
    public let departures: [ComplicationDepartureItem]
    public let fallbackMessage: String
    public let isEmptyState: Bool
    public let isStale: Bool

    public var primaryDeparture: ComplicationDepartureItem? {
        departures.first
    }

    /// True when the complication surfaces departures across more than one route,
    /// switching `.accessoryRectangular` from a single-route detail card to a compact multi-route list.
    public var isMultiRoute: Bool {
        Set(departures.prefix(2).map(\.routeName)).count > 1
    }

    public init(
        title: String,
        departures: [ComplicationDepartureItem],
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
            .prefix(3)
            .map { ComplicationDepartureItem(arrivalDeparture: $0, formatters: formatters, now: now) }

        let resolvedItems: [ComplicationDepartureItem]
        if !liveItems.isEmpty {
            resolvedItems = Array(liveItems)
        } else {
            let scheduledItems = (scheduledDepartures ?? [])
                .filter { $0.date > now }
                .prefix(3)
                .map { ComplicationDepartureItem(scheduledDeparture: $0, formatters: formatters, now: now) }
            resolvedItems = Array(scheduledItems)
        }

        self.init(
            title: bookmark.name,
            departures: resolvedItems,
            fallbackMessage: fallbackMessage,
            isEmptyState: false,
            isStale: isStale
        )
    }
}

/// Renders Lock Screen and StandBy accessory complication layouts for a resolved
/// `ComplicationPresentation`, adapting to `.fullColor`, `.accented`, `.vibrant`,
/// and Always-On dimmed luminance states.
public struct NextDepartureComplicationContentView: View {
    public let presentation: ComplicationPresentation
    public let family: ComplicationFamily
    public let renderingMode: ComplicationRenderingMode
    public let statusColor: (ScheduleStatus) -> Color

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    public init(
        presentation: ComplicationPresentation,
        family: ComplicationFamily,
        renderingMode: ComplicationRenderingMode = .fullColor,
        statusColor: @escaping (ScheduleStatus) -> Color = { _ in .primary }
    ) {
        self.presentation = presentation
        self.family = family
        self.renderingMode = renderingMode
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
            Image(systemName: presentation.isStale ? "wifi.slash" : "bus.fill")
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

    private func singleRouteBody(_ primary: ComplicationDepartureItem) -> some View {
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

    private func multiRouteRow(_ item: ComplicationDepartureItem) -> some View {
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

    private func countdownBadge(for item: ComplicationDepartureItem) -> some View {
        let accent = resolvedAccent(for: item.scheduleStatus)
        return HStack(spacing: 2) {
            if differentiateWithoutColor {
                Image(systemName: item.scheduleStatus.differentiateWithoutColorGlyphName(isRealTime: item.isRealTime))
                    .font(.caption2)
                    .accessibilityHidden(true)
            } else if item.isRealTime && !isLuminanceReduced {
                RealtimeGlyph(isRealTime: true, color: accent, size: 8)
            }

            Text(item.countdownText)
                .font(.system(.callout, design: .rounded, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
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

        return ZStack {
            Circle()
                .stroke(
                    isLuminanceReduced ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.tertiary),
                    lineWidth: isLuminanceReduced ? 1 : 2
                )

            if let primary {
                VStack(spacing: 0) {
                    Text(primary.routeName)
                        .font(.system(.caption2, design: .rounded, weight: .bold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Text(primary.countdownText)
                        .font(.system(.callout, design: .rounded, weight: .heavy))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                .padding(.horizontal, 4)
            } else {
                VStack(spacing: 1) {
                    Image(systemName: "bus.fill")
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
        let text: String
        if let primary = presentation.primaryDeparture {
            text = "\(primary.routeName) · \(primary.countdownText)"
        } else {
            text = "\(presentation.title): --"
        }

        return HStack(spacing: 4) {
            Image(systemName: presentation.isStale ? "wifi.slash" : "bus.fill")
                .accessibilityHidden(true)
            Text(text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.primaryDeparture?.accessibilityLabel ?? "\(presentation.title), \(presentation.fallbackMessage)")
    }
}
