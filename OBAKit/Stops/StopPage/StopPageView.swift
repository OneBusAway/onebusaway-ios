//
//  StopPageView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import ActivityKit
import OBAKitCore

/// Everything that navigates away from — or presents a modal over — the Stop
/// page, implemented by the hosting `StopPageViewController` so the SwiftUI layer
/// stays router-free and holds no `Application` reference of its own.
struct StopPageNavigationHandler {
    /// Pushes the full trip screen for a departure (row context menu, trip panel).
    let showTrip: (ArrivalDeparture) -> Void
    /// Presents the whole-stop schedule (nav-bar Schedules button).
    let showScheduleForStop: () -> Void
    /// Presents the schedule for a specific departure's route (row swipe/menu and
    /// trip panel), falling back to a stop schedule when route schedules are
    /// unsupported.
    let showScheduleForRoute: (ArrivalDeparture) -> Void
    /// Opens walking directions to the stop in an external maps app. Presents a
    /// choice sheet when more than one app is available.
    let showWalkingDirections: () -> Void
    /// What the header's walk and bike pills do; see `StopDirectionsPill`.
    let pillDirections: StopPillDirections
    /// Opens the in-app OTP trip planner with this stop as the destination
    /// (origin = current location). `nil` when trip planning is unavailable.
    let showDirectionsToHere: (() -> Void)?
    /// Opens the in-app OTP trip planner with this stop as the origin.
    /// `nil` when trip planning is unavailable.
    let showDirectionsFromHere: (() -> Void)?
    /// Pushes the alert-detail screen for a tapped service alert.
    let showAlertDetail: (ServiceAlert) -> Void
    /// Pushes the on-demand service page for a row of the stop's on-demand card.
    let showOnDemandService: (OnDemandService) -> Void
    /// Opens the bookmark editor: `nil` for a stop-level bookmark, an
    /// `ArrivalDeparture` for a trip-level bookmark (row swipe/menu).
    let showBookmarkEditor: (ArrivalDeparture?) -> Void
    /// Starts the trip-sharing flow for a departure (row context menu):
    /// destination stop picker, then the system share sheet.
    let shareTrip: (ArrivalDeparture) -> Void
    /// Shows the alarm lead time picker for a departure (the trip panel's
    /// Set an alarm button), using `AlarmBuilder`.
    let showAlarmPicker: (ArrivalDeparture) -> Void
    /// Starts a Live Activity for a departure (the trip panel's Track button).
    let startLiveActivity: (ArrivalDeparture) -> Void
    /// Shows the "couldn't open survey" alert when an external survey link fails.
    let showExternalSurveyError: () -> Void
    /// Presents the donation learn-more/donate modal.
    let showDonation: () -> Void
    /// Presents the donation dismiss action sheet; invokes the completion when the
    /// user actually hides the card (dismiss or remind-later, not cancel).
    let dismissDonation: (@escaping () -> Void) -> Void
    /// Lazily builds the row long-press trip preview as an `AnyView`.
    let makeTripPreview: (ArrivalDeparture) -> AnyView

    // The four below exist only for the sheet presentation's bottom toolbar. The pushed
    // presentation reaches the same flows through `configureBarButtons()`' UIKit menus, which
    // call the hosting VC's methods directly.

    /// Presents the route-filter picker (`StopPreferencesWrappedView`).
    let showRouteFilter: () -> Void
    /// Pushes the service-alert list for this stop.
    let showServiceAlerts: () -> Void
    /// Pushes the nearby-stops list.
    let showNearbyStops: () -> Void
    /// Presents the report-a-problem flow.
    let showReportProblem: () -> Void
    /// Sets or cancels this stop's destination proximity alert. One closure for
    /// both directions: the item is one item, and which way it goes is read off
    /// the view model's `proximityAlert` at the moment of the tap rather than
    /// captured when the menu was built.
    let toggleProximityAlert: () -> Void
    /// Dismisses the sheet (its header's close button). No-op in the pushed presentation, which
    /// leaves instead through the navigation bar's back button.
    let closeSheet: () -> Void
    /// Opens another stop's page: a row of the "Also at this station" card.
    var showStop: (Stop) -> Void = { _ in }
}

