//
//  StopDetailsSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore
import ActivityKit

/// Thin hosting wrapper for `StopDetailsSheetView`. Its only job is to apply
/// `.defaultAppStorage` so the sheet's `@AppStorage` reads and writes the
/// app-group suite (matching the pushed page and the view model) rather than
/// `UserDefaults.standard` — the same job `StopPageRootView` does for the pushed
/// presentation.
///
/// It has to be a separate view. `.defaultAppStorage(_:)` only reaches
/// `AppStorage` instances *below* the view it modifies; a view's own property
/// wrappers resolve against the environment it was handed, so the sheet applying
/// it inside its own body would leave its own `pastCollapsed` bound to
/// `UserDefaults.standard`. Expanding past departures on the map sheet would not
/// carry over to the pushed Stop page, and vice versa.
///
/// It deliberately does NOT observe `StopViewModel` — `StopDetailsSheetView`
/// remains the sole observer, and owns the `@StateObject`/`@State` that give the
/// view model and the presenter their lifetimes.
/// How a stop sheet reaches the map it sits over: it hands over its route chips'
/// focus when it appears, and every arrivals emission after that.
///
/// Closures rather than the display model itself, so the factory decides which
/// sheet route owns the drawing and the sheet doesn't need to know.
struct StopSheetMapLink {
    /// The stop is the one the sheet already knows, if any.
    let show: (StopMapFocus, Stop?) -> Void
    /// `serverClock` is the arrivals response's, for estimating where its vehicles are now.
    let apply: (
        _ arrivals: StopArrivals?, _ isListFiltered: Bool, _ preferences: StopPreferences, _ serverClock: ServerClockSample?
    ) -> Void

    /// For a sheet over no map. Its chips render plain; see `StopMapFocus`.
    static let none = StopSheetMapLink(show: { _, _ in }, apply: { _, _, _, _ in })
}

struct StopDetailsSheetRootView: View {
    /// Forwarded so the route this view was built for stays readable without
    /// instantiating the sheet, both in debug output and to the factory's tests.
    let stopID: StopID

    let makeViewModel: () -> StopViewModel
    let makePresenter: () -> StopPageActionPresenter
    let makeFeedback: () -> DataLoadFeedbackGenerator
    let formatters: Formatters
    let userDefaults: UserDefaults
    var mapLink: StopSheetMapLink = .none

    var body: some View {
        StopDetailsSheetView(
            stopID: stopID,
            viewModel: makeViewModel(),
            presenter: makePresenter(),
            feedback: makeFeedback(),
            formatters: formatters,
            userDefaults: userDefaults,
            mapLink: mapLink
        )
        .defaultAppStorage(userDefaults)
    }
}

/// The Stop page as a native SwiftUI sheet over the map panel.
///
/// It renders the same departures as the pushed screen — through the shared
/// `StopDeparturesSections` — but replaces the navigation bar with a pinned
/// strip holding the stop's actions and Close, the sheet's only chrome.
///
/// This is the only view here that observes `StopViewModel`; the header, the
/// actions and the sections all take plain values, so the view model's
/// refresh and status-timer churn re-evaluates one shallow body.
struct StopDetailsSheetView: View {
    /// The stop this sheet was built for. Stored rather than read off the view
    /// model because the model lives in a `@StateObject` that SwiftUI only
    /// instantiates at render time — this is what identifies the view before
    /// then, both in debug output and to the factory's tests.
    let stopID: StopID

    @Environment(\.isCoveredBySheet) private var isCoveredBySheet
    @StateObject private var viewModel: StopViewModel
    @EnvironmentObject private var coordinator: SheetCoordinator<AppSheetRoute>

