//
//  TripPageViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import ActivityKit
import Combine
import CoreLocation
import SwiftUI
import OBAKitCore

/// Hosts `TripPageRootView` and owns every reach into `Application` the page needs —
/// navigation, alarms, bookmarks, schedules, Live Activities.
///
/// The root is `TripPageRootView`, a thin wrapper that applies
/// `.defaultAppStorage(application.userDefaults)` so the page's `@AppStorage`
/// shares the app-group suite with Settings — without it, compact mode and
/// reduced colors on the trip page read `UserDefaults.standard` and stay off.
///
/// Deliberately map-free. Keeping the map out of here is what lets the same page
/// be pushed into a sheet over the map tab's map and embedded in
/// `TripMapHostViewController`, which supplies a map of its own.
final class TripPageViewController: UIHostingController<TripPageRootView>,
    AppContext,
    AlarmBuilderDelegate,
    BookmarkEditorDelegate,
    Idleable,
    StopSheetCollapsibleContent,
    StopSheetSelfChromedContent {

    public let application: Application
    let viewModel: TripViewModel

    /// The stop a shared trip link named as the sharer's exit, or `nil` for every
    /// other way into this screen.
    var destinationStopID: StopID? { viewModel.destinationStopID }

    /// The name of the screen this was pushed from, shown beside the back button.
    private let originTitle: String?

    private var cancellables = Set<AnyCancellable>()
    private var alarmBuilder: AlarmBuilder?
    private var alarmBuilderDeparture: ArrivalDeparture?
    private var isTrackingLiveActivity = false

    /// Test seams for driving Live Activity authorization and failure paths without
    /// requiring ActivityKit entitlements in the test host.
    var liveActivitiesEnabled: () -> Bool = { ActivityAuthorizationInfo().areActivitiesEnabled }
    var startProminentLiveActivity: ((TripAttributes.StaticData, TripAttributes.ContentState) throws -> Void)?

    /// `true` while the sheet showing this page sits at its `.tip` detent. Stored rather than
    /// derived so every `render()` — the 30s refresh drives one — rebuilds the page with the
    /// detent the sheet is actually at instead of resetting it to expanded.
    private var isAtTip = false

    let providesOwnSheetChrome = true

    /// The page is grouped-gray, not `.systemBackground`, so the sheet has to paint the
    /// strip behind its grabber to match or it reads as a white bar across the top.
    let sheetSurfaceColor: UIColor? = .systemGroupedBackground

    /// Initializes a trip page controller with a trip convertible model.
    ///
    /// - Parameters:
    ///   - application: The application context.
    ///   - tripConvertible: The trip model representation.
    ///   - originTitle: The title of the presenting screen.
    ///   - destinationStopID: The optional shared-trip destination stop ID.
    init(
        application: Application,
        tripConvertible: TripConvertible,
        originTitle: String? = nil,
        destinationStopID: StopID? = nil
    ) {
        self.application = application
        self.originTitle = originTitle
        self.viewModel = TripViewModel(
            application: application,
            tripConvertible: tripConvertible,
            destinationStopID: destinationStopID
        )

        // The page's actions capture `self`, which doesn't exist until after
        // `super.init`. Seed with the inert default set and replace immediately.
        super.init(rootView: TripPageRootView(
            viewModel: viewModel,
            userDefaults: application.userDefaults,
            formatters: application.formatters,
            originTitle: originTitle,
            actions: TripPageActions()
        ))

        viewModel.shouldSkipProgrammaticRefresh = { UIAccessibility.isVoiceOverRunning }

        render()
    }

    /// Initializes a trip page controller with an arrival/departure.
    ///
    /// - Parameters:
    ///   - application: The application context.
    ///   - arrivalDeparture: The arrival/departure to display.
    ///   - originTitle: The title of the presenting screen.
    ///   - destinationStopID: The optional shared-trip destination stop ID.
    convenience init(
        application: Application,
        arrivalDeparture: ArrivalDeparture,
        originTitle: String? = nil,
        destinationStopID: StopID? = nil
    ) {
        self.init(
            application: application,
            tripConvertible: TripConvertible(arrivalDeparture: arrivalDeparture),
            originTitle: originTitle,
            destinationStopID: destinationStopID
        )
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        // Hidden here as well as in `viewWillAppear`, so the bar is already gone
        // on the first layout pass.
        hideNavigationBar(animated: false)

        registerForVerticalBarChanges { [weak self] in
            guard let self else { return }
            // Render even while covered: `viewWillAppear` puts the bar back to
            // match `showsSystemNavigationBar` on the way back, and a stale back
            // row would leave the page with two back controls, or none.
            render()
            guard navigationController?.topViewController === stackEntry else { return }
            hideNavigationBar(animated: true)
        }

        // Re-render now that there is a `navigationController` to ask. `init`
        // runs before this page is on anyone's stack, so the back row's glyph
        // was built from an unanswerable question — and a modal would have come
        // up wearing a chevron for the first frame.
        render()

        // Everything the map draws, and the gates the action bar renders from,
        // are derived from these three together.
        //
        // Combined rather than three sinks: `@Published` fires in `willSet`, so a
        // sink that reaches back for `viewModel.tripDetails` reads the PREVIOUS
        // value — nil on the first load. Taking all three from the closure's
        // parameters makes that mistake unavailable. (The same trap cost this
        // branch every vehicle on a stop's first load; see
        // `MapViewController.beginRouteFocus`.)
        viewModel.$tripConvertible
            .combineLatest(viewModel.$tripDetails, viewModel.$routePolylineCoordinates)
            .sink { [weak self] convertible, details, shape in
                guard let self else { return }
                publishMapFocus(convertible: convertible, details: details, shape: shape)
                render(convertible: convertible, details: details)
            }
            .store(in: &cancellables)

        // Published last in a load, after the statuses it dates.
        viewModel.$serverClocks
            .dropFirst()
            .sink { [weak self] clocks in
                guard let self else { return }
                updateVehicleEstimation(
                    convertible: viewModel.tripConvertible,
                    details: viewModel.tripDetails,
                    shape: viewModel.routePolylineCoordinates,
                    serverClocks: clocks
                )
            }
            .store(in: &cancellables)

        vehicleEstimation.onEstimate = { [weak self] estimate in
            guard let self else { return }
            mapFocus.applyVehicleEstimate(estimate)
            let isEstimated = estimate?.isEstimatedPosition ?? false
            if isEstimated != isVehiclePositionEstimated {
                isVehiclePositionEstimated = isEstimated
                render()
            }
        }

        viewModel.$isLoading
            .sink { [weak self] isLoading in self?.refreshBarButton.isEnabled = !isLoading }
            .store(in: &cancellables)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Again on every appearance, not just the first: leaving for a page
        // pushed on top gave that page the bar back. Animated with the pop, so
        // the bar doesn't vanish from the page above at the start of a back swipe.
        hideNavigationBar(animated: animated)
        // Embedded in `TripMapHostViewController`, the page can load and render
        // before the host is on a stack, from a back row with nothing to ask.
        // By now it is, so the row's glyph and the host's title can be right.
        if stackEntry !== self {
            render()
        }
        disableIdleTimer()
        beginUserActivity()
        viewModel.start()
        vehicleEstimation.resume()
        onMapFocusChanged?(mapFocus)
    }

    /// Whether a sheet in the map panel's pile covers this page's sheet.
    private(set) var isCoveredBySheet = false

    /// Stops the refresh while a sheet covers this page, which UIKit doesn't
    /// report as disappearing, and refreshes once it's uncovered.
    func setCoveredBySheet(_ isCovered: Bool) {
        guard isCovered != isCoveredBySheet else { return }
        isCoveredBySheet = isCovered
        if isCovered {
            viewModel.deactivate()
        } else if viewIfLoaded?.window != nil {
            viewModel.start()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        enableIdleTimer()
        viewModel.deactivate()
        vehicleEstimation.pause()

        // Only on the way out of the stack. A modal presented over this page
        // (the alarm bulletin, the bookmark editor) also fires this, and giving
        // the map back then would drop the trip while the rider is still on it.
        if isMovingFromParent {
            onMapFocusChanged?(nil)
        }

        restoreNavigationBar(animated: animated)
    }

    // MARK: - NSUserActivity

    /// The builder's `userInfo` for the published activity, which
    /// `updateUserActivityState(_:)` puts back.
    private var activityUserInfo: [AnyHashable: Any]?

    /// Publishes this trip's `NSUserActivity` for Handoff. The builder leaves it
    /// out of Siri predictions, because a trip ID is single-use, and builds none
    /// for a trip with no `ArrivalDeparture`, such as one opened from a vehicle.
    ///
    /// Internal for tests, which can't let the page appear: that starts the trip's loads.
    func beginUserActivity() {
        guard
            let region = application.regionsService.currentRegion,
            let activity = application.userActivityBuilder?.userActivity(for: viewModel.tripConvertible, region: region)
        else {
            return
        }

        // Stashed first: once the activity is assigned, UIKit may call the override at any save.
        activityUserInfo = activity.userInfo
        self.userActivity = activity
        // Asks UIKit to call `updateUserActivityState(_:)` at its next save.
        activity.needsSave = true
    }

    /// UIKit clears the `userInfo` of an activity a responder owns before calling
    /// this. Without the trip and region, the activity can route only through
    /// `webpageURL`, which a region without a sidecar doesn't have.
    /// See: https://developer.apple.com/documentation/uikit/uiresponder/useractivity
    override func updateUserActivityState(_ activity: NSUserActivity) {
        super.updateUserActivityState(activity)
        if let activityUserInfo {
            activity.addUserInfoEntries(from: activityUserInfo)
        }
    }

    // MARK: - Navigation bar

    /// The back row's refresh button, for when the system bar replaces the row.
    private lazy var refreshBarButton: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: AppSymbol.refresh), primaryAction: UIAction { [weak self] _ in
            self?.viewModel.refresh()
        })
        item.accessibilityLabel = Strings.refresh
        return item
    }()

    /// Internal for tests: stands in for `traitCollection.presentsBarsVertically`,
    /// a system trait a test can't set.
    var presentsBarsVerticallyOverride: Bool?

    /// Whether the bar was hidden before this page hid it, so it can be put back
    /// the way it was. `nil` while the page isn't hiding it.
    private var navigationBarWasHidden: Bool?

    /// The page draws its own back row, so a navigation bar here would be a
    /// second one — and inside the sheet it would impose a top safe area that
    /// eats the sheet's scarce height.
    ///
    /// Only where nothing else decides the bar. The stop sheet's presenter, the
    /// stack's delegate, decides it on every push and pop, from
    /// `providesOwnSheetChrome`; a second owner would fight it.
    ///
    /// Except where `showsSystemNavigationBar`, which shows it instead.
    private func hideNavigationBar(animated: Bool) {
        guard let navigationController, navigationController.delegate == nil else { return }
        if navigationBarWasHidden == nil {
            navigationBarWasHidden = navigationController.isNavigationBarHidden
        }
        navigationController.setNavigationBarHidden(!showsSystemNavigationBar, animated: animated)
    }

    /// `true` when the system puts navigation bars in a vertical column beside the
    /// page (iPhone Duo) and the page was pushed onto an ordinary stack. There the
    /// bar costs the page no height, and its back button belongs in the column with
    /// the tabs — the page's own back row put a second back control, horizontally,
    /// at the top of the page. A sheet's stack has a delegate deciding the bar, and
    /// a modal root closes rather than goes back; both keep the row.
    private var showsSystemNavigationBar: Bool {
        guard presentsBarsVerticallyOverride ?? traitCollection.presentsBarsVertically, let navigationController, navigationController.delegate == nil else { return false }
        return backBehavior == .pop
    }

    /// Hands the bar back when navigation takes this page off screen (#1570):
    /// popped, it goes back the way the host had it; covered by a page pushed on
    /// top, it shows, since that page needs it for its back button, and the host's
    /// state waits for the pop. Not on a modal over the page or a tab switch,
    /// which leave it on top of its stack.
    ///
    /// Popped is read from the stack rather than `isMovingFromParent`, which a
    /// page covered by a push can report too.
    private func restoreNavigationBar(animated: Bool) {
        guard let wasHidden = navigationBarWasHidden, let navigationController else { return }
        if !navigationController.viewControllers.contains(stackEntry) {
            navigationBarWasHidden = nil
            navigationController.setNavigationBarHidden(wasHidden, animated: animated)
        } else if navigationController.topViewController !== stackEntry {
            navigationController.setNavigationBarHidden(false, animated: animated)
        }
    }

    /// The controller that sits on the stack for this page: the
    /// `TripMapHostViewController` it is embedded in, or the page itself.
    ///
    /// Embedded, the page shares the host's `navigationController` but is not one
    /// of its `viewControllers`. Asked about itself, it would read every push on
    /// top of the host as the host being popped.
    private var stackEntry: UIViewController {
        var ancestor = parent
        while let candidate = ancestor {
            if candidate is TripMapHostViewController { return candidate }
            ancestor = candidate.parent
        }
        return self
    }

    // MARK: - Map focus

    /// What the map should be drawing while this page is up. The host decides
    /// which map that is — see `onMapFocusChanged`.
    let mapFocus = TripMapFocus()

    /// Set by whoever owns a map: called with the focus when this page appears
    /// and with `nil` when it leaves the stack.
    var onMapFocusChanged: ((TripMapFocus?) -> Void)?

    /// Set by a host that opens stops itself: the map panel, which shows a stop as a
    /// sheet of its own. `nil` pushes the stop through `ViewRouter`, which needs this
    /// page to be on a navigation stack.
    ///
    /// Called with the same transfer context the pushed stop gets, not yet checked
    /// against the trip highlight setting: whoever builds the stop page does that.
    var onSelectStop: ((StopID, TransferContext?) -> Void)?

    /// Opens a stop the rider tapped: a row in the list, or a stop's dot on
    /// `TripMapHostViewController`'s map, which hands over the row the dot was
    /// drawn from.
    func openStop(_ row: TripStopListModel.Row) {
        // The row's own time, not a lookup by stop ID: a loop route calls at
        // the same stop twice, and the rider tapped one visit in particular.
        let transferContext = TransferContext.toStop(row.stopID, arrivalDate: row.date, from: departure)
        if let onSelectStop {
            onSelectStop(row.stopID, transferContext)
            return
        }
        application.viewRouter.navigateTo(stopID: row.stopID, from: self, transferContext: transferContext)
    }

    /// Set by a host that opens trips itself: the map panel, which shows a trip as
    /// a sheet of its own, and `TripMapHostViewController`, which pushes another
    /// host. `nil` pushes a bare page onto this page's stack, as the map tab's stop
    /// sheet hosts this one.
    var onSelectTrip: ((TripConvertible) -> Void)?

    /// Opens a trip the rider reached from this one: what it starts as, or what
    /// it continues as. See `onSelectTrip`.
    func openTrip(_ convertible: TripConvertible) {
        if let onSelectTrip {
            onSelectTrip(convertible)
            return
        }
        // Can't happen: every host that shows this page without a stack sets the hook.
        guard navigationController != nil else {
            Logger.error("Can't open trip \(convertible.tripID): the trip page isn't on a navigation stack.")
            assertionFailure("A trip page with no stack has no onSelectTrip to open trip \(convertible.tripID).")
            return
        }
        let page = TripPageViewController(application: application, tripConvertible: convertible, originTitle: pageTitle)
        // The map behind this page, if there is one, draws that trip instead.
        // Each page gives the map up in `viewWillDisappear` as it leaves the
        // stack and takes it again in `viewWillAppear`, so Back returns the map
        // to this trip.
        page.onMapFocusChanged = onMapFocusChanged
        application.viewRouter.navigate(to: page, from: self)
    }

    /// Estimates where the trip's vehicle is between polls; see `VehicleEstimationDriver`.
    private lazy var vehicleEstimation = VehicleEstimationDriver(isEnabled: { [weak self] in
        guard let self else { return false }
        return FeatureFlags.isVehicleEstimationEnabled(userDefaults: application.userDefaults)
    })

    /// Whether the map is drawing an estimate, for the card's freshness line.
    private var isVehiclePositionEstimated = false

    private func updateVehicleEstimation(
        convertible: TripConvertible,
        details: TripDetails?,
        shape: [CLLocationCoordinate2D]?,
        serverClocks: [ServerClockSample]
    ) {
        let tripID = convertible.tripID
        let statuses = [convertible.tripStatus, details?.status].compactMap { $0 }
        let vehicleID = String.nilifyBlankValue(convertible.tripStatus?.vehicleID)
            ?? String.nilifyBlankValue(details?.status?.vehicleID)
        vehicleEstimation.update(VehicleEstimationDriver.Input(
            vehicleKey: tripID,
            tripID: tripID,
            vehicleID: vehicleID,
            shape: shape ?? [],
            stopTimes: (details?.stopTimes ?? []).compactMap(TripGeometry.StopTime.init),
            serverTripLength: statuses.first?.totalDistanceAlongTrip,
            fixes: statuses.compactMap { VehicleFix(tripStatus: $0, tripID: tripID) }
        ), serverClocks: serverClocks)
    }

    private func publishMapFocus(
        convertible: TripConvertible,
        details: TripDetails?,
        shape: [CLLocationCoordinate2D]?
    ) {
        let status = convertible.tripStatus

        // The list's own rows, shared destination included, so a shared trip's
        // map marks the same stop as the rider's that the list does.
        let stops = TripStopListModel.make(
            convertible: convertible,
            details: details,
            sharedDestinationStopID: viewModel.destinationStopID
        ).rows

        mapFocus.apply(
            TripMapFocus.Content(
                tripID: convertible.tripID,
                routeColor: convertible.trip?.route?.color ?? ThemeColors.shared.brand,
                routeType: convertible.trip?.route?.routeType ?? .unknown,
                shape: shape ?? [],
                // No status means no reported progress, so the whole shape draws
                // as ahead rather than the map inventing a split point.
                progress: status.flatMap {
                    TripShapeSplit.fraction(
                        distanceAlongTrip: $0.distanceAlongTrip,
                        totalDistanceAlongTrip: $0.totalDistanceAlongTrip
                    )
                },
                stops: stops,
                vehicle: status,
                delay: viewModel.mapDelay(status: status, refreshed: details?.status),
                showsReportedPositions: FeatureFlags.showsRawVehicleFix(userDefaults: application.userDefaults)
            )
        )
    }

    // MARK: - Rendering

    private var departure: ArrivalDeparture? { viewModel.tripConvertible.arrivalDeparture }

    /// Rebuilds the value-typed inputs the page can't observe for itself. The
    /// view model is observed directly by the view, so this is only for the
    /// action gates and the two pieces of state this controller owns.
    private func render() {
        render(convertible: viewModel.tripConvertible, details: viewModel.tripDetails)
    }

    /// Pass `convertible` and `details` directly when calling from a `@Published`
    /// sink, which fires in `willSet` before those properties hold their new values.
    private func render(convertible: TripConvertible, details: TripDetails?) {
        let departure = convertible.arrivalDeparture
        existingAlarm = lookUpAlarm(for: departure)
        // On the controller the stack shows: embedded, the host's bar reads the
        // host's item, and a page pushed over it takes its back title from there.
        stackEntry.title = pageTitle(for: departure)
        stackEntry.navigationItem.rightBarButtonItem = showsSystemNavigationBar ? refreshBarButton : nil
        rootView = TripPageRootView(
            viewModel: viewModel,
            userDefaults: application.userDefaults,
            formatters: application.formatters,
            originTitle: originTitle,
            actions: makeActions(convertible: convertible, details: details),
            backBehavior: backBehavior,
            showsBackRow: !showsSystemNavigationBar,
            hasAlarm: existingAlarm != nil,
            isTrackingLiveActivity: isTrackingLiveActivity,
            isCollapsed: isAtTip,
            isVehiclePositionEstimated: isVehiclePositionEstimated
        )
    }

    /// "Route 10 to Capitol Hill". The page hides its bar, so this mostly isn't
    /// drawn, but it names the page on the back button of anything pushed on top
    /// of it, which otherwise said only "Back", and in the iPhone Duo's side bar.
    private var pageTitle: String? {
        pageTitle(for: departure)
    }

    private func pageTitle(for departure: ArrivalDeparture?) -> String? {
        // `routeShortName` and `tripHeadsign` fall back to the route and trip
        // references, which trap until they've loaded; this runs from `init`.
        guard let departure, (departure.route as Route?) != nil, (departure.trip as Trip?) != nil else { return nil }
        let route = departure.routeShortName
        guard !route.isEmpty else { return nil }
        guard let headsign = departure.tripHeadsign, !headsign.isEmpty else { return route }
        return TripCardView.routeToHeadsign(route, headsign)
    }

    // MARK: - StopSheetCollapsibleContent

    /// Called by `StopSheetPresenter` whenever the sheet's detent changes. At `.tip` the page
    /// drops its pinned action bar, which is taller than that detent, so the peek shows the back
    /// row naming where the trip was opened from instead of a stranded Live Activity button.
    func setAtTip(_ isAtTip: Bool) {
        guard self.isAtTip != isAtTip else { return }
        self.isAtTip = isAtTip
        rootView.isCollapsed = isAtTip
    }

    // MARK: - Back

    /// Which way out this presentation has. See `TripPageBackBehavior`.
    var backBehavior: TripPageBackBehavior {
        TripPageBackBehavior.forStackDepth(navigationController?.viewControllers.count ?? 0)
    }

    /// Set by a host that has to end this page's presentation itself: the map panel's
    /// sheet, which stays up for as long as its route is on `SheetCoordinator`'s stack.
    /// Answers Back when there is nothing to pop to. `nil` falls back to UIKit's
    /// `dismiss`, which is right where UIKit did the presenting.
    var onClose: (() -> Void)?

    /// Back, resolved against the stack rather than assumed.
    ///
    /// The page is pushed from the Stop page and presented from the map sheet,
    /// and `popViewController` only works for the first — as the root of its own
    /// navigation controller it returns nil and leaves the rider pressing a
    /// button that does nothing.
    ///
    /// The map panel's sheet hosts the page with no stack at all, and closes it
    /// through `onClose`.
    private func goBack() {
        switch backBehavior {
        case .pop:
            navigationController?.popViewController(animated: true)
        case .dismiss:
            if let onClose {
                onClose()
                return
            }
            // UIKit forwards this up to whoever did the presenting, so it takes
            // the wrapping navigation controller with it. The Done button
            // `StopPageActionPresenter.presentWrappedInNavigation` installs
            // dismisses the same way.
            dismiss(animated: true)
        }
    }

    /// Constructs the actions available to the trip page based on available departure details and region capabilities.
    /// - Returns: Configured `TripPageActions` for user interactions on the trip sheet.
    private func makeActions(convertible: TripConvertible, details: TripDetails?) -> TripPageActions {
        var actions = TripPageActions()

        let departure = convertible.arrivalDeparture
        let stopID = departure?.stopID ?? details?.stopTimes.first?.stopID
        actions.canSchedule = routeID(convertible: convertible, details: details) != nil
            && ScheduleViewControllerFactory.canPresentSchedule(stopID: stopID, application: application)
        // An alarm already set can always be removed, even once it's too late to set one.
        actions.canAlarm = existingAlarm != nil || (departure.map(canCreateAlarm) ?? false)
        // A Live Activity reports a countdown to a stop. Without a departure
        // there is no stop and nothing to count down to.
        actions.canStartLiveActivity = departure != nil && liveActivitiesEnabled()
        // Only offer the report when a draft can actually be built: a
        // details-backed page whose trip reference did not resolve has no
        // departure and no trip to report, so the action would silently no-op.
        actions.canReportGhostBus = application.features.obaco == .running
            && makeGhostBusReportDraft(convertible: convertible) != nil

        actions.onBack = { [weak self] in self?.goBack() }
        actions.onSelectStop = { [weak self] row in self?.openStop(row) }
        actions.onSelectAdjacentTrip = { [weak self] order in
            self?.viewModel.openAdjacentTrip(order) { [weak self] convertible in
                self?.openTrip(convertible)
            }
        }
        actions.onBookmark = { [weak self] in self?.showBookmarkEditor() }
        actions.onSchedule = { [weak self] in self?.showSchedule() }
        actions.onAlarm = { [weak self] in
            guard let self else { return }
            if let existingAlarm = self.existingAlarm {
                removeAlarm(existingAlarm)
            } else {
                showAlarmPicker()
            }
        }
        actions.onLiveActivity = { [weak self] in self?.startLiveActivity() }
        actions.onReportGhostBus = { [weak self] in self?.showGhostBusReport() }
        // Modal from wherever the page is, as the classic trip panel opens one.
        actions.onSelectAlert = { [weak self] alert in
            guard let self else { return }
            application.viewRouter.navigateTo(alert: alert, from: self)
        }

        return actions
    }

    /// Resolves the route identifier from available departure or trip information.
    private var routeID: RouteID? {
        routeID(convertible: viewModel.tripConvertible, details: viewModel.tripDetails)
    }

    private func routeID(convertible: TripConvertible, details: TripDetails?) -> RouteID? {
        if let departure = convertible.arrivalDeparture {
            return departure.routeID
        }
        if let trip = details?.trip {
            return trip.routeID
        }
        if let trip = convertible.tripDetails?.trip {
            return trip.routeID
        }
        if let trip = convertible.vehicleStatus?.trip {
            return trip.routeID
        }
        return nil
    }

    /// Mirrors `StopViewModel.canCreateAlarm(for:)`. Alarms are an Obaco push
    /// feature, and one that can't be scheduled for a bus already inside the
    /// one-minute floor.
    private func canCreateAlarm(for departure: ArrivalDeparture) -> Bool {
        application.features.obaco == .running
            && application.features.push == .running
            && departure.arrivalDepartureMinutes > 1
    }

    // MARK: - Actions

    /// Presents the schedule for the trip's route, or falls back to the stop schedule
    /// when the region lacks route schedule support and a stop identifier is available.
    private func showSchedule() {
        let stopID = departure?.stopID ?? viewModel.tripDetails?.stopTimes.first?.stopID
        guard let routeID,
              let scheduleVC = ScheduleViewControllerFactory.makeScheduleViewController(
                  routeID: routeID,
                  stopID: stopID,
                  application: application
              )
        else { return }
        present(scheduleVC, animated: true)
    }

    /// Building the draft: prefer `ArrivalDeparture` fields (stop-level context) when a departure
    /// is loaded, falling back to trip-level data from `TripConvertible` otherwise.
    /// Returns nil when there is no departure and the trip reference did not
    /// resolve: without a trip there is no trip ID or route to report.
    private func makeGhostBusReportDraft() -> GhostBusReportDraft? {
        makeGhostBusReportDraft(convertible: viewModel.tripConvertible)
    }

    private func makeGhostBusReportDraft(convertible: TripConvertible) -> GhostBusReportDraft? {
        var draft: GhostBusReportDraft
        if let departure = convertible.arrivalDeparture {
            draft = GhostBusReportDraft(tripID: departure.tripID, serviceDate: departure.serviceDate)
            draft.stopID = departure.stopID
            draft.routeID = departure.routeID
            draft.vehicleID = departure.vehicleID
            draft.stopSequence = departure.stopSequence
            draft.predicted = departure.predicted
            draft.scheduledArrivalAt = departure.scheduledDate
            draft.predictedArrivalAt = departure.predicted ? departure.arrivalDepartureDate : nil
            draft.scheduleDeviationMinutes = departure.deviationFromScheduleInMinutes
            draft.predictionLastUpdatedAt = departure.lastUpdated
        } else {
            // TripConvertible's initializers guarantee exactly one of arrivalDeparture,
            // vehicleStatus, or tripDetails is set, so `serviceDate` always has a
            // non-departure source to resolve from here. Without a departure there is
            // no stop-level context.
            guard let trip = convertible.trip else { return nil }
            draft = GhostBusReportDraft(tripID: trip.id, serviceDate: convertible.serviceDate)
            draft.routeID = trip.routeID
            draft.vehicleID = convertible.vehicleID
        }
        return draft
    }

    private func showGhostBusReport() {
        guard let draft = makeGhostBusReportDraft() else { return }
        let trip = viewModel.tripConvertible.trip

        let context = GhostBusReportContext(
            routeAndHeadsign: [departure?.routeDisplayName ?? trip?.route?.shortName, departure?.tripHeadsign ?? trip?.headsign]
                .compactMap { $0 }
                .joined(separator: " — "),
            stopName: departure?.stop?.name,
            scheduledTimeText: GhostBusReportContext.scheduledTimeText(from: draft.scheduledArrivalAt, formatters: application.formatters),
            vehicleID: draft.vehicleID
        )

        let shareLocationKey = "GhostBusReport.shareLocation"
        application.userDefaults.register(defaults: [shareLocationKey: true])

        let dismissSheet: () -> Void = { [weak self] in self?.presentedViewController?.dismiss(animated: true) }
        let host = UIHostingController(rootView: GhostBusReportView(
            context: context,
            defaultShareLocation: application.userDefaults.bool(forKey: shareLocationKey),
            submit: { [weak self] waitDurationMinutes, comment, shareLocation in
                // `submit` is `async throws`, and `GhostBusReportView.performSubmit` reads a
                // plain return as success and calls `onSubmitted`. A guard failure has to
                // throw, not return, or the rider is told their report went out when it
                // never did. `obacoService` becomes nil if the rider switches to a region
                // without a sidecar while this sheet is open (or if `self` deallocates).
                guard let self, let obacoService = self.application.obacoService else {
                    throw GhostBusReportSubmissionError.serviceUnavailable
                }
                self.application.userDefaults.set(shareLocation, forKey: shareLocationKey)

                var submitted = draft
                submitted.waitDurationMinutes = waitDurationMinutes
                submitted.comment = comment
                if shareLocation, let location = self.application.locationService.currentLocation {
                    submitted.userLatitude = location.coordinate.latitude
                    submitted.userLongitude = location.coordinate.longitude
                }

                do {
                    _ = try await obacoService.postGhostBusReport(submitted, userID: self.application.userUUID)
                } catch APIError.requestFailure(let response) where response.statusCode == 422 {
                    throw GhostBusReportSubmissionError.alreadyReported
                }
            },
            onSubmitted: {
                dismissSheet()
                Self.showGhostBusReportSent()
            },
            onFailure: { [weak self] error in
                // The toast has a window of its own, above this sheet, which stays
                // up so the rider can try again without retyping.
                Task { await self?.application.displayError(error) }
            },
            onDismiss: dismissSheet
        ))

        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(host, animated: true)
    }

    private static func showGhostBusReportSent() {
        LoadingOverlayPresenter.showSuccessAndDismiss(message: OBALoc(
            "trip_page.ghost_bus_report_sent",
            value: "Thanks! Your report was sent.",
            comment: "Confirmation shown after a ghost bus report (a scheduled bus that never came) is submitted."
        ))
    }

    /// Ghost bus report failures with copy of their own. Shown in the error toast
    /// as is, like a network failure — see the `submit` closure in `showGhostBusReport()`.
    enum GhostBusReportSubmissionError: LocalizedError {
        /// The submit closure couldn't reach an Obaco service — the presenting
        /// controller deallocated, or the current region has no Obaco sidecar.
        case serviceUnavailable
        /// The server answered 422: this device already reported the trip.
        case alreadyReported

        var errorDescription: String? {
            switch self {
            case .serviceUnavailable:
                OBALoc(
                    "trip_page.ghost_bus_report_unavailable",
                    value: "This report couldn't be submitted because the reporting service isn't available right now. Please try again later.",
                    comment: "Error shown when a ghost bus report can't be submitted because the region's Obaco service is unreachable."
                )
            case .alreadyReported:
                OBALoc("ghost_bus_report.error.already_reported", value: "It looks like this trip has already been reported from this device.", comment: "Error message when the server rejects a duplicate ghost bus report.")
            }
        }
    }

    private func showBookmarkEditor() {
        guard let departure else { return }
        let editor = EditBookmarkViewController(application: application, arrivalDeparture: departure, bookmark: nil, delegate: self)
        application.viewRouter.present(UINavigationController(rootViewController: editor), from: self)
    }

    private func showAlarmPicker() {
        // Re-checked here, not just at render time: the gate is recomputed on the
        // 30s refresh, so a departure can slip inside the one-minute floor while
        // the button is still on screen.
        guard let departure, canCreateAlarm(for: departure) else { return }

        alarmBuilderDeparture = departure
        alarmBuilder = AlarmBuilder(arrivalDeparture: departure, application: application, delegate: self)
        alarmBuilder?.showBulletin(above: self)
    }

    /// The alarm the rider set on this departure, from this page or the stop page.
    /// The button said "Add alarm" whether or not there was one, so pressing it
    /// again armed a second alarm, and the first couldn't be removed from here.
    ///
    /// Looked up once per `render()`: reading `alarms` decodes the whole store.
    private var existingAlarm: Alarm?

    private var isRemovingAlarm = false

    private func lookUpAlarm(for departure: ArrivalDeparture?) -> Alarm? {
        guard let departure, let regionID = application.currentRegion?.regionIdentifier else { return nil }
        let store = application.userDataStore
        guard !store.alarms.isEmpty else { return nil }
        // As the stop page does: an expired alarm has fired, so it's nothing to remove.
        store.deleteExpiredAlarms()
        return AlarmVisitIdentity.alarm(for: departure, regionID: regionID, in: store.alarms)
    }

    /// Goes through `AlarmRemover`, as the stop page does, which also tells the
    /// stop page underneath to drop its bell.
    private func removeAlarm(_ alarm: Alarm) {
        // A second activation while the delete is in flight would delete and
        // announce twice.
        guard !isRemovingAlarm else { return }
        isRemovingAlarm = true
        Task { @MainActor in
            defer { isRemovingAlarm = false }
            do {
                try await AlarmRemover(application: application).remove(alarm)
            } catch {
                await AlertPresenter.show(error: error, presentingController: self)
                return
            }
            render()
            AccessibilityNotification.Announcement(AlarmVisitIdentity.removedAnnouncement).post()
        }
    }

    // MARK: - AlarmBuilderDelegate

    func alarmBuilderStartedRequest(_ alarmBuilder: AlarmBuilder) {
        LoadingOverlayPresenter.show()
    }

    func alarmBuilder(_ alarmBuilder: AlarmBuilder, alarmCreated alarm: Alarm) {
        // `AlarmBuilder` doesn't persist what it creates. Without this the page
        // can't find the alarm it just set, so the button kept saying "Add alarm".
        application.userDataStore.add(alarm: alarm)

        if alarmBuilder.trackOnLockScreen {
            // Wait until the alarm bulletin finishes dismissing before starting the
            // Live Activity, because a failed request presents an error alert on
            // `self` that UIKit drops if the bulletin is still presented. The
            // activity now starts after the bulletin goes away, not immediately;
            // `self` is weak, so if it's released in that window no activity starts.
            Task { @MainActor [weak self] in
                await alarmBuilder.waitForBulletinDismissal()
                self?.startLiveActivity()
            }
        }

        let message = OBALoc("stop_controller.alarm_created_message", value: "Alarm created", comment: "A message that appears when a user's alarm is created.")
        LoadingOverlayPresenter.showSuccessAndDismiss(message: message)
        render()
    }

    func alarmBuilder(_ alarmBuilder: AlarmBuilder, error: Error) {
        LoadingOverlayPresenter.dismiss()
        // Wait until the alarm bulletin finishes dismissing (`defer` runs after
        // calling this delegate) so presenting the error alert on `self` does
        // not collide with the bulletin's modal dismissal.
        Task { @MainActor [weak self] in
            await alarmBuilder.waitForBulletinDismissal()
            guard let self else { return }
            if error as? PushErrors == .authorizationDenied {
                self.present(UIAlertController.alarmPermissionDenied(application: self.application), animated: true)
            } else {
                await AlertPresenter.show(error: error, presentingController: self)
            }
        }
    }

    // MARK: - BookmarkEditorDelegate

    func bookmarkEditorCancelled(_ viewController: UIViewController) {
        viewController.dismiss(animated: true)
    }

    func bookmarkEditor(_ viewController: UIViewController, editedBookmark bookmark: Bookmark, isNewBookmark: Bool) {
        viewController.dismiss(animated: true)
    }

    // MARK: - Live Activity

    private func startLiveActivity() {
        guard let departure, liveActivitiesEnabled() else { return }

        // `routeShortName` stays raw: it's the identity that bookmark starts,
        // arrival matching and the OBACloud push registration all compare
        // against, and a bookmark can't derive the display name. The card
        // shows `routeDisplayName` so an unresolved route isn't a blank badge.
        let staticData = TripAttributes.StaticData(
            routeShortName: departure.routeShortName,
            routeDisplayName: departure.routeDisplayName,
            routeHeadsign: departure.tripHeadsign ?? "",
            stopID: departure.stopID,
            routeColorHex: departure.route?.color?.toHex(),
            regionID: application.currentRegion?.regionIdentifier ?? 0,
            tripID: departure.tripID
        )

        // Shares the mapping with the bookmark and stop paths rather than
        // hand-rolling a third copy (#1393). Still one arrival: this screen holds
        // a single `departure` and no stop arrival list, so there is no second one
        // to offer — what changes is that a future edit to the mapping reaches
        // here too.
        #if DEBUG
        let contentState = Application.screenshotLiveActivityState() ?? BookmarkActions.contentState(from: [departure])
        #else
        let contentState = BookmarkActions.contentState(from: [departure])
        #endif

        // The same trip can be started from here, the stop page, and the
        // bookmarks list. Without this guard one stop ends up with two Lock
        // Screen cards and two OBACloud push registrations. Re-Track still has to
        // promote, as the other two paths do: after tracking A then B the Island
        // is on B with A demoted to `demotedScore`, so tapping Track on A again
        // must bump A back rather than only re-rendering this screen.
        do {
            if let startProminentLiveActivity {
                try startProminentLiveActivity(staticData, contentState)
            } else if let existing = Activity<TripAttributes>.running(matching: staticData) {
                Logger.info("Live Activity already running for stop \(staticData.stopID) route \(staticData.routeShortName); promoting instead of duplicating.")
                let existingID = existing.id
                Task {
                    await Activity<TripAttributes>.promoteToDynamicIsland(
                        activityID: existingID,
                        state: contentState
                    )
                }
            } else {
                let activity = try Activity<TripAttributes>.requestProminent(
                    staticData: staticData,
                    state: contentState,
                    userDefaults: application.userDefaults
                )
                application.liveActivityTracker.track(activity: activity, metadata: .init(departure))
                Logger.info("Started Live Activity with ID: \(activity.id)")
            }
            isTrackingLiveActivity = true
            render()
        } catch {
            Logger.error("Failed to start Live Activity: \(error)")
            showLiveActivityErrorAlert()
        }
    }
}