/// Thin hosting wrapper for `StopPageView`. Its only job is to apply
/// `.defaultAppStorage` so the page's `@AppStorage` reads and writes the
/// app-group suite (matching the view model) rather than
/// `UserDefaults.standard`. It deliberately does NOT observe `StopViewModel` —
/// `StopPageView` remains the sole observer.
struct StopPageRootView: View {
    let viewModel: StopViewModel
    let userDefaults: UserDefaults
    let snapshotLoader: (CGSize) async -> UIImage?
    let navigation: StopPageNavigationHandler
    /// The app's shared `Formatters`, injected so the departure views format
    /// times through the same instance as the rest of the app instead of
    /// spinning up ad-hoc `DateFormatter`s.
    let formatters: Formatters
    /// The map's focus channel. A plain pass-through here (see `StopPageView`'s note on
    /// observation discipline) — only `StopPageSheetHeaderView` observes it.
    let mapFocus: StopMapFocus
    /// `true` when the page is presented as a sheet over the map: the header goes light and
    /// compact, and the chrome moves from the navigation bar to a bottom toolbar. `false` — the
    /// pushed presentation — leaves both exactly as they were.
    var showToolbarOnBottom = false
    /// `true` while the sheet sits at its `.tip` detent, where there is room for one row of
    /// chrome and nothing else: the bottom toolbar goes away and the header collapses to the
    /// stop name and its close button.
    var isCollapsed = false

    var body: some View {
        StopPageView(
            viewModel: viewModel,
            userDefaults: userDefaults,
            snapshotLoader: snapshotLoader,
            navigation: navigation,
            mapFocus: mapFocus,
            showToolbarOnBottom: showToolbarOnBottom,
            isCollapsed: isCollapsed
        )
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, formatters)
    }
}

/// Root view of the redesigned Stop page. This is the ONLY view that observes
/// `StopViewModel`; every subview receives plain values so the VM's frequent
/// timer/refresh updates re-evaluate one shallow body, and `@Observable` only
/// invalidates for properties actually read here.
struct StopPageView: View {
    let viewModel: StopViewModel

    /// The app-group suite (injected from the hosting VC). Used for the
    /// "last used sort" seed/write so the SwiftUI page shares the same store as
    /// the view model; `@AppStorage` picks up the same suite via
    /// `.defaultAppStorage` applied by `StopPageRootView`.
    let userDefaults: UserDefaults

    /// Produces the header map snapshot at a concrete size. Supplied by the
    /// hosting VC so this view stays UIKit-free.
    let snapshotLoader: (CGSize) async -> UIImage?

    /// Everything that leaves the page or presents a VC-owned modal. Supplied by
    /// the hosting VC so this view stays router-free.
    let navigation: StopPageNavigationHandler

    /// The map's focus channel. A plain pass-through — `StopPageSheetHeaderView` is the one view
    /// in this subtree that observes it. Observing it here too would re-evaluate this view's
    /// entire departures list on every refresh and every chip tap, on top of the VM churn this
    /// view already re-evaluates for (see the type doc comment above).
    let mapFocus: StopMapFocus

    /// Selects the sheet presentation's chrome: the light `StopPageSheetHeaderView` and a bottom
    /// `StopPageToolbar`. `false` keeps the pushed presentation's dark map header and leaves the
    /// chrome in the navigation bar, where `configureBarButtons()` puts it.
    var showToolbarOnBottom = false
    /// `true` while the sheet is at its `.tip` detent. Decoupled from `showToolbarOnBottom` so
    /// the chrome can shrink to fit the detent without changing which presentation is in play.
    var isCollapsed = false

    /// The bottom toolbar has no room at `.tip`, where the sheet is barely onscreen.
    private var showBottomToolbar: Bool {
        showToolbarOnBottom && !isCollapsed
    }