    /// `@StateObject`, not a plain `let`, for the same reason `viewModel` is
    /// one: `MapPanelRootView.body` re-evaluates on every map camera update,
    /// annotation change and detent write-back, and each pass rebuilds this view
    /// from the factory. Every modal the presenter opens holds it **weakly**
    /// (`StopPreferencesWrappedView`, `AddBookmarkViewController`,
    /// `EditBookmarkViewController`, `AlarmBuilder`), so a presenter replaced
    /// mid-flow takes Save on the route filter, Cancel on the bookmark editor
    /// and the alarm confirmation down with it. This keeps the first one for the
    /// life of the sheet.
    ///
    /// `@StateObject` rather than `@State` because only its `wrappedValue` is an
    /// autoclosure. `State(wrappedValue:)` takes a plain value, so the factory
    /// ran eagerly in `init` on every one of those parent passes and the result
    /// was thrown away — correct, but wasted allocation on a hot path.
    @StateObject private var presenter: StopPageActionPresenter

    /// The header's route chips decorate themselves from map focus — route
    /// colour, live-vehicle dot, tap-to-highlight. `mapLink` hands it to the
    /// panel's `StopFocusMapDisplayModel`, which fills it in as it draws the
    /// stop's routes. Unwired (`StopSheetMapLink.none`) is a supported mode:
    /// every route reports unfocusable, so the chips render plain, carry no
    /// button trait, and their tap gesture is a no-op. See `StopMapFocus`.
    ///
    /// `@StateObject` so it is one instance for the life of the sheet rather
    /// than a fresh object per body pass. The map model holds it weakly.
    @StateObject private var mapFocus = StopMapFocus()
    private let mapLink: StopSheetMapLink

    @StateObject private var feedback: DataLoadFeedbackGenerator
    private let formatters: Formatters
    private let userDefaults: UserDefaults

    @State private var expandedGroupID: String?
    @State private var donationHidden = false
    /// How far the title has faded into the pinned bar, 0...1. Drives opacity
    /// ONLY — never layout. See the note on `titleFadeDistance`.
    @State private var titleProgress: CGFloat = 0
    /// Distance scrolled from the top. Drives the title fade and the
    /// scroll-to-top button's visibility — never any layout the scroll view can
    /// observe.
    @State private var scrollOffset: CGFloat = 0
    /// The scroll view's container height, used to decide when the rider has
    /// scrolled far enough to offer a way back. Read-only, like `scrollOffset` —
    /// nothing derived from it affects layout.
    @State private var viewportHeight: CGFloat = 0
    @State private var userActivity: NSUserActivity?
    /// Gates the one-shot success haptic to the first arrivals load; later
    /// refreshes are silent.
    @State private var firstLoad = true
    /// Drives the top bar's spinner. Distinct from `viewModel.isLoading`, which
    /// also flips for the ~15s background refresh — the rider did not ask for
    /// that one, so it should not flash chrome at them.
    @State private var isManuallyRefreshing = false

    @AppStorage("StopViewController.pastDeparturesCollapsed") private var pastCollapsed = true

    /// This sheet's own measurements for `StopCollapsedDetent`. Kept here and
    /// published only while nothing covers the sheet: the detent's store is
    /// shared, and a stop stacked over another may have a name that wraps
    /// differently.
    @State private var collapsedMeasurements = StopCollapsedDetent.Measurements()

    init(
        stopID: StopID,
        viewModel: @autoclosure @escaping () -> StopViewModel,
        presenter: @autoclosure @escaping () -> StopPageActionPresenter,
        feedback: @autoclosure @escaping () -> DataLoadFeedbackGenerator,
        formatters: Formatters,
        userDefaults: UserDefaults,
        mapLink: StopSheetMapLink = .none
    ) {
        self.stopID = stopID
        self.mapLink = mapLink
        _viewModel = StateObject(wrappedValue: viewModel())
        _presenter = StateObject(wrappedValue: presenter())
        _feedback = StateObject(wrappedValue: feedback())
        self.formatters = formatters
        self.userDefaults = userDefaults
    }

