//
//  HomeBookmarkCards.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The home sheet's bookmarks, as a row of cards that scrolls sideways: each one
/// a bookmark's next departure, readable at the sheet's half height without a
/// tap. The Bookmarks tab has the full rows.
struct HomeBookmarkCards: View {
    let rows: [BookmarkRowViewModel]
    let onSelect: (BookmarkRowViewModel) -> Void
    let onTogglePin: (BookmarkRowViewModel) -> Void
    /// Opens a service alert from a card's mark, context menu or VoiceOver
    /// actions.
    var onSelectAlert: (AgencyAlert) -> Void = { _ in }

    @Environment(\.obaFormatters) private var formatters

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(rows) { row in
                    if row.redrawsWithClock {
                        // Offline, a refresh brings back the same saved or
                        // timetable departures, and after a failed one a stop
                        // bookmark keeps its last ones, so nothing else redraws
                        // the card, or its spoken value, as the minutes count down.
                        TimelineView(.periodic(from: .now, by: 15)) { _ in
                            cardButton(for: row)
                        }
                    } else {
                        cardButton(for: row)
                    }
                }
            }
            .scrollTargetLayout()
        }
        // The home sheet's pages carry a bottom content margin for the home
        // indicator, which every scroll view under them inherits: here it would
        // open a gap under the cards whenever the sheet reaches the screen's edge.
        .contentMargins(.bottom, 0, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func cardButton(for row: BookmarkRowViewModel) -> some View {
        // A tap opens the stop, and a long press this card's own menu. Not a
        // `.contextMenu`: every card sits in one List row, and the List gives
        // that row one menu, the first card's, wherever the press lands.
        Menu {
            if !row.serviceAlerts.isEmpty {
                Section {
                    ServiceAlertMenuItems(alerts: row.serviceAlerts, onSelect: onSelectAlert)
                }
            }
            // Pinning is reachable from the card it affects, not only
            // from the Bookmarks tab: this row is where the result shows.
            BookmarkPinButton(isPinned: row.isPinned) {
                onTogglePin(row)
            }
        } label: {
            HomeBookmarkCard(row: row)
        } primaryAction: {
            onSelect(row)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The alerts first, as the menu lists them wherever it opens.
        .menuOrder(.fixed)
        // Over the card, in the place the card keeps for it: a control in
        // the menu's label gets no touches of its own.
        .overlay(alignment: .topTrailing) {
            if !row.serviceAlerts.isEmpty {
                HStack(alignment: .top, spacing: HomeBookmarkCard.accessorySpacing) {
                    HomeBookmarkCardAlertMark(alerts: row.serviceAlerts, onSelect: onSelectAlert)
                    if row.isPinned {
                        BookmarkPinIndicator().hidden()
                    }
                }
                .padding(HomeBookmarkCard.padding)
            }
        }
        // On the card, one element per card, with the same words the
        // Bookmarks tab's rows speak, so a bookmark sounds the same
        // wherever it is. The alert mark's own control and the menu are
        // inside it, so VoiceOver opens an alert and pins through the
        // card's actions.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel(base: formatters.accessibilityLabel(for: row)))
        .accessibilityValue(row.accessibilityValue(base: HomeBookmarkCard.accessibilityValue(for: row, formatters: formatters)))
        .accessibilityAddTraits([.isButton, .updatesFrequently])
        .accessibilityAction { onSelect(row) }
        .serviceAlertActions(row.serviceAlerts, onSelect: onSelectAlert)
        .accessibilityAction(named: row.isPinned ? Strings.unpinBookmark : Strings.pinBookmark) { onTogglePin(row) }
    }
}

/// One bookmark in `HomeBookmarkCards`. A trip bookmark shows its route, name,
/// countdown and the departures after it; a stop bookmark, its name and its
/// next departures across its routes.
struct HomeBookmarkCard: View {
    let row: BookmarkRowViewModel

    /// How many departures a stop bookmark's card lists: fewer than its
    /// Bookmarks row, so the card is no taller than a trip bookmark's.
    static let stopDepartureLimit = 2

    @Environment(\.obaFormatters) private var formatters
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 164
    @ScaledMetric(relativeTo: .subheadline) private var minHeight: CGFloat = 112

    /// See `badge`.
    @ScaledMetric(relativeTo: .body) private var badgeScale: CGFloat = 1

    /// How much of the next card shows beside one at the row's full width, so
    /// the row still reads as one that scrolls.
    private static let nextCardPeek: CGFloat = 32

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    /// A list row's fill: grey on the white the sheet has where it shows its
    /// glass, and the grouped row colour on its opaque grouped background.
    private var fill: Color {
        colorScheme.showsSheetGlass ? Color(.secondarySystemBackground) : Color(.secondarySystemGroupedBackground)
    }

    private var primary: ArrivalDeparture? { row.upcomingArrivalDepartures.first }

    /// Offline, once the saved real-time departures are gone, the timetable's
    /// next departure stands in for `primary`.
    private var scheduledPrimary: ScheduledDeparture? { row.upcomingScheduledDepartures.first }

    /// The departures after the next, as bare minutes: "23, 38".
    private var laterMinutes: String? {
        let later = row.isShowingTimetable
            ? row.upcomingScheduledDepartures.dropFirst().prefix(2).map { max(0, $0.minutes) }
            : row.upcomingArrivalDepartures.dropFirst().prefix(2).map { max(0, $0.arrivalDepartureMinutes) }
        guard !later.isEmpty else { return nil }
        return later.map { $0.formatted() }.formatted(.list(type: .and, width: .narrow))
    }

    /// The space between the badge's row and the name.
    static let rowSpacing: CGFloat = 8

    /// The space between the alert mark and the pin, at the badge row's end.
    static let accessorySpacing: CGFloat = 6

    /// The space around the card's contents.
    static let padding: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            HStack(alignment: .top, spacing: Self.accessorySpacing) {
                badge
                Spacer(minLength: 0)
                if !row.serviceAlerts.isEmpty {
                    // In the badge's row, so the card grows no taller for it.
                    // Only its place: `HomeBookmarkCards` draws it over the card.
                    HomeBookmarkCardAlertMark(alerts: row.serviceAlerts, onSelect: { _ in })
                        .hidden()
                }
                if row.isPinned {
                    BookmarkPinIndicator()
                }
            }
            Text(row.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let savedText = formatters.savedArrivalsText(for: row) {
                Label(savedText, systemImage: "wifi.slash")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            footer
        }
        .padding(Self.padding)
        // No wider than the row, less a sliver of the next card: `width` grows
        // with the text size, to more than the screen at the largest sizes.
        .containerRelativeFrame(.horizontal, alignment: .leading) { available, _ in
            min(width, max(0, available - Self.nextCardPeek))
        }
        .frame(minHeight: minHeight, maxHeight: .infinity, alignment: .topLeading)
        .background(fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(.rect(cornerRadius: 16))
    }

    @ViewBuilder
    private var badge: some View {
        if row.isTripBookmark {
            RouteBadgeView(
                routeShortName: row.routeBadgeName,
                routeColor: Color(uiColor: primary?.route?.color ?? scheduledPrimary?.route?.color ?? ThemeColors.shared.brand),
                size: 32
            )
        } else {
            // Scaled as `RouteBadgeView` scales, so the two kinds of card match
            // and the glyph, which grows with the text, stays inside its square.
            Image(systemName: "mappin.and.ellipse")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32 * badgeScale, height: 32 * badgeScale)
                .background(
                    Color(uiColor: ThemeColors.shared.brandAccent),
                    in: RoundedRectangle(cornerRadius: 9 * badgeScale, style: .continuous)
                )
        }
    }

    /// Returns live occupancy to show on a home bookmark card when real-time data is present.
    static func visibleOccupancy(
        for arrivalDeparture: ArrivalDeparture?,
        status: DepartureStatus,
        isSavedOffline: Bool
    ) -> ArrivalDeparture.OccupancyStatus? {
        guard !isSavedOffline,
              status.showsOccupancy,
              let occupancy = arrivalDeparture?.occupancyStatus,
              occupancy != .unknown,
              occupancy != .noDataAvailable else {
            return nil
        }
        return occupancy
    }

    /// Spoken value for a home bookmark card, appending the localized occupancy
    /// description whenever the card shows an ``OccupancyBadge``.
    static func accessibilityValue(
        for row: BookmarkRowViewModel,
        formatters: Formatters
    ) -> String {
        let base = formatters.accessibilityValue(for: row, stopDepartureLimit: stopDepartureLimit) ?? ""
        // A stop bookmark's card shows no occupancy.
        guard row.isTripBookmark, let primary = row.upcomingArrivalDepartures.first else {
            return base
        }
        let status = DepartureStatus(arrivalDeparture: primary)
        guard let occupancy = visibleOccupancy(
            for: primary,
            status: status,
            isSavedOffline: row.savedArrivalsDate != nil
        ) else {
            return base
        }
        let occupancyDescription = OccupancyBadge.localizedDescription(occupancy)
        guard !base.isEmpty else { return occupancyDescription }
        return base + " " + occupancyDescription + "."
    }

    @ViewBuilder
    private var footer: some View {
        if !row.isTripBookmark {
            stopFooter
        } else if let primary {
            let status = DepartureStatus(arrivalDeparture: primary)
            let occupancy = Self.visibleOccupancy(
                for: primary,
                status: status,
                isSavedOffline: row.savedArrivalsDate != nil
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    CountdownView(
                        minutes: max(0, primary.arrivalDepartureMinutes),
                        isRealTime: status.isRealTime && row.savedArrivalsDate == nil,
                        color: Color(uiColor: status.color),
                        // Saved arrivals aren't live, so they get no adherence glyph.
                        status: row.savedArrivalsDate == nil ? status : nil
                    )
                    if let laterMinutes {
                        Text(laterMinutes)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let occupancy {
                    OccupancyBadge(occupancy: occupancy)
                }
            }
        } else if let scheduledPrimary {
            // A timetable time has no prediction: grey, with the clock glyph.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                CountdownView(
                    minutes: max(0, scheduledPrimary.minutes),
                    isRealTime: false,
                    color: .secondary
                )
                if let laterMinutes {
                    Text(laterMinutes)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } else if row.savedArrivalsDate == nil {
            Text(BookmarkCardView.noDeparturesMessage(hasLoadedArrivalData: row.hasLoadedArrivalData))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    /// A stop bookmark's next departures, and under them a failed refresh;
    /// without any to list, its routes and what's happening instead.
    @ViewBuilder
    private var stopFooter: some View {
        let lines = row.stopDepartureLines(limit: Self.stopDepartureLimit, formatters: formatters)
        if !lines.isEmpty {
            StopDepartureLines(lines: lines)
            if let statusText = row.stopStatusText(hasLines: true) {
                Text(statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                if let subtitle = row.routesSubtitle {
                    Text(subtitle)
                        .lineLimit(2)
                }
                if let statusText = row.stopStatusText(hasLines: false) {
                    Text(statusText)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }
}

/// A home card's alert mark, sized to the badge's row.
struct HomeBookmarkCardAlertMark: View {
    let alerts: [AgencyAlert]
    let onSelect: (AgencyAlert) -> Void

    /// As `HomeBookmarkCard` scales its badge, which sets the row's height.
    @ScaledMetric(relativeTo: .body) private var badgeScale: CGFloat = 1

    var body: some View {
        BookmarkAlertMark(
            alerts: alerts,
            rowHeight: 32 * badgeScale,
            spacingBelow: HomeBookmarkCard.rowSpacing,
            onSelect: onSelect
        )
    }
}
