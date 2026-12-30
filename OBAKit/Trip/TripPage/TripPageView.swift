//
//  TripPageView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Everything the page can do that needs `Application` — navigation, alarms,
/// bookmarks, Live Activities. Bundled so the view takes one dependency instead
/// of nine closures, and so the hosting controller owns every UIKit reach.
@MainActor
struct TripPageActions {
    var canSchedule = false
    var canAlarm = false
    var canStartLiveActivity = false
    var canReportGhostBus = false
    var canShare = false
    var onBack: () -> Void = {}
    /// The whole row, not just its stop: the time on it is when this trip
    /// reaches the stop, which the stop it opens needs for transfers.
    var onSelectStop: (TripStopListModel.Row) -> Void = { _ in }
    /// The "Starts as" or "Continues as" row, by which side of the trip it's on.
    var onSelectAdjacentTrip: (TripAdjacentTrips.Order) -> Void = { _ in }
    var onLiveActivity: () -> Void = {}
    var onBookmark: () -> Void = {}
    var onSchedule: () -> Void = {}
    var onAlarm: () -> Void = {}
    var onReportGhostBus: () -> Void = {}
    var onShare: () -> Void = {}
    var onSelectAlert: (ServiceAlert) -> Void = { _ in }
}

/// Thin hosting wrapper for `TripPageView`. Its only job is to apply
/// `.defaultAppStorage` so the page's `@AppStorage` reads and writes the
/// app-group suite (matching Settings / `UserDefaultsStore`) rather than
/// `UserDefaults.standard`. Without this, compact mode and reduced colors on
/// the trip page are a no-op — `TripCardView`'s existing
/// `@AppStorage(stopUIReducedColorsKey)` had the same bug.
///
/// It has to be a separate view. `.defaultAppStorage(_:)` only reaches
/// `@AppStorage` *below* the view it is applied to.
struct TripPageRootView: View {
    let viewModel: TripViewModel
    let userDefaults: UserDefaults
    /// The app's instance, carrying the region time zone and locale. Without it
    /// the page falls back to the environment default built from `.current`.
    let formatters: Formatters
    let originTitle: String?
    let actions: TripPageActions
    var backBehavior: TripPageBackBehavior = .pop
    var showsBackRow = true
    var hasAlarm = false
    var isTrackingLiveActivity = false
    /// Mutable so `TripPageViewController.setAtTip` can flip it without rebuilding.
    var isCollapsed = false
    var isVehiclePositionEstimated = false

    var body: some View {
        TripPageView(
            viewModel: viewModel,
            originTitle: originTitle,
            actions: actions,
            backBehavior: backBehavior,
            showsBackRow: showsBackRow,
            hasAlarm: hasAlarm,
            isTrackingLiveActivity: isTrackingLiveActivity,
            isCollapsed: isCollapsed,
            isVehiclePositionEstimated: isVehiclePositionEstimated
        )
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, formatters)
    }
}

/// The trip page: which vehicle, when it gets to you, and every stop on its way.
///
/// Draws no map. Whatever is showing the map — the stop sheet's, or the
/// standalone host's — is told what to focus through `TripMapFocus`, which is
/// what lets this one view serve both. See `TripPageViewController`.
struct TripPageView: View {
    let viewModel: TripViewModel

    /// The name of the screen this was pushed from, shown beside the back
    /// button. `nil` where there isn't one to name — a trip opened from vehicle
    /// search, say — in which case the row shows the button alone.
    let originTitle: String?
    let actions: TripPageActions

    /// Which way out the back row offers. Set by the host, which is the only
    /// thing that knows whether this page was pushed or presented.
    var backBehavior: TripPageBackBehavior = .pop

    /// `false` where the host shows the system navigation bar instead, whose back
    /// button would duplicate the row. See `TripPageViewController.showsSystemNavigationBar`.
    var showsBackRow = true

    /// Set by the host so the alarm and Live Activity buttons render their
    /// current state rather than always offering to start something.
    var hasAlarm = false
    var isTrackingLiveActivity = false

    /// `true` while the sheet showing this page sits at its `.tip` detent, where the only thing
    /// that fits is the back row.
    ///
    /// The action bar is pinned as a bottom `safeAreaInset`, and at `.tip` it is taller than the
    /// whole detent — so SwiftUI squeezes the back row and the list to nothing and the sheet peeks
    /// as a Live Activity button floating over the map, with no indication of which trip it
    /// belongs to. Dropping the bar at this detent leaves the row that names the trip's origin,
    /// which is what a peek is for. Mirrors `StopPageView.isCollapsed`.
    var isCollapsed = false