    /// Built once per body evaluation and threaded down, rather than computed.
    ///
    /// The handler is a 17-field struct of freshly-allocated closures wrapping
    /// three more closure structs. As a computed property the chrome, the header
    /// and the departures list rebuilt it ten times per pass — on a screen the
    /// view model republishes on a per-second status timer — and every closure
    /// identity changed each time, so nothing downstream could diff as equal.
    private func makeNavigation() -> StopPageNavigationHandler {
        presenter.makeNavigationHandler(viewModel: viewModel, closeSheet: { coordinator.pop() })
    }

    // MARK: - Body

    var body: some View {
        // `ScrollViewReader` is a passthrough container: it hands out a proxy and
        // takes no part in layout, so it cannot feed scroll geometry back into
        // the list.
        ScrollViewReader { proxy in
            sheetBody(proxy: proxy)
        }
        .onReceive(viewModel.$isLoading.filter { $0 }) { _ in prepareForLoad() }
    }

    private func sheetBody(proxy: ScrollViewProxy) -> some View {
        let content = StopPageContent(viewModel: viewModel)
        let navigation = makeNavigation()

        return list(content: content, navigation: navigation)
            .listStyle(.plain)
            // No `.refreshable`: a pull at the top of a sheet resizes it. This
            // presentation refreshes from Refresh in the top bar's More menu, and
            // by itself every few seconds.
            //
            // Scroll position drives the title's OPACITY and the scroll-to-top
            // overlay position — never the height of the top bar's inset below.
            // An inset whose height depends on scroll position feeds back on
            // itself: measured on device, collapsing a 170pt header shifted
            // `contentOffset.y + contentInsets.top` by exactly 170, so the metric
            // is not inset-invariant and any mid-range progress oscillates
            // (progress -> inset -> offset -> progress) until the main thread is
            // pegged and the whole app stops responding.
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                track(scrollOffset: offset)
            }
            // A second, separate observation so each stays single-purpose. Like
            // the offset above it is read-only: it feeds a predicate and an
            // overlay, never layout.
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height
            } action: { _, height in
                viewportHeight = height
            }
            // The bar is fixed height, so nothing here resizes as the list
            // scrolls. An inset whose height tracked scroll position is what
            // pegged the main thread here once; a constant one has no such loop.
            .stopSheetChrome {
                topBar(navigation: navigation)
                    // Sizes the collapsed detent; see `StopCollapsedDetent`.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        collapsedMeasurements.topBarHeight = height
                        publishCollapsedMeasurements()
                    }
            }
            // An overlay: it takes no part in the list's layout, so it cannot
            // feed back into scroll geometry.
            .overlay(alignment: .bottomTrailing) { scrollToTopOverlay(proxy: proxy) }
            // The sheet can't be swiped away (#1751), and the system's own
            // escape would only try to; VoiceOver's two-finger scrub closes it
            // as Close does.
            .accessibilityAction(.escape) { coordinator.pop() }
            // Uncovered again: this sheet's measurements size the detent.
            .onChange(of: isCoveredBySheet) { publishCollapsedMeasurements() }
            .stopPageLifecycle(
                viewModel: viewModel,
                userDefaults: userDefaults,
                transientToast: viewModel.transientToast
            )
            .stopDeparturesAccessibility(
                content: content,
                walkMinutes: viewModel.walkTime?.walkMinutes,
                pastCollapsed: pastCollapsed,
                arrivalDepartureFilter: StopPageContent.appliedDepartureFilter(for: viewModel),
                isListFiltered: viewModel.isListFiltered,
                formatters: formatters
            )
            .keepsScreenAwake()
            .environment(\.obaFormatters, formatters)
            .onChange(of: content.routeGroupIDs) { _, ids in reconcileExpandedGroup(against: ids) }
            .refreshesOnForeground(
                // A covered sheet starts when it's uncovered instead.
                onForeground: { if !isCoveredBySheet { Task { await viewModel.start() } } },
                onBackground: { viewModel.deactivate() }
            )
            .onReceive(viewModel.$stop.compactMap { $0 }, perform: publishUserActivity(for:))
            .onReceive(viewModel.$stopArrivals.compactMap { $0 }) { _ in signalFirstLoad() }
            .onAppear { mapLink.show(mapFocus, viewModel.stop) }
            // The emitted values, never `viewModel`'s properties read back:
            // `@Published` emits in `willSet`, so those still hold the old ones.
            .onReceive(
                viewModel.$stopArrivals.combineLatest(viewModel.$isListFiltered, viewModel.$stopPreferences)
            ) { arrivals, isListFiltered, preferences in
                // Read back, unlike `stopArrivals`: the view model sets it before them.
                mapLink.apply(arrivals, isListFiltered, preferences, viewModel.arrivalsServerClock)
            }
            .onReceive(viewModel.$operationError.compactMap { $0 }) { _ in feedback.dataLoad(.failed) }
            .onReceive(viewModel.presentFullSurvey, perform: showFullSurvey(_:))
            .onReceive(viewModel.surveySubmissionError, perform: presenter.showError)
            .onReceive(viewModel.$alarmError.compactMap { $0 }, perform: presenter.showError)
            .onReceive(viewModel.$alarmPermissionDenied.dropFirst().filter { $0 }) { _ in
                showAlarmPermissionDenied()
            }
            .onDisappear(perform: invalidateUserActivity)
    }

    // MARK: - Content

    private func list(content: StopPageContent, navigation: StopPageNavigationHandler) -> some View {
        List {
            headerRows(showsLoadingState: content.showsLoadingState, navigation: navigation)
            departures(content: content, navigation: navigation)
        }
    }

    /// The shared assembly of the departures list. Identical to the one the
    /// pushed page builds apart from `onRetry`: this presentation has no
    /// pull-to-refresh, so a retry goes through the same spinner-floored path as
    /// the top bar's button. And the stale-arrivals notice carries the
    /// "Updated: …" line, which this sheet shows nowhere else.
    private func departuresBuilder(navigation: StopPageNavigationHandler) -> StopDeparturesBuilder {
        StopDeparturesBuilder(
            viewModel: viewModel,
            navigation: navigation,
            userDefaults: userDefaults,
            onRetry: refresh,
            expandedGroupID: $expandedGroupID,
            donationHidden: $donationHidden,
            pastCollapsed: $pastCollapsed,
            showsFreshnessInStaleNotice: true
        )
    }

    private func departures(content: StopPageContent, navigation: StopPageNavigationHandler) -> some View {
        departuresBuilder(navigation: navigation).sections(content: content, walkTime: viewModel.walkTime)
    }

    // MARK: - List actions

    /// A warm refresh usually resolves in well under a frame, so the spinner
    /// would appear and vanish before the eye caught it — reading as "the button
    /// did nothing". Hold it for a floor so the tap always has a visible result.
    private func refresh() {
        guard !isManuallyRefreshing else { return }
        // Set before the `Task`, not inside it. The guard reads synchronously
        // but the task body resumes after a hop, so two taps landing in the
        // same runloop turn would both clear a guard neither had set yet —
        // two refreshes, two spinner floors, racing to reset one flag. Refresh
        // lives in the top bar's More menu and is never disabled, so this guard
        // is the only thing stopping a second tap mid-refresh.
        isManuallyRefreshing = true

        Task {
            let started = ContinuousClock.now
            await StopPageView.refreshAndAnnounce(viewModel: viewModel)

            let elapsed = ContinuousClock.now - started
            if elapsed < Self.minimumSpinnerDuration {
                try? await Task.sleep(for: Self.minimumSpinnerDuration - elapsed)
            }
            isManuallyRefreshing = false
        }
    }

    private func scrollToTop(proxy: ScrollViewProxy) {
        withAnimation {
            proxy.scrollTo(Self.topRowID, anchor: .top)
        }
    }

    // MARK: - Side effects

    private func track(scrollOffset offset: CGFloat) {
        scrollOffset = offset
        titleProgress = StopSheetTitleFade.progress(
            scrollOffset: offset,
            fadeDistance: Self.titleFadeDistance
        )
    }

    /// Sizes the collapsed detent from this sheet, unless another sheet covers it.
    private func publishCollapsedMeasurements() {
        guard !isCoveredBySheet else { return }
        let measurements = collapsedMeasurements
        StopCollapsedDetent.measured.withLock { $0 = measurements }
    }

    private func reconcileExpandedGroup(against ids: Set<String>) {
        if let rid = expandedGroupID, !ids.contains(rid) { expandedGroupID = nil }
    }

    private func publishUserActivity(for stop: Stop) {
        userActivity?.invalidate()
        let activity = presenter.makeSheetUserActivity(stop: stop)
        activity?.becomeCurrent()
        userActivity = activity
    }

    private func invalidateUserActivity() {
        userActivity?.invalidate()
        userActivity = nil
    }

    /// Pre-warms haptic feedback when a load begins; `.success` is only prepared
    /// while `firstLoad` is still pending, whereas `.failed` applies to any load.
    private func prepareForLoad() {
        if firstLoad {
            feedback.prepare(.success)
        }
        feedback.prepare(.failed)
    }

    /// The success haptic fires on the first arrivals load only; later refreshes
    /// are silent.
    private func signalFirstLoad() {
        guard firstLoad else { return }
        firstLoad = false
        feedback.dataLoad(.success)
    }

    private func showFullSurvey(_ payload: StopViewModel.FullSurveyPresentation) {
        presenter.showFullSurvey(
            payload.survey,
            heroResponseID: payload.heroResponseID,
            stop: viewModel.stop,
            stopID: viewModel.stopID
        )
    }

    private func showAlarmPermissionDenied() {
        presenter.showAlarmPermissionDeniedAlert {
            // Reset so a later already-denied attempt re-fires the binding.
            viewModel.clearAlarmPermissionDenied()
        }
    }

    // MARK: - Chrome

    private func topBar(navigation: StopPageNavigationHandler) -> some View {
        StopDetailsSheetTopBar(
            title: viewModel.stop?.name ?? "",
            titleOpacity: Double(titleProgress),
            isRefreshing: isManuallyRefreshing,
            onClose: { coordinator.pop() },
            actions: { actionRow(navigation: navigation) }
        )
    }

    /// Distance scrolled, in points, over which the stop name fades into the
    /// pinned bar. A plain constant: it drives opacity only, so it never needs
    /// to match the header's real height, and keeping it out of layout is what
    /// makes the fade safe.
    private static let titleFadeDistance: CGFloat = 120

    /// How long the refresh spinner stays up at minimum.
    private static let minimumSpinnerDuration: Duration = .milliseconds(600)

    /// The stop's identity block. Scrolls with the list — there is no sticky
    /// chrome below the top bar for it to collide with.
    ///
    /// The map-free header, not `StopPageHeaderView`'s dark map card: this sheet
    /// sits over a live map, so a map thumbnail inside it spends the sheet's
    /// scarce height showing the rider something they can see by looking up.
    /// Close is suppressed because the pinned top bar carries one.
    @ViewBuilder
    private func headerRows(showsLoadingState: Bool, navigation: StopPageNavigationHandler) -> some View {
        Section {
            Group {
                if let stop = viewModel.stop {
                    StopPageSheetHeaderView(
                        stop: stop,
                        walkTime: viewModel.headerWalkTime,
                        bikeTime: viewModel.headerBikeTime,
                        pillDirections: navigation.pillDirections,
                        onClose: { coordinator.pop() },
                        showsCloseButton: false,
                        mapFocus: mapFocus,
                        onTitleBlockHeight: { height in
                            collapsedMeasurements.titleBlockHeight = height
                            publishCollapsedMeasurements()
                        }
                    )
                } else if showsLoadingState {
                    StopPageSheetHeaderPlaceholderView(
                        showsSkeleton: true,
                        onClose: { coordinator.pop() },
                        showsCloseButton: false
                    )
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        // The scroll-to-top target. The id belongs on the Section: a row-level id
        // does not resolve for `ScrollViewReader` in this List. It rides the
        // existing header rather than a zero-height sentinel row, which would pick
        // up the List's minimum row height and leave a visible gap.
        .id(Self.topRowID)
    }

    private func actionRow(navigation: StopPageNavigationHandler) -> some View {
        StopPageActionRow(
            state: StopPageActionRowState(
                hasStop: viewModel.stop != nil,
                routeCount: viewModel.stop?.routes.count ?? 0,
                hasHiddenRoutes: viewModel.stopPreferences.hasHiddenRoutes,
                isListFiltered: viewModel.isListFiltered,
                departureFilter: StopPageContent.appliedDepartureFilter(for: viewModel),
                hasServiceAlerts: !(viewModel.stopArrivals?.serviceAlerts ?? []).isEmpty
            ),
            onSchedule: navigation.showScheduleForStop,
            onSetListFiltered: { filtered in
                viewModel.isListFiltered = filtered
                // Picking "Filtered Routes" opens the picker, matching the
                // pushed presentation's `filterMenu()` — otherwise choosing it
                // on a stop with no saved hidden routes silently does nothing.
                if filtered { navigation.showRouteFilter() }
            },
            onSetDepartureFilter: { viewModel.updateArrivalDepartureFilter($0) },
            onBookmark: { navigation.showBookmarkEditor(nil) },
            onServiceAlerts: navigation.showServiceAlerts,
            onNearbyStops: navigation.showNearbyStops,
            onWalkingDirections: navigation.showWalkingDirections,
            onDirectionsToHere: navigation.showDirectionsToHere,
            onDirectionsFromHere: navigation.showDirectionsFromHere,
            onReportProblem: navigation.showReportProblem,
            isProximityAlertActive: viewModel.proximityAlert != nil,
            onToggleProximityAlert: navigation.toggleProximityAlert,
            onRefresh: refresh,
            refreshStatus: viewModel.statusText
        )
    }

    /// Identifies the header section so `ScrollViewReader` can scroll back to it.
    private static let topRowID = "stop-details-top"

    private var showsScrollToTop: Bool {
        ScrollToTopVisibility.shouldShow(scrollOffset: scrollOffset, viewportHeight: viewportHeight)
    }

    /// The floating "back to top" control, clear of the sheet's bottom edge.
    private func scrollToTopOverlay(proxy: ScrollViewProxy) -> some View {
        ScrollToTopButton(isVisible: showsScrollToTop) { scrollToTop(proxy: proxy) }
            .padding(.trailing, 16)
            .padding(.bottom, 24)
            .animation(.snappy(duration: 0.2), value: showsScrollToTop)
    }
}

// MARK: - Liquid Glass

private extension View {
    /// The pinned top bar, and on iOS 26 the sheet's glass showing through
    /// everything under it.
    ///
    /// One `#available` for all of it: each such branch in a `@ViewBuilder` is
    /// type-erased, and this wraps the whole list on a body that re-runs on
    /// the view model's per-second status timer.
    ///
    /// On iOS 26 the bar is a `safeAreaBar`, which reserves the same fixed room
    /// a `safeAreaInset` does and also gives the list the system's soft scroll
    /// edge beneath it. Where the sheet shows its glass (`showsSheetGlass`:
    /// light mode), clearing the list, and the top bar and departure rows
    /// through `drawsOnSheetGlass`, lets that glass show through the whole sheet
    /// while it's partway up the screen; the system turns it opaque by itself
    /// at full height. In dark mode they stay opaque.
    @ViewBuilder
    func stopSheetChrome(@ViewBuilder top: () -> some View) -> some View {
        if #available(iOS 26.0, *) {
            safeAreaBar(edge: .top, spacing: 0, content: top)
                // A no-op where the sheet is opaque: a List's own background
                // is already transparent in an iOS 26 sheet, which is why the
                // opaque case needs the sheet painted.
                .scrollContentBackground(.hidden)
                .sheetGlassBackground(opaque: Color(uiColor: .systemBackground))
        } else {
            safeAreaInset(edge: .top, spacing: 0, content: top)
        }
    }
}