    /// Read from the environment rather than the `formatters` property `StopPageRootView`
    /// publishes: this view is constructed by that wrapper, so its own property wrappers
    /// resolve against the environment it was handed.
    @Environment(\.obaFormatters) private var formatters

    @State private var expandedGroupID: String?
    /// Set when the user explicitly dismisses the donation card, so it disappears
    /// immediately instead of waiting for the next view-model refresh to re-read
    /// `shouldRequestDonations`.
    @State private var donationHidden = false
    @AppStorage("StopViewController.pastDeparturesCollapsed") private var pastCollapsed = true

    var body: some View {
        let _ = viewModel.formattersTimeZoneGeneration
        let _ = viewModel.statusTickGeneration
        // Hoist the mode-aware walk value so the chronological partition and the
        // divider read one snapshot of it. The header shows its own always-on
        // walk and bike estimates, independent of Bike Mode.
        let walkTime = viewModel.walkTime
        let content = StopPageContent(viewModel: viewModel)

        List {
            if let stop = viewModel.stop {
                if !showToolbarOnBottom {
                    Section {
                        StopPageHeaderView(stop: stop, walkTime: viewModel.headerWalkTime, bikeTime: viewModel.headerBikeTime, statusText: viewModel.statusText, snapshotLoader: snapshotLoader, pillDirections: navigation.pillDirections)
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            } else if content.showsLoadingState {
                // Loading only. A first fetch that fails leaves no header at
                // all — a "loading" skeleton sitting above an error message
                // reads as two contradictory states on one page; the centered
                // error row below owns the screen instead.
                if !showToolbarOnBottom {
                    Section {
                        StopPageHeaderPlaceholderView()
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }

            departuresBuilder.sections(content: content, walkTime: walkTime)
        }
        // `.plain` (rather than `.insetGrouped`) so sections have no horizontal
        // card margin insetting them from the screen edges. That margin is
        // separate from `listRowInsets` (which only pads inside a row's
        // background), which is why zeroing the row insets alone left a gap.
        // With `.plain`, rows whose `listRowInsets` leading/trailing are 0 sit
        // flush with the screen edges.
        .listStyle(.plain)
        // Pushed presentation only. In the sheet a downward pull resizes the sheet, and the
        // bottom toolbar's Refresh button covers it, as in the map panel's stop sheet. On the
        // List itself, not after the `safeAreaInset`s: `.refreshable` is an environment value,
        // and placed there it would also reach the horizontal `ScrollView`s inside them.
        .refreshable(isEnabled: !showToolbarOnBottom) { await refreshAndAnnounce() }
        // Mirror of the bottom toolbar pattern: pins the sheet header at the safe-area
        // boundary (just below the nav bar) so its position is identical at every detent.
        // A VStack wrapper respected the raw top safe area differently at `.tip` vs `.half`
        // — the nav bar isn't fully visible at `.tip`, so safe area ≈ 0 there but ≈ 44 pt
        // at `.half`, causing the header to droop. `safeAreaInset` avoids that by delegating
        // positioning to the List's own safe-area logic, the same way `.bottom` does for the
        // toolbar. The push presentation is unaffected; it still uses its map-snapshot list row.
        .safeAreaInset(edge: .top, spacing: 0) {
            if showToolbarOnBottom {
                Group {
                    if let stop = viewModel.stop {
                        StopPageSheetHeaderView(stop: stop, walkTime: viewModel.headerWalkTime, bikeTime: viewModel.headerBikeTime, pillDirections: navigation.pillDirections, onClose: navigation.closeSheet, isCollapsed: isCollapsed, mapFocus: mapFocus)
                    } else {
                        // Unconditional, unlike the pushed presentation's header: with no navigation
                        // bar behind the sheet, this strip carries the only close button, so a stop
                        // whose first fetch failed must still render it.
                        StopPageSheetHeaderPlaceholderView(showsSkeleton: content.showsLoadingState, onClose: navigation.closeSheet, isCollapsed: isCollapsed)
                    }
                }
                // Opaque because the departures scroll beneath this pinned strip. The
                // header views draw no background of their own: the map panel's stop
                // sheet puts them in a list row over the sheet's glass.
                .background(Color(uiColor: .systemBackground))
            }
        }
        // `safeAreaInset` rather than an overlay: the list needs the bar's height added to its
        // bottom inset, or the last departure sits permanently underneath it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showBottomToolbar {
                toolbar
            }
        }
        .stopPageLifecycle(
            viewModel: viewModel,
            userDefaults: userDefaults,
            transientToast: viewModel.transientToast
        )
        // Reconcile the open route card against the live feed: when a refresh
        // drops the expanded card from the list, clear the stale expansion.
        .onChange(of: content.routeGroupIDs) { _, ids in
            if let rid = expandedGroupID, !ids.contains(rid) { expandedGroupID = nil }
        }
        .stopDeparturesAccessibility(
            content: content,
            walkMinutes: walkTime?.walkMinutes,
            pastCollapsed: pastCollapsed,
            arrivalDepartureFilter: StopPageContent.appliedDepartureFilter(for: viewModel),
            isListFiltered: viewModel.isListFiltered,
            formatters: formatters
        )
    }

    /// The sheet presentation's bottom chrome. Reads the view model directly — `StopPageView` is
    /// the page's only observer, so the freshness label and filter state stay live without
    /// another subview subscribing.
    private var toolbar: some View {
        let toggleRememberDepartureFilter: (() -> Void)? = viewModel.canRememberDepartureFilter
            ? { viewModel.toggleRemembersDepartureFilter() }
            : nil
        return StopPageToolbar(
            statusText: viewModel.statusText,
            isRefreshing: viewModel.isLoading,
            isFilterOn: viewModel.stopPreferences.hasHiddenRoutes && viewModel.isListFiltered,
            // A single-route stop has nothing to filter down to.
            canFilter: (viewModel.stop?.routes.count ?? 0) > 1,
            isListFiltered: viewModel.isListFiltered,
            activeDepartureFilter: StopPageContent.appliedDepartureFilter(for: viewModel),
            hasServiceAlerts: !(viewModel.stopArrivals?.serviceAlerts ?? []).isEmpty,
            remembersDepartureFilter: viewModel.remembersDepartureFilter,
            onToggleRememberDepartureFilter: toggleRememberDepartureFilter,
            onRefresh: { Task { await refreshAndAnnounce() } },
            onSetListFiltered: { filtered in
                viewModel.isListFiltered = filtered
                // Picking "Filtered Routes" opens the picker, matching the pushed
                // presentation's `filterMenu()` — otherwise choosing it on a stop with no
                // saved hidden routes silently does nothing.
                if filtered { navigation.showRouteFilter() }
            },
            onSetDepartureFilter: { viewModel.updateArrivalDepartureFilter($0) },
            onBookmark: { navigation.showBookmarkEditor(nil) },
            onSchedule: navigation.showScheduleForStop,
            onServiceAlerts: navigation.showServiceAlerts,
            onNearbyStops: navigation.showNearbyStops,
            onWalkingDirections: navigation.showWalkingDirections,
            onDirectionsToHere: navigation.showDirectionsToHere,
            onDirectionsFromHere: navigation.showDirectionsFromHere,
            isProximityAlertActive: viewModel.proximityAlert != nil,
            onToggleProximityAlert: navigation.toggleProximityAlert,
            onReportProblem: navigation.showReportProblem
        )
    }

    /// The shared assembly of the departures list. Identical to the one the map
    /// sheet builds apart from `onRetry`: this presentation offers
    /// pull-to-refresh, so a retry is just a refresh.
    private var departuresBuilder: StopDeparturesBuilder {
        StopDeparturesBuilder(
            viewModel: viewModel,
            navigation: navigation,
            userDefaults: userDefaults,
            onRetry: { Task { await viewModel.refresh() } },
            expandedGroupID: $expandedGroupID,
            donationHidden: $donationHidden,
            pastCollapsed: $pastCollapsed
        )
    }

    // MARK: - VoiceOver announcements

    private func refreshAndAnnounce() async {
        await Self.refreshAndAnnounce(viewModel: viewModel)
    }

    /// Pull-to-refresh and the Refresh buttons (this page's toolbar, the map
    /// sheet's More menu): the places the rider asks for fresh times and so has
    /// reason to be told they arrived. Deliberately not the 15-second
    /// auto-refresh, which runs through `viewModel.refresh()` and would
    /// interrupt whatever VoiceOver is reading four times a minute.
    ///
    /// Every successful rider-initiated refresh announces ``refreshedAnnouncement``
    /// so VoiceOver always confirms completion, including on back-to-back manual
    /// refreshes. Synchronization lives in `StopViewModel`: if auto-refresh is
    /// already in flight when the rider pulls to refresh, this awaits the same
    /// network request and announces once when new departures land; if multiple
    /// rider refreshes overlap or a fetch fails, at most one uncancelled caller
    /// receives `true` from `refreshFromUserAction()`.
    static func refreshAndAnnounce(
        viewModel: StopViewModel,
        announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    ) async {
        guard await viewModel.refreshFromUserAction() else { return }
        announce(refreshedAnnouncement)
    }

    static let refreshedAnnouncement = OBALoc("stop_page.a11y.refreshed", value: "Departures updated", comment: "VoiceOver announcement posted when a rider-initiated refresh finishes and the departure times have been updated.")
}

// MARK: - Departures rotor and filter announcements

/// The custom "Departures" rotor and the filter announcements, shared by the
/// pushed stop page and the map panel's stop sheet, which list the same rows
/// through `StopDeparturesBuilder`.
///
/// The rotor lets a VoiceOver user spin to "Departures" and flick straight
/// through the buses, skipping the header, status line, survey, donation,
/// service-alerts card, and the mode/Past controls above them — the "so much
/// information … hard to get bus schedules" complaint. The announcements cover
/// filter changes that otherwise mutate the list silently.
struct StopDeparturesAccessibility: ViewModifier {
    let listContent: StopPageContent
    let walkMinutes: Int?
    let pastCollapsed: Bool
    let arrivalDepartureFilter: ArrivalDepartureFilter
    let isListFiltered: Bool
    let formatters: Formatters

    /// Gates the rotor's entry list, the one piece of per-body work here that scales with
    /// the whole departure list rather than the handful of rows the `List` materializes.
    /// An environment read, not `UIAccessibility.isVoiceOverRunning`, so switching
    /// VoiceOver on invalidates the body instead of waiting for an incidental one.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    /// The departure filter is a shared setting, so a stop sheet stacked over another
    /// changes it for both. Only the uncovered one announces it, or VoiceOver says it twice.
    @Environment(\.isCoveredBySheet) private var isCoveredBySheet

    func body(content: Content) -> some View {
        let entries = voiceOverEnabled ? rotorEntries() : []
        content
            // Entries bind to the rows by the same id the ForEach uses (departure
            // id in chronological mode, group id in grouped mode).
            .accessibilityRotor(Text(Self.rotorTitle)) {
                ForEach(entries, id: \.id) { entry in
                    AccessibilityRotorEntry(entry.label, id: entry.id)
                }
            }
            .onChange(of: arrivalDepartureFilter) { _, _ in
                guard !isCoveredBySheet else { return }
                AccessibilityNotification.Announcement(Self.filterChangedAnnouncement).post()
            }
            .onChange(of: isListFiltered) { _, filtered in
                AccessibilityNotification.Announcement(filtered ? Self.routesFilteredAnnouncement : Self.routesAllAnnouncement).post()
            }
    }

    /// The rows the custom "Departures" rotor steps through, in the order the
    /// list renders them. Each `id` matches the row's `ForEach` identity —
    /// departure id in chronological mode, group id in grouped mode, both
    /// `String` — so the rotor lands on the real rows. Collapsed Past rows are
    /// left out; there is nothing rendered for the rotor to focus.
    ///
    /// The chronological order is read from `chronologicalPartition` rather than
    /// re-derived here. A plain time sort happens to produce the same sequence
    /// today, and costs the same one sort — but it is a second copy of "what
    /// order do departures come in, and what counts as past" with no test tying
    /// the two together, so a change to the builder would silently land the
    /// rotor on rows in an order the screen doesn't show. `ChronologicalListView`
    /// renders past (when expanded) → missed → reachable, which is what this
    /// concatenation reproduces.
    private func rotorEntries() -> [(label: String, id: String)] {
        if listContent.isGrouped {
            return listContent.routeGroups.map { (rotorLabel(for: $0.next), $0.id) }
        }
        let partition = StopPageListBuilder.chronologicalPartition(listContent.departures, walkMinutes: walkMinutes)
        let rendered = (pastCollapsed ? [] : partition.past) + partition.missed + partition.reachable
        return rendered.map { (rotorLabel(for: $0), $0.id) }
    }

    /// Spoken form of a departure's route, e.g. "Route 49 - University District".
    /// The rows speak a whole sentence (route, timing, status); the rotor only has
    /// to say which bus it just landed on, but it says it the way the rest of the
    /// app does rather than reading the on-screen string and its em dash aloud.
    private func rotorLabel(for departure: ArrivalDeparture) -> String {
        formatters.accessibilityLabel(for: departure)
    }

    /// The rotor's title and the list's heading name the same thing, so they share
    /// one string — two keys would let 13 locales translate them apart.
    private static let rotorTitle = StopPageListHeaderRow.departuresHeading
    private static let filterChangedAnnouncement = OBALoc("stop_page.a11y.filter_changed", value: "Departure filter changed", comment: "VoiceOver announcement posted when the Departure Type filter changes which departures are visible.")
    private static let routesFilteredAnnouncement = OBALoc("stop_page.a11y.routes_filtered", value: "Showing filtered routes", comment: "VoiceOver announcement posted when the route filter is turned on.")
    private static let routesAllAnnouncement = OBALoc("stop_page.a11y.routes_all", value: "Showing all routes", comment: "VoiceOver announcement posted when the route filter is turned off.")
}

extension View {
    /// Adds the stop page's "Departures" rotor and filter announcements; see
    /// `StopDeparturesAccessibility`.
    func stopDeparturesAccessibility(
        content: StopPageContent,
        walkMinutes: Int?,
        pastCollapsed: Bool,
        arrivalDepartureFilter: ArrivalDepartureFilter,
        isListFiltered: Bool,
        formatters: Formatters
    ) -> some View {
        modifier(StopDeparturesAccessibility(
            listContent: content,
            walkMinutes: walkMinutes,
            pastCollapsed: pastCollapsed,
            arrivalDepartureFilter: arrivalDepartureFilter,
            isListFiltered: isListFiltered,
            formatters: formatters
        ))
    }
}

#Preview("Initial loading") {
    List {
        Section {
            StopPageHeaderPlaceholderView()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        Section {
            StopPageLoadingRow()
        }
    }
    .listStyle(.plain)
}

#Preview("First-load error") {
    List {
        Section {
            StopPageEmptyStateRow(
                errorText: "Expected to receive json data from the server, but we received nothing instead.",
                isFilteredEmpty: false,
                minutesAfter: 35,
                fillsPage: true,
                onRetry: {},
                onShowAllRoutes: {}
            )
        }
    }
    .listStyle(.plain)
}

#Preview("AX5 adaptive controls") {
    ScrollView {
        VStack(spacing: 24) {
            StopPageModeToggle(mode: .time) { _ in }
            WalkLineDivider(walkMinutes: 4)
        }
        .padding()
    }
    .environment(\.dynamicTypeSize, .accessibility5)
}