    /// `true` while the map shows where the vehicle is estimated to be rather than
    /// where it last reported. The marker can't take VoiceOver focus, so the card's
    /// freshness line is where a rider learns this.
    var isVehiclePositionEstimated = false

    /// The page's laid-out height, which is the sheet detent's — not the screen's. Feeds the
    /// action bar's ceiling at accessibility sizes; see `TripActionBar.maxHeight`.
    @State private var pageHeight: CGFloat = 0
    @Environment(\.displayScale) private var displayScale
    @AppStorage(UserDefaultsStore.stopTripCompactModeKey) private var compactMode = false

    /// The largest share of the page the pinned action bar may take before it starts scrolling.
    ///
    /// `pageHeight` is the whole page, so the list gets what's left after both the bar *and* the
    /// fixed back row — not `1 - share`. At 0.45 that arithmetic turns against the list on the
    /// short detent: on the ~330 pt `.half` the bar could take 149 pt against the list's 133 pt.
    /// 0.4 keeps the list ahead there (132 vs 150) and everywhere larger.
    private static let actionBarHeightShare: CGFloat = 0.4

    private var convertible: TripConvertible { viewModel.tripConvertible }
    private var departure: ArrivalDeparture? { convertible.arrivalDeparture }
    /// The trip's route when it resolved, else the departure's own route, so
    /// an unresolved trip does not blank the card's number and colour.
    private var route: Route? { convertible.trip?.route ?? departure?.route }

    private var routeColor: Color {
        Color(uiColor: route?.color ?? ThemeColors.shared.brand)
    }

    private var stopList: TripStopListModel { viewModel.stopList }

