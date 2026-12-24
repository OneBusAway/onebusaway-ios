//
//  TripPageViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import ActivityKit
import SwiftUI
import UIKit
import OBAKitCore

/// ClassicUI `UIHostingController` for `TripPageRootView`.
///
/// Hosts the trip screen for `TripMapHostViewController` (shared links, alarms,
/// vehicle search) and classic `StopPageViewController` navigation pushes.
/// Map-panel sheet presentations use native SwiftUI `TripPageSheetView` directly,
/// sharing `TripViewModel`, `TripPageActionPresenter`, and `TripMapFocusDriver`.
///
/// The root is `TripPageRootView`, a thin wrapper that applies
/// `.defaultAppStorage(application.userDefaults)` so the page's `@AppStorage`
/// shares the app-group suite with Settings — without it, compact mode and
/// reduced colors on the trip page read `UserDefaults.standard` and stay off.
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

    private let actionPresenter: TripPageActionPresenter
    let focusDriver: TripMapFocusDriver

    /// The page's observations of `viewModel` and `focusDriver`; see `bindModels()`.
    private var observationTasks: [Task<Void, Never>] = []

    /// How many times the page has been rebuilt. Internal for tests, which check
    /// that a change the page doesn't show doesn't rebuild it.
    private(set) var renderCount = 0

    /// Test seams for driving Live Activity authorization and failure paths without
    /// requiring ActivityKit entitlements in the test host.
    var liveActivitiesEnabled: () -> Bool {
        get { actionPresenter.liveActivitiesEnabled }
        set { actionPresenter.liveActivitiesEnabled = newValue }
    }

    var startProminentLiveActivity: ((TripAttributes.StaticData, TripAttributes.ContentState) throws -> Void)? {
        get { actionPresenter.startProminentLiveActivity }
        set { actionPresenter.startProminentLiveActivity = newValue }
    }

    /// `true` while the sheet showing this page sits at its `.tip` detent.
    private var isAtTip = false

    let providesOwnSheetChrome = true

    /// The page is grouped-gray, not `.systemBackground`, so the sheet has to paint the
    /// strip behind its grabber to match or it reads as a white bar across the top.
    let sheetSurfaceColor: UIColor? = .systemGroupedBackground

    /// Initializes a trip page controller with a trip convertible model.
    init(
        application: Application,
        tripConvertible: TripConvertible,
        originTitle: String? = nil,
        destinationStopID: StopID? = nil,
        transferContext: TransferContext? = nil
    ) {
        self.application = application
        self.originTitle = originTitle
        let viewModel = TripViewModel(
            application: application,
            tripConvertible: tripConvertible,
            destinationStopID: destinationStopID,
            transferContext: transferContext
        )
        self.viewModel = viewModel

        weak var weakSelf: TripPageViewController?
        let presenter = TripPageActionPresenter(
            application: application,
            presentingController: { weakSelf }
        )
        presenter.currentDeparture = { [weak viewModel] in
            viewModel?.tripConvertible.arrivalDeparture
        }
        self.actionPresenter = presenter
        self.focusDriver = TripMapFocusDriver(isEstimationEnabled: {
            FeatureFlags.isVehicleEstimationEnabled(userDefaults: application.userDefaults)
        })

        // The page's actions capture `self`, which doesn't exist until after
        // `super.init`. Seed with the inert default set and replace immediately.
        super.init(rootView: TripPageRootView(
            viewModel: viewModel,
            userDefaults: application.userDefaults,
            formatters: application.formatters,
            originTitle: originTitle,
            actions: TripPageActions()
        ))

        weakSelf = self
        presenter.onStateChanged = { [weak self] in self?.render() }
        viewModel.shouldSkipProgrammaticRefresh = { UIAccessibility.isVoiceOverRunning }

        render()
    }

    /// Initializes a trip page controller with an arrival/departure.
    convenience init(
        application: Application,
        arrivalDeparture: ArrivalDeparture,
        originTitle: String? = nil,
        destinationStopID: StopID? = nil,
        transferContext: TransferContext? = nil
    ) {
        self.init(
            application: application,
            tripConvertible: TripConvertible(arrivalDeparture: arrivalDeparture),
            originTitle: originTitle,
            destinationStopID: destinationStopID,
            transferContext: transferContext
        )
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        observationTasks.forEach { $0.cancel() }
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

        focusDriver.bind(to: viewModel, userDefaults: application.userDefaults)
        bindModels()
    }

    /// Re-renders when something the page is built from changes.
    ///
    /// `apply` runs after the change is stored, so `render()` reads current
    /// values. It tracks only what `render()` passes to the page itself: the
    /// SwiftUI page observes the rest of `viewModel` on its own, and tracking
    /// it here would rebuild the page on every field a load sets.
    private func bindModels() {
        observationTasks.append(observeTracking(
            track: { [weak self] in
                guard let self else { return }
                _ = viewModel.tripConvertible
                _ = viewModel.tripDetails
                _ = focusDriver.isVehiclePositionEstimated
            },
            apply: { [weak self] _ in self?.render() }
        ))

        observationTasks.append(observeTracking(
            track: { [weak self] in self?.viewModel.isLoading ?? false },
            apply: { [weak self] isLoading in self?.refreshBarButton.isEnabled = !isLoading }
        ))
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
        focusDriver.resume()
        onMapFocusChanged?(mapFocus)
    }

    /// Whether a sheet in the map panel's pile covers this page's sheet.
    private(set) var isCoveredBySheet = false

    /// Stops the refresh while a sheet covers this page, and refreshes once uncovered.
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
        focusDriver.pause()

        // Only on the way out of the stack. A modal presented over this page
        // (the bookmark editor, for one) also fires this, and giving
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
        guard let activity = actionPresenter.makeUserActivity(for: viewModel.tripConvertible) else {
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

    // MARK: - Navigation Bar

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
        guard presentsBarsVerticallyOverride ?? traitCollection.presentsBarsVertically,
              let navigationController,
              navigationController.delegate == nil else { return false }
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

    // MARK: - Map Focus & Navigation

    /// What the map should be drawing while this page is up.
    var mapFocus: TripMapFocus { focusDriver.mapFocus }

    /// Set by whoever owns a map: called with the focus when this page appears
    /// and with `nil` when it leaves the stack.
    var onMapFocusChanged: ((TripMapFocus?) -> Void)?

    /// Set by a host that opens stops itself.
    var onSelectStop: ((StopID, TransferContext?) -> Void)?

    /// Opens a stop the rider tapped in the list or on `TripMapHostViewController`'s map.
    func openStop(_ row: TripStopListModel.Row) {
        let transferContext = TransferContext.toStop(row.stopID, arrivalDate: row.date, from: departure)
        if let onSelectStop {
            onSelectStop(row.stopID, transferContext)
            return
        }
        application.viewRouter.navigateTo(stopID: row.stopID, from: self, transferContext: transferContext)
    }

    /// Set by a host that opens adjacent trips itself.
    var onSelectTrip: ((TripConvertible) -> Void)?

    /// Opens a trip the rider reached from this one (previous or next in block).
    func openTrip(_ convertible: TripConvertible) {
        if let onSelectTrip {
            onSelectTrip(convertible)
            return
        }
        guard navigationController != nil else {
            Logger.error("Can't open trip \(convertible.tripID): the trip page isn't on a navigation stack.")
            assertionFailure("A trip page with no stack has no onSelectTrip to open trip \(convertible.tripID).")
            return
        }
        let page = TripPageViewController(application: application, tripConvertible: convertible, originTitle: pageTitle)
        page.onMapFocusChanged = onMapFocusChanged
        application.viewRouter.navigate(to: page, from: self)
    }

    // MARK: - Rendering

    private var departure: ArrivalDeparture? { viewModel.tripConvertible.arrivalDeparture }

    private func render() {
        renderCount += 1
        let convertible = viewModel.tripConvertible
        let departure = convertible.arrivalDeparture
        let existingAlarm = actionPresenter.refreshAlarmState(for: departure, notify: false)
        stackEntry.title = pageTitle(for: departure)
        stackEntry.navigationItem.rightBarButtonItem = showsSystemNavigationBar ? refreshBarButton : nil
        rootView = TripPageRootView(
            viewModel: viewModel,
            userDefaults: application.userDefaults,
            formatters: application.formatters,
            originTitle: originTitle,
            actions: actionPresenter.makeActions(
                viewModel: viewModel,
                convertible: convertible,
                details: viewModel.tripDetails,
                onBack: { [weak self] in self?.goBack() },
                onSelectStop: { [weak self] row in self?.openStop(row) },
                onSelectTrip: { [weak self] convertible in self?.openTrip(convertible) }
            ),
            backBehavior: backBehavior,
            showsBackRow: !showsSystemNavigationBar,
            hasAlarm: existingAlarm != nil,
            isTrackingLiveActivity: actionPresenter.isTrackingLiveActivity,
            isCollapsed: isAtTip,
            isVehiclePositionEstimated: focusDriver.isVehiclePositionEstimated
        )
    }

    private var pageTitle: String? {
        pageTitle(for: departure)
    }

    private func pageTitle(for departure: ArrivalDeparture?) -> String? {
        guard let departure, (departure.route as Route?) != nil, (departure.trip as Trip?) != nil else { return nil }
        let route = departure.routeShortName
        guard !route.isEmpty else { return nil }
        guard let headsign = departure.tripHeadsign, !headsign.isEmpty else { return route }
        return TripCardView.routeToHeadsign(route, headsign)
    }

    // MARK: - StopSheetCollapsibleContent

    func setAtTip(_ isAtTip: Bool) {
        guard self.isAtTip != isAtTip else { return }
        self.isAtTip = isAtTip
        rootView.isCollapsed = isAtTip
    }

    // MARK: - Back

    var backBehavior: TripPageBackBehavior {
        TripPageBackBehavior.forStackDepth(navigationController?.viewControllers.count ?? 0)
    }

    var onClose: (() -> Void)?

    private func goBack() {
        switch backBehavior {
        case .pop:
            navigationController?.popViewController(animated: true)
        case .dismiss:
            if let onClose {
                onClose()
                return
            }
            dismiss(animated: true)
        }
    }

    // MARK: - AlarmBuilderDelegate

    func alarmBuilder(_ alarmBuilder: AlarmBuilder, alarmCreated alarm: Alarm) {
        actionPresenter.alarmBuilder(alarmBuilder, alarmCreated: alarm)
    }

    func alarmBuilder(_ alarmBuilder: AlarmBuilder, error: Error) {
        actionPresenter.alarmBuilder(alarmBuilder, error: error)
    }

    // MARK: - BookmarkEditorDelegate

    func bookmarkEditorCancelled(_ viewController: UIViewController) {
        actionPresenter.bookmarkEditorCancelled(viewController)
    }

    func bookmarkEditor(_ viewController: UIViewController, editedBookmark bookmark: Bookmark, isNewBookmark: Bool) {
        actionPresenter.bookmarkEditor(viewController, editedBookmark: bookmark, isNewBookmark: isNewBookmark)
    }
}