#Preview("Sheet presentation (showToolbarOnBottom)") {
    List {
        Section {
            StopPageLoadingRow()
        }
    }
    .listStyle(.plain)
    .safeAreaInset(edge: .top, spacing: 0) {
        StopPageSheetHeaderPlaceholderView(onClose: {})
            .background(Color(uiColor: .systemBackground))
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
        StopPageToolbar(
            statusText: "",
            isRefreshing: false,
            isFilterOn: false,
            canFilter: true,
            isListFiltered: false,
            activeDepartureFilter: .all,
            hasServiceAlerts: false,
            onRefresh: {}, onSetListFiltered: { _ in }, onSetDepartureFilter: { _ in },
            onBookmark: {}, onSchedule: {},
            onServiceAlerts: {}, onNearbyStops: {}, onWalkingDirections: {},
            onDirectionsToHere: nil, onDirectionsFromHere: nil,
            isProximityAlertActive: false, onToggleProximityAlert: {},
            onReportProblem: {}
        )
    }
}

/// The footer: "Load more" (hidden once auto-extend hits the 12 h cap, and
/// while saved departures stand in offline) and the data-attribution line. The
/// button is a centered glass capsule echoing the mode toggle's backdrop, and
/// swaps its plus glyph for a spinner while a refresh is in flight.
struct StopPageFooterSection: View {
    let showLoadMore: Bool
    let isLoading: Bool
    let attribution: String
    let onLoadMore: () -> Void