    var body: some View {
        VStack(spacing: 0) {
            if showsBackRow {
                TripPageBackRow(
                    title: originTitle,
                    behavior: backBehavior,
                    isRefreshing: viewModel.isLoading,
                    lastUpdated: viewModel.lastUpdated,
                    showsLastUpdated: !isCollapsed,
                    titleWrapsWhenStill: !isCollapsed,
                    onBack: actions.onBack,
                    onRefresh: viewModel.refresh
                )
            }

            ScrollView {
                VStack(alignment: .leading, spacing: StopTripSpacing.tripPage(compactMode)) {
                    card

                    if let delay = viewModel.mapDelay(status: convertible.tripStatus, refreshed: viewModel.tripDetails?.status) {
                        Text(verbatim: "\(Strings.followedTrip) · \(delay.label)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(uiColor: delay.color).opacity(0.2), in: Capsule())
                    }

                    // The trip's own alerts, as the classic trip panel lists them
                    // above its stops. The stop page's card, so the two read alike.
                    if let alerts = viewModel.tripDetails?.serviceAlerts, !alerts.isEmpty {
                        ServiceAlertsSection(alerts: alerts, onSelect: actions.onSelectAlert)
                    }

                    let list = stopList
                    if !list.rows.isEmpty {
                        sectionHeader(stopCountTitle(list.rows.count))

                        TripStopListView(
                            model: list,
                            adjacentTrips: viewModel.adjacentTrips,
                            loadingAdjacentTrip: viewModel.loadingAdjacentTrip,
                            routeColor: routeColor,
                            routeType: route?.routeType ?? .unknown,
                            onSelect: { actions.onSelectStop($0) },
                            onSelectAdjacentTrip: { actions.onSelectAdjacentTrip($0) }
                        )
                    } else {
                        // Never render the absence as blank space. The stop list is
                        // most of this page, and a silent gap where it should be
                        // reads as a broken screen rather than one still working.
                        sectionHeader(stopsSectionPlaceholderTitle)

                        HStack {
                            Text(stopsPlaceholderMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if viewModel.stopListState == .failed {
                                Button(Strings.retry) { viewModel.refresh() }
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .padding(14)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        // On the VStack, NOT on the ScrollView inside it. Inset here shortens the
        // scroll view to the bar's top edge, so the list ends above the bar and no
        // row can ever slide under it.
        //
        // Moving it to the ScrollView — the arrangement that would let rows pass
        // beneath the bar — was measured on device to strand the last stops
        // underneath it with no way to scroll them clear. The mechanism is not
        // understood: `StopPageView` puts `safeAreaInset(edge: .bottom)` directly
        // on its `List`, which is the scroll view this same FloatingPanel tracks,
        // and there the inset is honoured. So it is not simply that the panel
        // discards the reservation. Until someone can explain the difference,
        // this stays where it is empirically correct.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isCollapsed {
                TripActionBar(
                    canStartLiveActivity: actions.canStartLiveActivity,
                    isTrackingLiveActivity: isTrackingLiveActivity,
                    canSchedule: actions.canSchedule,
                    canAlarm: actions.canAlarm,
                    hasAlarm: hasAlarm,
                    canReportGhostBus: actions.canReportGhostBus,
                    canShare: actions.canShare,
                    maxHeight: pageHeight > 0 ? pageHeight * Self.actionBarHeightShare : nil,
                    onLiveActivity: actions.onLiveActivity,
                    onBookmark: actions.onBookmark,
                    onSchedule: actions.onSchedule,
                    onAlarm: actions.onAlarm,
                    onReportGhostBus: actions.onReportGhostBus,
                    onShare: actions.onShare
                )
            }
        }
        // The host imposes the page's height, but what comes back here is the laid-out sum of
        // the page's parts, the bar included, and the bar's cap is worked out from it. At
        // accessibility sizes, dragging the sheet, that sum came back one floating-point step
        // either side of the sheet's height (471.3333333333333, then 471.33333333333326), each
        // write moved the cap, and the render pass never settled: the app froze. On the pixel
        // grid the two readings are one value, so the second write never happens.
        .onGeometryChange(for: CGFloat.self) { [displayScale] proxy in
            Self.pixelAligned(proxy.size.height, scale: displayScale)
        } action: { newHeight in
            pageHeight = newHeight
        }
    }

    /// `height` on the pixel grid of a screen with `scale` pixels to the point.
    nonisolated static func pixelAligned(_ height: CGFloat, scale: CGFloat) -> CGFloat {
        let scale = max(scale, 1)
        return (height * scale).rounded() / scale
    }

    private var activeDeparture: ArrivalDeparture? {
        viewModel.destinationArrivalDeparture ?? departure
    }

    private var fallbackRouteName: String {
        Self.displayRouteName(
            activeDeparture: activeDeparture,
            departure: departure,
            route: route
        )
    }

    private static func nonBlank(_ value: String?) -> String? {
        String.nilifyBlankValue(value?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func displayRouteName(
        activeDeparture: ArrivalDeparture?,
        departure: ArrivalDeparture?,
        route: Route?
    ) -> String {
        nonBlank(activeDeparture?.routeShortName)
            ?? nonBlank(departure?.routeShortName)
            ?? nonBlank(route?.shortName)
            ?? nonBlank(activeDeparture?.routeLongName)
            ?? nonBlank(departure?.routeLongName)
            ?? nonBlank(route?.longName)
            ?? nonBlank(route?.routeDescription)
            ?? nonBlank(activeDeparture?.routeDisplayName)
            ?? nonBlank(departure?.routeDisplayName)
            ?? nonBlank(route?.displayName)
            ?? ""
    }

    static func displayHeadsign(
        departure: ArrivalDeparture?,
        trip: Trip?,
        fallbackRouteName: String
    ) -> String {
        nonBlank(departure?.tripHeadsign)
            ?? nonBlank(trip?.headsign)
            ?? fallbackRouteName
    }

    private var card: some View {
        TripCardView(
            departure: activeDeparture,
            routeShortName: fallbackRouteName,
            headsign: Self.displayHeadsign(
                departure: departure,
                trip: convertible.trip,
                fallbackRouteName: fallbackRouteName
            ),
            routeColor: routeColor,
            routeTextColor: route?.textColor.map { Color(uiColor: $0) },
            provenance: TripProvenanceLine.text(
                routeName: route?.longName,
                tripLabel: TripProvenanceLine.tripLabel(shortName: convertible.trip?.shortName),
                vehicleLabel: TripProvenanceLine.vehicleLabel(vehicleID: convertible.tripStatus?.vehicleID),
                freshness: freshness
            )
        )
    }

    private var freshness: String? {
        TripProvenanceLine.freshness(
            lastUpdate: convertible.tripStatus?.lastUpdate,
            isEstimated: isVehiclePositionEstimated,
            relativeTo: Date()
        )
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.leading, 4)
            // Anchors the Headings rotor, so a VoiceOver rider can jump past the
            // trip card straight to "All N stops".
            .accessibilityAddTraits(.isHeader)
    }

    private var stopsSectionPlaceholderTitle: String {
        OBALoc("trip_page.stops_header", value: "Stops", comment: "Header above the trip's stop list before the stops are known.")
    }

    /// Keeps "still loading", "couldn't load, try again" and "we asked and got
    /// nothing" apart. Only the last is a real answer the rider shouldn't wait on;
    /// a load that failed is one a retry may fix, and saying the list doesn't
    /// exist sent riders away from a page that was about to fill in (#1548).
    private var stopsPlaceholderMessage: String {
        switch viewModel.stopListState {
        case .loading, .loaded:
            OBALoc("trip_page.stops_loading", value: "Loading this trip's stops…", comment: "Shown while the trip's stop list is being fetched.")
        case .failed:
            OBALoc("trip_page.stops_failed", value: "Couldn't load this trip's stops.", comment: "Shown beside a Retry button when loading the trip's stop list failed.")
        case .unavailable:
            OBALoc("trip_page.stops_unavailable", value: "This trip's stop list isn't available right now.", comment: "Shown when the trip's details came back with no stops in them.")
        }
    }

    private func stopCountTitle(_ count: Int) -> String {
        String(
            format: OBALoc("trip_page.all_stops_fmt", value: "All %d stops", comment: "Header above the trip's full stop list. %d is the number of stops. Plural forms live in Localizable.stringsdict; this value is only the not-found fallback."),
            count
        )
    }
}

/// The back affordance, and refresh (#1581). A circular button beside the
/// originating screen's name, rather than a navigation bar: the page is pushed
/// into a sheet whose root has no bar, and adding one would impose a top safe
/// area that eats the sheet's scarce height.
private struct TripPageBackRow: View {
    let title: String?
    /// Drives the glyph and the VoiceOver label together — the two must never
    /// disagree about whether this goes back or closes.
    let behavior: TripPageBackBehavior
    /// Spins the refresh glyph and disables the button, so a second tap can't
    /// cancel the load the first one started.
    let isRefreshing: Bool
    /// When the page's data last arrived; see `TripViewModel.lastUpdated`.
    let lastUpdated: Date?
    /// `false` at the sheet's `.tip` detent, which has room for one line only.
    let showsLastUpdated: Bool
    /// `false` at the `.tip` detent as well. With Reduce Motion on the title wraps rather than
    /// scrolling, and there a second line would be clipped, so it truncates instead.
    let titleWrapsWhenStill: Bool
    let onBack: () -> Void
    let onRefresh: () -> Void

    @Environment(\.obaFormatters) private var formatters
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            backElement
            refreshButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var backElement: some View {
        HStack(spacing: 12) {
            Button(action: onBack) {
                circleGlyph(behavior.systemImage)
            }
            .tint(Color(uiColor: .label))
            .accessibilityLabel(behavior.accessibilityLabel(originTitle: title))

            VStack(alignment: .leading, spacing: 1) {
                // Stop names routinely outrun the row, so the title scrolls rather than truncating.
                if let title {
                    MarqueeText(text: title, textStyle: .headline, wrapsWhenStill: titleWrapsWhenStill)
                }
                if showsLastUpdated, let lastUpdated {
                    // Re-evaluated on a timer, so "Just Now" ages without a refresh.
                    TimelineView(.periodic(from: .now, by: 15)) { _ in
                        Text(formatters.updatedText(since: lastUpdated))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            // Two lines at every size: the row is pinned above the scroll
                            // view, and two hold "Updated: 15 sec ago" at the largest size.
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        // One element for the back button and its title, so VoiceOver says "Back to
        // <title>" once instead of the button and then the title again. The update
        // time is left out of it: refresh speaks it as its value.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(behavior.accessibilityLabel(originTitle: title))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onBack() }
    }

    private var refreshButton: some View {
        // On the caption's timer, so the spoken age keeps up with the visible one.
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            Button(action: onRefresh) {
                circleGlyph(AppSymbol.refresh, isSpinning: isRefreshing && !reduceMotion)
            }
            .tint(Color(uiColor: .label))
            .disabled(isRefreshing)
            .accessibilityLabel(Strings.refresh)
            .accessibilityValue(refreshAccessibilityValue)
        }
    }

    /// Same wording as the Stop page's refresh: "Updating…" while it runs, then
    /// "Updated: 2 min. ago".
    private var refreshAccessibilityValue: String {
        if isRefreshing { return Strings.updating }
        return lastUpdated.map(formatters.updatedText(since:)) ?? ""
    }

    private func circleGlyph(_ systemImage: String, isSpinning: Bool = false) -> some View {
        Image(systemName: systemImage)
            .font(.subheadline.weight(.semibold))
            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: isSpinning)
            .frame(width: 32, height: 32)
            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
            // The circle is a fixed 32pt; cap symbol scaling past xxxLarge so glyphs stay centered inside it.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            // Hit area grows to the 44pt minimum without growing the glyph or
            // the row: a negative inset extends the shape past the frame.
            .contentShape(Circle().inset(by: -6))
    }
}