    /// The glyph's slot grows with the glyph, so it never overflows the slot.
    @ScaledMetric(relativeTo: .footnote) private var glyphSlotSize: CGFloat = 16

    var body: some View {
        Section {
            if showLoadMore {
                Button(action: onLoadMore) {
                    HStack(spacing: 8) {
                        // Fixed-size slot so the glyph→spinner swap doesn't
                        // shift the text.
                        ZStack {
                            if isLoading {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "plus")
                                    .font(.footnote.weight(.bold))
                            }
                        }
                        .frame(width: glyphSlotSize, height: glyphSlotSize)
                        Text(OBALoc("stop_page.load_more", value: "Load more", comment: "Extends the departure time window"))
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(isLoading ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
                    .padding(.horizontal, 24)
                    .frame(minHeight: 44)
                    .modifier(GlassContainerBackground(usesCapsule: true))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .padding(.vertical, 6)
            }
            if !attribution.isEmpty {
                Text(attribution)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }
}

/// The loading treatment for an empty departures area — the first fetch and
/// any empty-window refresh (auto-extension, Load more). A large spinner with
/// a caption, so the in-progress state reads as deliberate rather than as a
/// bare indicator floating in a blank page.
struct StopPageLoadingRow: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text(OBALoc("stop_page.loading_departures", value: "Loading departures…", comment: "Caption under the spinner shown while the stop page's departure list loads."))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// The single empty-state row shown when there are no departures to list.
/// Precedence: a bookmark pointing at a stop that no longer exists → a network
/// error (Retry) → everything filtered out (Show all routes) → genuinely no
/// service in the window. §4.4 wording is exact.
struct StopPageEmptyStateRow: View {
    /// The stop behind a bookmark no longer resolves — almost always an agency
    /// stop-ID realignment. Tells the user to recreate the bookmark rather than
    /// leaving them to conclude the bus simply isn't running.
    var isBrokenBookmark: Bool = false
    /// The server has no stop at this ID and there is no bookmark to repair —
    /// a deep link, a search result or a map pin pointing at a stop the agency
    /// has since removed.
    var stopIsMissing: Bool = false
    let errorText: String?
    let isFilteredEmpty: Bool
    /// The Departure Type filter (real-time only / scheduled only) removed
    /// every departure the route filter let through.
    var isDepartureFilterEmpty: Bool = false
    let minutesAfter: UInt
    /// `true` when the row is the page's only content (no header card above
    /// it): the row claims most of the list's height so its message sits
    /// centered on screen instead of stranded under the nav bar.
    var fillsPage: Bool = false
    let onRetry: () -> Void
    let onShowAllRoutes: () -> Void
    var onShowAllDepartureTypes: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbolName)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true) // decorative; the message text carries the meaning
            Text(message)
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: fillsPage ? 420 : nil)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var symbolName: String {
        if isBrokenBookmark { return "bookmark.slash.fill" }
        if stopIsMissing { return "mappin.slash" }
        if errorText != nil { return "exclamationmark.icloud" }
        if isFilteredEmpty { return "line.3.horizontal.decrease.circle" }
        if isDepartureFilterEmpty { return "antenna.radiowaves.left.and.right" }
        return "clock.badge.xmark"
    }

    private var message: String {
        if isBrokenBookmark {
            return OBALoc("stop_controller.bad_bookmark_error_message", value: "This bookmark may not work anymore. Did your transit agency change something? Please delete and recreate the bookmark.", comment: "An error message displayed when a stop is shown by tapping on a bookmark—and the bookmark doesn't seem to point to a valid stop any longer. This problem will occur when a transit agency changes its stop IDs, perhaps as part of an annual transit system realignment.")
        }
        if stopIsMissing {
            return OBALoc(
                "stop_page.empty.stop_not_found",
                value: "This stop isn't in the transit agency's data anymore. It may have been moved or removed.",
                comment: "Empty state shown when the server has no stop at the requested ID and there is no bookmark to repair — the rider arrived from a deep link, a search result or a map pin."
            )
        }
        if let errorText { return errorText }
        if isFilteredEmpty {
            return OBALoc("stop_page.empty.all_filtered", value: "All routes at this stop are filtered", comment: "Empty state shown when every route at the stop is hidden by the user's filter.")
        }
        if isDepartureFilterEmpty {
            return OBALoc("stop_page.empty.departure_filter", value: "No departures match the current Departure Type filter", comment: "Empty state shown when the Departure Type filter (real-time only / scheduled only) hides every departure at the stop.")
        }
        return CountPlural.format(OBALoc("stop_page.empty.no_departures_fmt", value: "No departures in the next %d minutes", comment: "Empty state shown when the stop has no upcoming departures within the loaded time window. %d is the number of minutes. Plural forms live in Localizable.stringsdict; the value above is only the not-found fallback."), count: Int(minutesAfter))
    }

    private var actionTitle: String? {
        // A broken bookmark has no retry: the stop ID itself is gone, so refetching
        // it just fails again. The message tells the user to recreate the bookmark.
        if isBrokenBookmark { return nil }
        // Same reasoning as a broken bookmark: the stop ID itself is gone, so a
        // retry re-runs the same failing request. The message is the whole answer.
        if stopIsMissing { return nil }
        if errorText != nil {
            return OBALoc("stop_page.empty.retry", value: "Retry", comment: "Button that retries loading departures after an error.")
        }
        if isFilteredEmpty {
            return OBALoc("stop_page.empty.show_all_routes", value: "Show all routes", comment: "Button that clears the route filter so all routes are shown.")
        }
        if isDepartureFilterEmpty {
            return OBALoc("stop_page.empty.show_all_departure_types", value: "Show all departure types", comment: "Button that resets the Departure Type filter so every departure is shown.")
        }
        return nil
    }

    private func action() {
        if errorText != nil {
            onRetry()
        } else if isFilteredEmpty {
            onShowAllRoutes()
        } else if isDepartureFilterEmpty {
            onShowAllDepartureTypes()
        }
    }
}

private extension View {
    /// `.refreshable`, or nothing. A no-op action isn't enough: `.refreshable` shows its
    /// spinner whatever the action does. Switching branches replaces the list, but
    /// `showToolbarOnBottom` only flips when a map peek is committed into the sheet, as the
    /// page appears, and the list swaps its header rows then anyway.
    @ViewBuilder
    func refreshable(isEnabled: Bool, action: @escaping @Sendable () async -> Void) -> some View {
        if isEnabled {
            refreshable(action: action)
        } else {
            self
        }
    }
}
