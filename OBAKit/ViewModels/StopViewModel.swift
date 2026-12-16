//
//  StopViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

// swiftlint:disable file_length

import Foundation
import Combine
import CoreLocation
import UIKit
import UserNotifications
import OBAKitCore

/// Shared ViewModel for the stop arrivals/departures screen.
///
/// Consumed by the SwiftUI stop page and the map panel's stop sheet, and by
/// `StopPageViewController` (UIKit, via Combine `sink`).
/// Contains no UIKit or SwiftUI imports.
@MainActor
class StopViewModel: ObservableObject {

    // MARK: - Published State

    /// The stop being displayed.
    @Published private(set) var stop: Stop?

    /// The survey to render as an inline hero card on this stop, or `nil` for no card.
    /// Recomputed on every stop refresh and after every survey-list refresh — the
    /// `@Published` re-fires per assignment (even nil→nil) so the VC's `$currentSurvey`
    /// sink is the sole driver of survey-row reloads.
    @Published private(set) var currentSurvey: Survey?

    /// Whether the inline donation-request card should be offered on this stop.
    /// Mirrors `DonationsManager.shouldRequestDonations`; read by the SwiftUI Stop
    /// page, which has no `Application` reference of its own. Not `@Published` — the
    /// page re-reads it on the view model's routine refresh churn, and the explicit
    /// dismiss path hides the card immediately via local view state.
    var shouldRequestDonations: Bool {
        environment.shouldRequestDonations
    }

    /// Emits when the inline hero answer succeeds but the survey has remaining
    /// questions. Consumers present the full survey screen with the supplied
    /// `heroResponseID` so the hero isn't re-submitted on retry.
    var presentFullSurvey: AnyPublisher<FullSurveyPresentation, Never> {
        presentFullSurveySubject.eraseToAnyPublisher()
    }
    private let presentFullSurveySubject = PassthroughSubject<FullSurveyPresentation, Never>()

    /// Emits when the inline hero submission fails. Consumers show the alert.
    var surveySubmissionError: AnyPublisher<Error, Never> {
        surveySubmissionErrorSubject.eraseToAnyPublisher()
    }
    private let surveySubmissionErrorSubject = PassthroughSubject<Error, Never>()

    /// Payload for `presentFullSurvey`: the survey, the hero submission id (so
    /// the full screen skips the hero), and the stop coordinate at submission time.
    struct FullSurveyPresentation {
        let survey: Survey
        let heroResponseID: String
        let stopLocation: CLLocationCoordinate2D?
    }

    /// The server clock the latest arrivals carried, for vehicle position
    /// estimation's skew correction. Set before `stopArrivals`, so a sink on that
    /// can read it.
    @Published private(set) var arrivalsServerClock: ServerClockSample?

    /// The arrivals/departures fetched from the server.
    @Published private(set) var stopArrivals: StopArrivals?

    /// What was saved for this stop, shown in place of `stopArrivals` while the
    /// device can't reach the server and nothing live has loaded yet; `nil`
    /// otherwise. Only bookmarked stops are saved (see `SavedArrivalsStore`).
    @Published private(set) var savedArrivals: SavedArrivalsFallback?

    /// On-demand services this stop references, for the on-demand card; see `StopOnDemandServicesLoader`.
    @Published private(set) var onDemandServices: [OnDemandService] = []
    private(set) lazy var onDemandLoader = StopOnDemandServicesLoader { [weak self] in self?.onDemandServices = $0 }

    /// `true` while a network request is in-flight.
    @Published private(set) var isLoading = false

    /// The last time data was successfully loaded. Not `@Published`: no consumer observes
    /// it directly. It feeds `statusText` (via `updateStatus()`, called right after each
    /// assignment) and the `shouldRefresh` threshold check — both internal reads.
    private(set) var lastUpdated: Date?

    /// A human-readable status string (e.g. "Updated 2 min ago").
    @Published private(set) var statusText: String = ""

    /// Non-nil when a network error occurred.
    @Published private(set) var operationError: Error?

    /// User-facing copy for `operationError`. Run through `ErrorClassifier` so a
    /// raw decoding/URL error becomes region-named, actionable text instead of a
    /// developer-facing Foundation string. `operationError` stays raw for
    /// logging.
    var operationErrorMessage: String? {
        guard let operationError else { return nil }
        return ErrorClassifier.classify(
            operationError,
            regionName: environment.currentRegionName,
            isCellularDataRestricted: environment.isCellularDataRestricted
        ).localizedDescription
    }

    /// `true` when a bookmark's stop ID no longer resolves.
    @Published private(set) var isBrokenBookmark = false

    /// `true` when the server has no stop at this ID — a literal 404, or the
    /// `null` body many OBA servers send instead.
    ///
    /// Distinct from `isBrokenBookmark`, which is the subset of this with a
    /// bookmark to repair. A stop opened from a deep link, a search result or a
    /// map pin has no bookmark, but the page still has to reach a terminal state:
    /// without this flag the absence of arrivals is indistinguishable from a
    /// fetch still in flight, and `StopPageContent.showsLoadingState` spins
    /// forever (#1336).
    @Published private(set) var stopIsMissing = false

    /// User-saved preferences for this stop (sort order, hidden routes).
    @Published private(set) var stopPreferences: StopPreferences

    /// `true` when the arrival list should be filtered to the user's preferences.
    @Published var isListFiltered: Bool = true

    /// The app-wide arrival/departure data-type filter (real-time only,
    /// scheduled only, or everything). Seeded from the persisted preference —
    /// which falls back to the white-label default — and written back through
    /// `updateArrivalDepartureFilter(_:)`.
    @Published private(set) var arrivalDepartureFilter: ArrivalDepartureFilter

    /// How many minutes of past arrivals to load.
    let minutesBefore: UInt = 5

    /// How many minutes of future arrivals to load. Increased by "Load More".
    @Published private(set) var minutesAfter: UInt

    /// The time window has been extended at least once and there are still no arrivals,
    /// so auto-extension is exhausted (capped at 12 h).
    @Published private(set) var isLoadMoreExhausted = false

    /// Alarms owned by this stop's departures, keyed by `ArrivalDeparture.id`.
    /// All four alarm entry points (swipe, pill, row icon, trip panel) read and
    /// write through this single index (§4.7).
    @Published private(set) var alarmsByDepartureID: [String: Alarm] = [:]

    /// Bumped when `Formatters.timeZone` changes so clock rows (and the zone
    /// badge) redraw after a late `agencies-with-coverage` response.
    @Published private(set) var formattersTimeZoneGeneration = 0

    /// Non-nil after an alarm create/cancel fails; consumer shows a toast/alert.
    @Published private(set) var alarmError: Error?

    /// Set `true` when the user attempts to create an alarm but notification
    /// permission is already `.denied`; the consumer presents Settings guidance
    /// and then calls `clearAlarmPermissionDenied()`.
    @Published private(set) var alarmPermissionDenied = false

    /// The text of a transient confirmation the SwiftUI stop page shows as a
    /// non-blocking toast, or `nil` for none. Auto-clears after `toastDwell`.
    ///
    /// Carries the message rather than naming the occasion: a Live Activity
    /// starting, a proximity alert being set and the same alert being cancelled
    /// all want the same capsule with different words, and a `Bool` per occasion
    /// would be a third copy of one overlay.
    @Published private(set) var transientToast: String?

    /// The pending auto-dismiss for `transientToast`. Each new signal supersedes
    /// (cancels) it so every confirmation gets its full display window — see
    /// `signalToast(_:)`.
    private var transientToastDismissTask: Task<Void, Never>?

    /// The unexpired destination proximity alert set on this stop, or `nil`.
    ///
    /// Read from the manager rather than stored: the alerts live in
    /// `UserDataStore`, which anything holding the store can mutate, and they
    /// expire 24 hours after they were set. `activeAlert(for:)` already filters
    /// expired ones out, so the menu falls back to "Alert Me" on its own without
    /// this class running a timer.
    @Published private(set) var proximityAlert: ProximityAlert?

    /// The in-flight one-shot survey fetch started by `refreshSurveys()`.
    ///
    /// Held so it can be cancelled on teardown, and so tests have a completion
    /// to await instead of polling for its side effects.
    private(set) var surveyRefreshTask: Task<Void, Never>?

    /// Departure ids with an in-flight `setAlarm`, so a double-tap can't create a
    /// duplicate alarm while the first create is suspended (MainActor-serialized,
    /// so a plain `Set` needs no further synchronization).
    private var alarmSetsInFlight: Set<String> = []

    /// The notification permission `setAlarm` checks before asking for a push ID.
    /// Tests replace it, since the simulator remembers the test host's real answer.
    var notificationAuthorizationStatus: () async -> UNAuthorizationStatus = {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Cache for trip-panel approach timelines, invalidated on each refresh.

    private var alarmFiredCancellable: AnyCancellable?
    private var alarmRemovedCancellable: AnyCancellable?
    private var userDefaultsCancellable: AnyCancellable?
    private var formattersTimeZoneCancellable: AnyCancellable?
    private var proximityAlertsCancellable: AnyCancellable?

    /// Snapshot of the three values behind the header's walk/bike chips and the
    /// chronological divider, so `syncBikeStateFromDefaults()` can tell a real
    /// change from an unrelated settings write.
    private struct BikeState: Equatable {
        let walkingSpeed: Double
        let bikeSpeed: Double
        let bikeModeEnabled: Bool
    }
    private var lastBikeState: BikeState?

    // MARK: - Init Context

    /// Optional bookmark that opened this stop view.
    var bookmarkContext: Bookmark?

    /// Transfer context, when the stop was opened as a transfer destination.
    var transferContext: TransferContext?

    // MARK: - Private

    private let environment: any StopViewModelEnvironment
    let stopID: StopID

    private let surveyOrchestrator: SurveyOrchestrator
    private var heroSubmitInFlight: Bool = false

    private static let defaultMinutesAfter: UInt = 35
    private static let timerInterval: TimeInterval = 15
    private static let refreshThreshold: TimeInterval = 30

    private var refreshTimer: Timer?
    private var statusTimer: Timer?

    /// Coalesces concurrent `refresh()` callers onto a single in-flight network
    /// request so pull-to-refresh and auto-refresh cannot issue duplicate requests.
    private var activeRefreshTask: Task<Void, Never>?

    /// Waiters awaiting `activeRefreshTask` whose tasks have not been cancelled;
    /// cancelling the last remaining waiter cancels the underlying request.
    private var activeRefreshWaiterIDs: Set<UUID> = []

    /// Monotonic token bumped on each refresh start and on `deactivate()` so an
    /// unwinding cancelled or superseded request cannot overwrite newer state.
    private var refreshGeneration: UInt = 0

    /// Monotonic counter incremented on every successful fetch, paired with
    /// `lastAnnouncedRefreshCount` so overlapping rider-initiated refreshes
    /// announce completion at most once.
    private var successfulRefreshCount: UInt = 0
    private var lastAnnouncedRefreshCount: UInt = 0

    /// Gates one-shot work that should run only on the first successful fetch per VM lifetime:
    /// analytics, recent-stops recording, and the "all routes hidden" filter invariant.
    private var hasPerformedInitialStopSetup = false

    /// Debounces feedback-prompt success recording to one per stop view. Safe as
    /// instance state because `StopPageViewController.init` builds exactly one
    /// view model per stop presentation and it stays bound to a single stopID.
    private var hasRecordedReviewSuccess = false

    // MARK: - Init

    init(
        environment: any StopViewModelEnvironment,
        stopID: StopID,
        stop: Stop? = nil,
        bookmarkContext: Bookmark? = nil,
        transferContext: TransferContext? = nil
    ) {
        self.environment = environment
        self.stopID = stopID
        self.stop = stop
        self.bookmarkContext = bookmarkContext
        self.transferContext = transferContext
        self.minutesAfter = StopViewModel.defaultMinutesAfter
        self.arrivalDepartureFilter = environment.effectiveArrivalDepartureFilter
        // Resolve `surveyService` lazily: `CoreApplication.refreshServices()`
        // replaces it on region refresh/change; don't pin a stale instance.
        self.surveyOrchestrator = SurveyOrchestrator(
            surveyServiceProvider: { [environment] in environment.surveyService },
            promptCoordinator: environment.promptCoordinator
        )

        if let currentRegion = environment.currentRegion {
            self.stopPreferences = environment.stopPreferences(stopID: stopID, region: currentRegion)
        } else {
            self.stopPreferences = StopPreferences()
        }

        alarmFiredCancellable = NotificationCenter.default
            .publisher(for: .alarmFired)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildAlarmIndex() }

        // Another screen, such as the trip page, removed an alarm. Posted on the
        // main actor, so the bell goes at once.
        alarmRemovedCancellable = environment.notificationCenter
            .publisher(for: .alarmRemoved)
            .sink { [weak self] notification in
                guard let url = notification.userInfo?[AlarmRemover.alarmURLKey] as? URL else { return }
                self?.dropAlarm(url: url)
            }

        // Settings is presented modally from More, so this VM can outlive a
        // filter change. Re-read the persisted value; skip the write path so
        // we don't echo defaults back at ourselves (#1273).
        //
        // The header's walk/bike chips and the chronological divider are plain
        // computed properties, not `@Published` — a Bike Mode toggle in Settings
        // needs the same fan-out to reach them. `syncBikeStateFromDefaults()`
        // shares this one subscription rather than adding a second, and is a
        // no-op unless one of the three bike-relevant values actually moved —
        // same shape as `syncArrivalDepartureFilterFromDefaults`'s guard, so an
        // unrelated settings write doesn't invalidate the stop page.
        userDefaultsCancellable = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification, object: environment.userDefaults)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncArrivalDepartureFilterFromDefaults()
                self?.syncBikeStateFromDefaults()
            }
        lastBikeState = currentBikeState

        formattersTimeZoneCancellable = NotificationCenter.default
            .publisher(for: .formattersTimeZoneDidChange, object: environment.formatters)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.formattersTimeZoneGeneration += 1 }

        // Posted by `UserDataStore` on every proximity-alert add, delete and
        // expiry — including the ones this page didn't cause, such as a geofence
        // firing in the background and cancelling its own one-shot alert.
        proximityAlertsCancellable = NotificationCenter.default
            .publisher(for: .proximityAlertsDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshProximityAlert() }

        refreshProximityAlert()
    }

    /// Backward-compatible entry point for existing callers that pass `Application` directly.
    convenience init(
        application: Application,
        stopID: StopID,
        stop: Stop? = nil,
        bookmarkContext: Bookmark? = nil,
        transferContext: TransferContext? = nil
    ) {
        self.init(environment: application, stopID: stopID, stop: stop, bookmarkContext: bookmarkContext, transferContext: transferContext)
    }

    isolated deinit {
        refreshTimer?.invalidate()
        statusTimer?.invalidate()
        activeRefreshTask?.cancel()
        surveyRefreshTask?.cancel()
        transientToastDismissTask?.cancel()
    }

    // MARK: - Lifecycle

    /// Call from `viewWillAppear` / `.task`.
    func start() async {
        startStatusTimer()
        startAutoRefresh()
        refreshProximityAlert()
        await refresh()
    }

    /// Call from `viewWillDisappear` / `.onDisappear`.
    func deactivate() {
        stopAutoRefresh()
        stopStatusTimer()
        cancelInFlightRefresh()
    }

    // MARK: - Data Loading

    /// Fetches fresh arrivals/departures from the server, coalescing concurrent
    /// callers (auto-refresh, pull-to-refresh, `start()`) onto a single
    /// in-flight request.
    ///
    /// When the response is empty and the time window has room to grow,
    /// `performRefreshLoop` advances the window iteratively inside the same
    /// coalesced refresh until arrivals appear or the 12 h cap is hit.
    func refresh() async {
        guard !Task.isCancelled else { return }

        let task: Task<Void, Never>
        if let activeRefreshTask {
            task = activeRefreshTask
        } else {
            guard let apiService = environment.apiService else { return }

            refreshGeneration &+= 1
            let generation = refreshGeneration
            isLoading = true

            let newTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.performRefreshLoop(apiService: apiService, generation: generation)
            }
            activeRefreshTask = newTask
            task = newTask
        }

        let waiterID = UUID()
        activeRefreshWaiterIDs.insert(waiterID)
        defer { activeRefreshWaiterIDs.remove(waiterID) }

        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.activeRefreshWaiterIDs.remove(waiterID)
                if self.activeRefreshWaiterIDs.isEmpty {
                    self.activeRefreshTask?.cancel()
                }
            }
        }
    }

    /// Runs a rider-initiated refresh (pull-to-refresh or toolbar Refresh button),
    /// coalescing with any in-flight refresh. Returns `true` for at most one
    /// uncancelled caller when the refresh completes with newly fetched data so
    /// VoiceOver announces the update once.
    @discardableResult
    func refreshFromUserAction() async -> Bool {
        let countBefore = successfulRefreshCount
        await refresh()
        guard !Task.isCancelled,
              successfulRefreshCount != countBefore,
              lastAnnouncedRefreshCount != successfulRefreshCount
        else {
            return false
        }
        lastAnnouncedRefreshCount = successfulRefreshCount
        return true
    }

    private func cancelInFlightRefresh() {
        refreshGeneration &+= 1
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
        activeRefreshWaiterIDs.removeAll()
        isLoading = false
    }

    #if DEBUG
    /// `cancelInFlightRefresh()` without the cancel: the in-flight refresh keeps
    /// running, so a test can show the refresh generation alone keeps its
    /// response from landing.
    func supersedeInFlightRefreshForTesting() {
        refreshGeneration &+= 1
        activeRefreshTask = nil
        activeRefreshWaiterIDs.removeAll()
        isLoading = false
    }
    #endif

    private func performRefreshLoop(apiService: RESTAPIService, generation: UInt) async {
        defer {
            if generation == refreshGeneration {
                isLoading = false
                activeRefreshTask = nil
            }
        }

        while !Task.isCancelled, generation == refreshGeneration {
            let pendingExtensionMinutes = await executeSingleFetch(apiService: apiService, generation: generation)
            guard !Task.isCancelled, generation == refreshGeneration, let additionalMinutes = pendingExtensionMinutes else {
                return
            }
            applyLoadMoreWindow(minutes: additionalMinutes)
        }
    }

    private func executeSingleFetch(apiService: RESTAPIService, generation: UInt) async -> UInt? {
        do {
            let response = try await apiService.getArrivalsAndDeparturesForStop(
                id: stopID,
                minutesBefore: minutesBefore,
                minutesAfter: minutesAfter,
                cachePolicy: FeatureFlags.realtimeCachePolicy(userDefaults: environment.userDefaults)
            )
            guard !Task.isCancelled, generation == refreshGeneration else { return nil }

            let result = response.entry
            guard let loadedStop = result.stop else { return nil }

            arrivalsServerClock = response.serverClock
            applySuccessfulFetch(stop: loadedStop, arrivals: result)
            performInitialStopSetupIfNeeded(for: loadedStop)

            return result.arrivalsAndDepartures.isEmpty ? pendingAutoExtensionAmount() : nil
        } catch let error as APIError where error.indicatesMissingStop {
            guard !Task.isCancelled, generation == refreshGeneration else { return nil }
            handleMissingStop()
            return nil
        } catch {
            guard !Task.isCancelled, generation == refreshGeneration else { return nil }
            // A cancellation isn't a failure the rider watched happen: SwiftUI cancels
            // the `.task` when the stop sheet goes away, which is the same instant the
            // feedback prompt is armed. Counting it would suppress the prompt for the
            // whole session every time someone dismissed a stop mid-load.
            if !error.isCancellation {
                operationError = error
                environment.noteStopLoadFailed()
                showSavedArrivalsIfOffline(after: error, apiService: apiService)
            }
            return nil
        }
    }

    private func handleMissingStop() {
        operationError = nil
        isBrokenBookmark = bookmarkContext != nil
        stopIsMissing = true

        // A stop the server no longer has cannot have departures. Drop whatever an
        // earlier refresh left behind so the page doesn't keep counting down to a
        // bus that isn't coming — the same thing `BookmarkDataLoader` does for the
        // card — and so the freshness label stops claiming a successful update.
        stopArrivals = nil
        savedArrivals = nil
        lastUpdated = nil
        updateStatus()
        onDemandLoader.clear()

        // With a bookmark behind it, a server that has no stop at this ID is the
        // broken-bookmark path: the page explains itself and offers a way out, and
        // it isn't a failure the rider watched happen. Without one — a deep link, a
        // search result, a map pin — there is no bookmark to repair, so the page
        // says the stop is gone and the miss still counts against the prompt.
        //
        // `indicatesMissingStop` covers both shapes the servers use — a literal 404
        // and HTTP 200 with body `null` — so this agrees with the Bookmarks tab
        // (#1336). An empty HTTP 200 is not one of them; it falls through to the
        // general catch as the transient error it is.
        if bookmarkContext == nil {
            environment.noteStopLoadFailed()
        }
    }

    /// Shows what was saved for the stop when `error` means the device
    /// couldn't reach the server, as the bookmark cards do. Only while nothing
    /// live has loaded: departures this page already fetched are at least as
    /// fresh, and stay under the stale-arrivals notice. Nor while the server
    /// has said the stop is gone: saved departures for a stop that no longer
    /// exists would come back the moment the phone drops offline.
    private func showSavedArrivalsIfOffline(after error: Error, apiService: RESTAPIService) {
        guard !stopIsMissing, stopArrivals == nil, let store = environment.savedArrivals else { return }
        savedArrivals = BookmarkArrivalsLoader(savedArrivals: store)
            .savedArrivalsFallback(stopID: stopID, error: error, using: apiService)
        updateStatus()
    }

    private func applySuccessfulFetch(stop: Stop, arrivals: StopArrivals) {
        operationError = nil
        isBrokenBookmark = false
        stopIsMissing = false
        savedArrivals = nil
        lastUpdated = Date()
        successfulRefreshCount &+= 1
        updateStatus()
        // Guard the @Published re-emit. The same VM is bound to a single stopID for
        // its lifetime, so `stop` only meaningfully changes when the server returns
        // new routes/wheelchair info — re-emitting on every refresh would rebuild
        // `StopPageViewController`'s bar items and user activity for no reason.
        if self.stop != stop {
            self.stop = stop
        }
        stopArrivals = arrivals
        onDemandLoader.refresh(for: stop, apiService: environment.apiService)
        rebuildAlarmIndex()
        recomputeCurrentSurvey()
        recordReviewSuccessIfNeeded(arrivals: arrivals)
    }

    /// Records a "success moment" for the feedback prompt: a load that surfaced
    /// at least one real-time arrival the rider could actually see.
    ///
    /// Filters to the displayed list rather than the raw response — crediting a
    /// success for a route the rider has hidden would count something they never
    /// saw. Note that `predicted == true` means the server claims real-time data
    /// for the trip; the predicted timestamps are nilified independently by
    /// `ModelHelpers.nilifyDate`, so this is a claim of freshness, not proof of a
    /// usable time.
    private func recordReviewSuccessIfNeeded(arrivals: StopArrivals) {
        guard !hasRecordedReviewSuccess else { return }

        let visible = arrivals.arrivalsAndDepartures.filter { arrival in
            arrival.hasPlausibleArrivalDepartureDate
                && (!isListFiltered || !stopPreferences.isRouteIDHidden(arrival.routeID))
        }
        guard visible.contains(where: \.predicted) else { return }

        hasRecordedReviewSuccess = true
        environment.reviewPromptPolicy.recordSuccess()
    }

    /// Runs exactly once per VM lifetime on the first successful fetch:
    /// records the stop in recents, fires the `stop_viewed` analytics event, and
    /// re-enforces the "all routes hidden → drop the filter" invariant so a
    /// returning user doesn't land on an empty list.
    private func performInitialStopSetupIfNeeded(for stop: Stop) {
        guard !hasPerformedInitialStopSetup else { return }
        hasPerformedInitialStopSetup = true

        if let region = environment.currentRegion {
            recordRecentStop(stop, region: region)
            reportStopViewed(stop)
        }
        disableFilterIfAllRoutesHidden()
        // Surveys don't change between auto-refreshes; fetch once per stop entry,
        // alongside the other first-fetch-only side effects above.
        refreshSurveys()
    }

    private func refreshSurveys() {
        // `refreshSurveys` records failures on the orchestrator's `lastError`
        // rather than rethrowing. Skip the recompute when it's set so a failed
        // fetch doesn't overwrite the current card. A cooldown-skipped fetch
        // after a prior *success* still recomputes (lastError stays nil);
        // after a prior *failure*, lastError is still set so the recompute is
        // skipped — by then `applySuccessfulFetch` will have already run a
        // recompute on the current survey list, so the card state is still
        // correct.
        surveyRefreshTask = Task { [weak self] in
            guard let self else { return }
            await self.surveyOrchestrator.refreshSurveys()
            guard self.surveyOrchestrator.lastError == nil else { return }
            self.recomputeCurrentSurvey()
        }
    }

    // MARK: - Inline Hero Survey

    /// Updates `currentSurvey` to the survey applicable for this stop right now,
    /// or `nil` if the gate is closed or no survey matches. Called whenever the
    /// stop is refreshed or the survey list is reloaded.
    private func recomputeCurrentSurvey() {
        // `canShowInlineCards()` is session-scoped and flipped by an event that
        // fires at most once per session (same property `shouldRequestDonations`
        // gates on), so reading it here — on a method re-run on every stop
        // refresh — can't erase a survey card the rider is currently looking at.
        guard surveyOrchestrator.isEligible(), environment.promptCoordinator.canShowInlineCards(), let stop else {
            currentSurvey = nil
            return
        }
        let routeIDs = stop.routes.map { $0.id }
        currentSurvey = surveyOrchestrator.findStopSurvey(stopID: stopID, routeIDs: routeIDs)
    }

    /// Submits the hero answer for the currently displayed survey. On success
    /// either clears the card (no remaining questions) or emits
    /// `presentFullSurvey` for the consumer to push the full survey screen.
    /// Errors are surfaced on `surveySubmissionError`.
    func submitHeroAnswer(_ answer: String, stopLocation: CLLocationCoordinate2D?) async {
        guard !heroSubmitInFlight,
              let survey = currentSurvey,
              survey.heroQuestion != nil
        else { return }

        heroSubmitInFlight = true
        defer { heroSubmitInFlight = false }

        do {
            let outcome = try await surveyOrchestrator.submitHero(
                survey: survey,
                answer: answer,
                stopID: stopID,
                stopLocation: stopLocation
            )

            switch outcome {
            case .completed:
                currentSurvey = nil
            case .needsRemainingQuestions(let heroResponseID):
                // Clear the card before handing off to the full-survey screen so
                // a re-tap can't re-submit the hero question while the modal is
                // being presented. The card reappears on the next refresh only
                // if the survey is still applicable.
                currentSurvey = nil
                presentFullSurveySubject.send(.init(
                    survey: survey,
                    heroResponseID: heroResponseID,
                    stopLocation: stopLocation
                ))
            }
        } catch {
            Logger.error("Survey \(survey.id) hero submission failed: \(error)")
            surveySubmissionErrorSubject.send(error)
        }
    }

    /// Dismisses the currently displayed survey card and pushes the next
    /// reminder out. No-op when there is no current survey.
    func dismissCurrentSurvey() {
        guard let survey = currentSurvey else { return }
        surveyOrchestrator.dismiss(survey)
        currentSurvey = nil
    }

    /// Launches the external survey for `survey` (or the current one if `nil`).
    /// The launcher marks the survey completed only when the system actually
    /// opens the URL; on success we recompute the card so it drops from view.
    func launchExternalSurvey(
        _ survey: Survey? = nil,
        onSuccess: @escaping () -> Void = {},
        onFailure: @escaping () -> Void = {}
    ) {
        guard let target = survey ?? currentSurvey else { return }
        let launcher = ExternalSurveyLauncher(surveyService: environment.surveyService)
        launcher.launch(
            survey: target,
            stop: stop,
            onSuccess: { [weak self] in
                self?.recomputeCurrentSurvey()
                onSuccess()
            },
            onFailure: onFailure
        )
    }

    /// Extends the time window and reloads data. Call when the user taps "Load More".
    func loadMoreDepartures() async {
        await loadMore(minutes: 30)
    }

    // MARK: - Preferences

    /// Persists updated stop preferences and re-renders the list.
    func updateStopPreferences(_ prefs: StopPreferences) {
        stopPreferences = prefs
        guard let stop = stop, let region = environment.currentRegion else { return }
        environment.setStopPreferences(prefs, stop: stop, region: region)
        disableFilterIfAllRoutesHidden()
    }

    /// Updates the sort type preference.
    func updateSortType(_ sortType: StopSort) {
        var prefs = stopPreferences
        prefs.sortType = sortType
        updateStopPreferences(prefs)
    }

    /// Persists a new arrival/departure filter and republishes it so both stop
    /// page implementations re-render their departure lists.
    func updateArrivalDepartureFilter(_ filter: ArrivalDepartureFilter) {
        guard filter != arrivalDepartureFilter else { return }
        arrivalDepartureFilter = filter
        environment.setArrivalDepartureFilter(filter)
    }

    /// Re-reads the persisted arrival/departure filter after an external write
    /// (Settings). No-op when the published value already matches — this is the
    /// hot path for `UserDefaults.didChangeNotification` fan-out.
    private func syncArrivalDepartureFilterFromDefaults() {
        let persisted = environment.effectiveArrivalDepartureFilter
        if persisted != arrivalDepartureFilter {
            arrivalDepartureFilter = persisted
        }
    }

    private var currentBikeState: BikeState {
        BikeState(
            walkingSpeed: environment.walkingSpeedMetersPerSecond,
            bikeSpeed: environment.bikeSpeedMetersPerSecond,
            bikeModeEnabled: environment.bikeModeEnabled
        )
    }

    /// `headerWalkTime`/`headerBikeTime`/`walkTime` are plain computed properties,
    /// not `@Published`, so a Bike Mode toggle (or a speed re-sync) made in
    /// Settings needs an explicit nudge to reach the stop page on this same
    /// `UserDefaults.didChangeNotification` fan-out. No-op unless one of the
    /// three values actually moved, so an unrelated settings write — same hot
    /// path as `syncArrivalDepartureFilterFromDefaults` — doesn't invalidate it.
    private func syncBikeStateFromDefaults() {
        let current = currentBikeState
        if current != lastBikeState {
            lastBikeState = current
            objectWillChange.send()
        }
    }

    /// `true` when the user has never saved preferences for this stop, so the
    /// page may seed its sort mode from the app-wide last-used mode. A stop whose
    /// preferences were saved — including one deliberately set back to
    /// Chronological — owns its sort type and must not be re-seeded.
    var hasCustomizedPreferences: Bool {
        guard let region = environment.currentRegion else { return false }
        return environment.hasStopPreferences(stopID: stopID, region: region)
    }

    /// Applies a sort type for display only. Unlike `updateSortType`, this does
    /// not persist, so an untouched stop keeps tracking the app-wide last-used
    /// mode instead of freezing at whatever it happened to be on first view.
    func seedSortType(_ sortType: StopSort) {
        guard stopPreferences.sortType != sortType else { return }
        stopPreferences.sortType = sortType
    }

    /// Saves alarm creation to the user data store.
    func recordAlarmCreated(_ alarm: Alarm) {
        environment.addAlarm(alarm)
    }

    /// Records an alarm created outside the view model (the `AlarmBuilder`
    /// bulletin flow) and indexes it under its departure so open trip panels
    /// flip to "Alarm set" immediately instead of waiting for the next refresh.
    func registerAlarm(_ alarm: Alarm, for arrivalDeparture: ArrivalDeparture) {
        recordAlarmCreated(alarm)
        alarmsByDepartureID[arrivalDeparture.id] = alarm
    }

    /// Returns whether an alarm can be created for the given arrival/departure.
    func canCreateAlarm(for arrivalDeparture: ArrivalDeparture) -> Bool {
        guard
            environment.obacoFeatureStatus == .running,
            environment.pushFeatureStatus == .running
        else { return false }
        return arrivalDeparture.arrivalDepartureMinutes > 1
    }

    // MARK: - Private Helpers

    private func loadMore(minutes: UInt) async {
        if let activeRefreshTask {
            await activeRefreshTask.value
        }
        let previousMinutesAfter = minutesAfter
        applyLoadMoreWindow(minutes: minutes)
        guard minutesAfter > previousMinutesAfter else { return }
        await refresh()
    }

    private func applyLoadMoreWindow(minutes: UInt) {
        let cappedMinutes = min(minutesAfter + minutes, 720)
        minutesAfter = cappedMinutes

        if cappedMinutes >= 720 {
            isLoadMoreExhausted = true
        }
    }

    /// Returns the next time-window increment for empty-result auto-extension,
    /// or `nil` if the window is already at the 12 h cap. Flips
    /// `isLoadMoreExhausted` when the cap is reached.
    private func pendingAutoExtensionAmount() -> UInt? {
        guard minutesAfter < 720 else {
            isLoadMoreExhausted = true
            return nil
        }
        return minutesAfter < 60 ? 60 : minutesAfter < 240 ? 60 : 120
    }

    private func recordRecentStop(_ stop: Stop, region: Region) {
        environment.recordRecentStop(stop, region: region)
    }

    private func reportStopViewed(_ stop: Stop) {
        environment.analytics?.reportStopViewed(
            name: stop.name,
            id: stop.id,
            stopDistance: analyticsDistanceToStop(stop)
        )
    }

    private func disableFilterIfAllRoutesHidden() {
        guard isListFiltered, let stop = stop else { return }
        let allHidden = stop.routes.allSatisfy { stopPreferences.hiddenRoutes.contains($0.id) }
        if allHidden { isListFiltered = false }
    }

    private func analyticsDistanceToStop(_ stop: Stop) -> String {
        Self.analyticsDistanceBucket(userLocation: environment.currentUserLocation, stopLocation: stop.location)
    }

    /// A fix at or above this accuracy (meters) is too coarse to bucket. Matches Android.
    static let analyticsLocationAccuracyThreshold: CLLocationAccuracy = 50

    /// The `User Distance` bucket reported with a stop view. With no fix, a fix
    /// without valid accuracy, or one too coarse to trust, this is `UNKNOWN` rather
    /// than `03200-INFINITY`, so "far away" and "location unknown" stay separate.
    /// The labels must match Android exactly so the dashboards group them together.
    static func analyticsDistanceBucket(userLocation: CLLocation?, stopLocation: CLLocation) -> String {
        guard let userLocation,
              userLocation.horizontalAccuracy >= 0,
              userLocation.horizontalAccuracy < analyticsLocationAccuracyThreshold else {
            return "User Distance: UNKNOWN"
        }
        let distance = userLocation.distance(from: stopLocation)
        switch distance {
        case ..<50:   return "User Distance: 00000-00050m"
        case ..<100:  return "User Distance: 00050-00100m"
        case ..<200:  return "User Distance: 00100-00200m"
        case ..<400:  return "User Distance: 00200-00400m"
        case ..<800:  return "User Distance: 00400-00800m"
        case ..<1600: return "User Distance: 00800-01600m"
        case ..<3200: return "User Distance: 01600-03200m"
        default:      return "User Distance: 03200-INFINITY"
        }
    }

    // MARK: - Auto-Refresh Timer

    private func startAutoRefresh() {
        guard refreshTimer == nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: StopViewModel.timerInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.refreshTimer != nil else { return }
                await self.handleAutoRefreshTimerTick()
            }
        }
    }

    /// Runs one auto-refresh poller tick. Exposed internally so tests can
    /// trigger timer ticks deterministically without waiting `timerInterval`.
    func handleAutoRefreshTimerTick() async {
        guard shouldRefresh else { return }
        await refresh()
    }

    private func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    /// Exposed (rather than `private`) so tests can assert the threshold behavior
    /// without spinning the auto-refresh timer.
    var shouldRefresh: Bool {
        guard let lastUpdated else { return true }
        return abs(lastUpdated.timeIntervalSinceNow) > StopViewModel.refreshThreshold
    }

    // MARK: - Status Timer

    private func startStatusTimer() {
        guard statusTimer == nil else { return }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateStatus()
            }
        }
    }

    private func stopStatusTimer() {
        statusTimer?.invalidate()
        statusTimer = nil
    }

    private func updateStatus() {
        if let savedArrivals {
            // "Offline, scheduled times" once the saved departures have all
            // left and only the timetable has any to show.
            statusText = environment.formatters.savedArrivalsText(
                savedAt: savedArrivals.savedAt,
                isShowingTimetable: savedArrivals.arrivals.allSatisfy { $0.temporalState == .past }
                    && savedArrivals.scheduledDepartures.contains { $0.minutes >= 0 }
            )
            return
        }
        guard let lastUpdated else {
            statusText = ""
            return
        }
        statusText = environment.formatters.updatedText(since: lastUpdated)
    }

    // MARK: - Stop Page: Walk Time

    /// Travel time to this stop at an arbitrary speed. Shared by the header's
    /// walk/bike chips and the mode-aware chronological split.
    private func travelTime(atSpeed speed: Double) -> WalkTimeInfo? {
        WalkTimeInfo.compute(
            from: environment.currentUserLocation,
            to: stop?.location,
            speedMetersPerSecond: speed
        )
    }

    /// Travel time using the mode the user has selected — Bike Mode swaps in the
    /// cycling speed. Drives the chronological reachable/missed split and the
    /// walk-line divider (§4.5).
    var walkTime: WalkTimeInfo? {
        travelTime(atSpeed: environment.effectiveTravelVelocityMetersPerSecond)
    }

    /// Walk time at the user's walking speed — always shown on the header's walk
    /// chip, independent of whether Bike Mode is enabled.
    var headerWalkTime: WalkTimeInfo? {
        travelTime(atSpeed: environment.walkingSpeedMetersPerSecond)
    }

    /// Bike time at the user's cycling speed — always shown on the header's bike
    /// chip, independent of whether Bike Mode is enabled.
    var headerBikeTime: WalkTimeInfo? {
        travelTime(atSpeed: environment.bikeSpeedMetersPerSecond)
    }

    /// Whether `walkTime` above is currently reading bike speed — the chronological
    /// divider's wording ("walk" vs. "bike") must match what actually produced its minutes.
    var isBikeModeEnabled: Bool {
        environment.bikeModeEnabled
    }

    // MARK: - Stop Page: Alarms

    var defaultAlarmLeadTime: Int {
        environment.defaultAlarmLeadTimeMinutes
    }

    func alarm(for arrivalDeparture: ArrivalDeparture) -> Alarm? {
        alarmsByDepartureID[arrivalDeparture.id]
    }

    /// Minutes-before-departure for a persisted alarm, derived from its dates.
    func alarmLeadTimeMinutes(_ alarm: Alarm) -> Int {
        guard let tripDate = alarm.tripDate, let alarmDate = alarm.alarmDate else {
            return AlarmLeadTime.defaultMinutes
        }
        return max(AlarmLeadTime.minimumMinutes, Int(round(tripDate.timeIntervalSince(alarmDate) / 60.0)))
    }

    func setAlarm(for arrivalDeparture: ArrivalDeparture, leadTimeMinutes: Int) async {
        guard
            canCreateAlarm(for: arrivalDeparture),
            !alarmSetsInFlight.contains(arrivalDeparture.id),
            let obacoService = environment.obacoService,
            let pushService = environment.pushService,
            let region = environment.currentRegion,
            let minutes = AlarmLeadTime.clamped(leadTimeMinutes, minutesUntilDeparture: arrivalDeparture.arrivalDepartureMinutes)
        else { return }

        // Reserve this departure before the first `await` so a double-tap can't
        // slip a second create through while the permission/network work is
        // suspended. The check-then-insert is atomic on the MainActor.
        alarmSetsInFlight.insert(arrivalDeparture.id)
        defer { alarmSetsInFlight.remove(arrivalDeparture.id) }

        // Already-denied notification permission is a dead end for departure
        // alarms: pushID() can't yield a deliverable id. Surface Settings
        // guidance instead. (.notDetermined falls through so pushID() triggers
        // the first-time system prompt.)
        if await notificationAuthorizationStatus() == .denied {
            alarmPermissionDenied = true
            return
        }

        do {
            let userPushID = try await pushService.pushID()
            let alarm = try await obacoService.postAlarm(minutesBefore: minutes, arrivalDeparture: arrivalDeparture, userPushID: userPushID)
            alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: arrivalDeparture, regionID: region.regionIdentifier)
            alarm.set(tripDate: arrivalDeparture.arrivalDepartureDate, alarmOffset: minutes)
            recordAlarmCreated(alarm)
            alarmsByDepartureID[arrivalDeparture.id] = alarm
            alarmError = nil
        } catch PushErrors.authorizationDenied {
            // The rider answered "Don't Allow" to the first-time prompt that
            // `pushID()` raised. Same dead end as the `.denied` pre-check above,
            // so surface Settings guidance instead of a generic alarm error.
            alarmPermissionDenied = true
        } catch {
            Logger.error("Alarm create failed for \(arrivalDeparture.id): \(error)")
            alarmError = error
        }
    }

    /// - Returns: Whether the alarm is gone, so the caller can tell the rider.
    @discardableResult
    func cancelAlarm(for arrivalDeparture: ArrivalDeparture) async -> Bool {
        guard let alarm = alarm(for: arrivalDeparture) else { return false }
        // Optimistic removal; restore on failure.
        alarmsByDepartureID[arrivalDeparture.id] = nil
        do {
            // Without an Obaco service this throws rather than delete only the
            // local copy: the server alarm would still fire, and the rider could
            // no longer see or cancel it. One that already fired counts as deleted,
            // with no error banner.
            try await alarmRemover.remove(alarm)
            // A refresh that landed mid-await could have re-inserted this entry
            // (rebuildAlarmIndex ran while the persisted alarm was still present);
            // re-assert the removal now that the alarm is actually deleted.
            alarmsByDepartureID[arrivalDeparture.id] = nil
            alarmError = nil
            return true
        } catch {
            Logger.error("Alarm cancel failed for \(arrivalDeparture.id): \(error)")
            alarmsByDepartureID[arrivalDeparture.id] = alarm
            alarmError = error
            return false
        }
    }

    private var alarmRemover: AlarmRemover {
        AlarmRemover(
            obacoService: environment.obacoService,
            deleteLocalCopy: { [environment] in environment.deleteAlarm($0) },
            notificationCenter: environment.notificationCenter
        )
    }

    /// Drops the bell for an alarm another screen removed.
    private func dropAlarm(url: URL) {
        let remaining = alarmsByDepartureID.filter { $0.value.url != url }
        guard remaining.count != alarmsByDepartureID.count else { return }
        alarmsByDepartureID = remaining
    }

    /// Why an alarm couldn't be cancelled. Surfaced through `alarmError`, which the
    /// hosting controller presents.
    enum AlarmCancellationError: LocalizedError {
        /// No Obaco service for the current region, so the server alarm can't be deleted.
        case serviceUnavailable

        var errorDescription: String? {
            OBALoc(
                "stop_page.alarm_cancel_unavailable",
                value: "This alarm couldn't be cancelled because the alarm service isn't available right now. Please try again later.",
                comment: "Error shown when a departure alarm can't be cancelled because the region's alarm service is unreachable."
            )
        }
    }

    /// Toggle entry point shared by all four alarm surfaces (§4.7).
    func toggleAlarm(for arrivalDeparture: ArrivalDeparture) async {
        if alarm(for: arrivalDeparture) != nil {
            await cancelAlarm(for: arrivalDeparture)
        } else {
            await setAlarm(for: arrivalDeparture, leadTimeMinutes: defaultAlarmLeadTime)
        }
    }

    /// Resets the permission-denied flag after the consumer has presented its
    /// Settings-guidance alert, so a later already-denied attempt re-fires the
    /// binding.
    func clearAlarmPermissionDenied() {
        alarmPermissionDenied = false
    }

    /// How long a toast stays up. Two seconds is a glance; under VoiceOver it
    /// is less than the announcement takes to speak, and a Switch Control user
    /// may need to scan to it, so assistive tech gets long enough to finish.
    nonisolated static func toastDwell(isAssistiveTechRunning: Bool) -> Duration {
        isAssistiveTechRunning ? .seconds(6) : .seconds(2)
    }

    /// Briefly shows `text` as a non-blocking toast on the SwiftUI stop page.
    ///
    /// Called after a successful `Activity.request()`, again when a duplicate
    /// Track attempt is short-circuited — either way the user gets the same
    /// confirmation — and by the proximity-alert flow on set and on cancel.
    ///
    /// Each signal supersedes the pending dismiss rather than racing it: without
    /// the cancellation, a signal arriving late in the previous toast's window
    /// would inherit that toast's imminent dismissal and vanish almost
    /// immediately — leaving the second tap looking like it did nothing.
    func signalToast(_ text: String) {
        transientToastDismissTask?.cancel()
        transientToast = text
        let dwell = Self.toastDwell(isAssistiveTechRunning: UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning)
        transientToastDismissTask = Task { [weak self] in
            do {
                try await Task.sleep(for: dwell)
                // `cancel()` only interrupts the sleep while it is still
                // suspended. Once it has resumed, this continuation is already
                // queued on the main actor behind the newer signal that cancelled
                // it — and that signal has set the text back. Clearing it here
                // would dismiss the *new* toast a moment after it appeared, which
                // is the behaviour the cancellation exists to prevent.
                try Task.checkCancellation()
            } catch {
                // Superseded by a newer signal; that signal's task owns the dismissal.
                return
            }
            self?.transientToast = nil
        }
    }

    /// Re-reads this stop's proximity alert from the manager.
    ///
    /// Called once at construction, on every `.proximityAlertsDidChange`, and by
    /// the presenter after an arming attempt reported one was already set.
    ///
    /// Also on every `start()`, which is not redundant with the notification:
    /// an alert reaching its 24-hour expiry mutates nothing and so posts
    /// nothing, leaving this holding an alert `activeAlert(for:)` has already
    /// stopped returning. Re-reading on each appearance is what flips the menu
    /// back to "Alert Me" for a page left open overnight.
    func refreshProximityAlert() {
        proximityAlert = environment.activeProximityAlert(for: stopID)
    }

    /// Replaces the departure's existing alarm with one created outside the
    /// view model — the trip panel's Change flow re-presents the `AlarmBuilder`
    /// bulletin, which posts a brand-new alarm (Obaco has no update endpoint).
    /// The new alarm is indexed and persisted immediately so the panel never
    /// flips back to "Set an alarm"; the old alarm is then deleted.
    func replaceAlarm(with newAlarm: Alarm, for arrivalDeparture: ArrivalDeparture) async {
        let oldAlarm = alarm(for: arrivalDeparture)
        registerAlarm(newAlarm, for: arrivalDeparture)

        guard let oldAlarm, oldAlarm.url != newAlarm.url else { return }

        if let obacoService = environment.obacoService {
            do {
                try await obacoService.deleteAlarm(url: oldAlarm.url)
            } catch {
                // The new alarm stands either way; the undeleted server alarm
                // may buzz once more but expires with the trip.
                Logger.error("Failed to delete replaced alarm \(oldAlarm.url) from the server: \(error)")
            }
        } else {
            Logger.error("Replaced alarm locally but obacoService is unavailable; server alarm \(oldAlarm.url) may still fire")
        }

        // Drop the old alarm from the persisted store even if the server
        // delete failed: it shares the new alarm's deep link, and a leftover
        // copy would win the next `rebuildAlarmIndex()` and resurrect the old
        // lead time in the UI.
        environment.deleteAlarm(oldAlarm)
    }

    /// Rebuilds the departure-id → alarm index by matching each persisted
    /// alarm's deep link against the current departures. Called after each
    /// successful fetch so expired/foreign alarms fall out naturally.
    private func rebuildAlarmIndex() {
        guard let region = environment.currentRegion,
              let departures = stopArrivals?.arrivalsAndDepartures
        else {
            alarmsByDepartureID = [:]
            return
        }
        // Fast path: `alarms` JSON-decodes the persisted store on every access.
        // With nothing persisted there's no expiry to run and no match to make,
        // so bail before touching `deleteExpiredAlarms()`.
        guard !environment.userAlarms.isEmpty else {
            alarmsByDepartureID = [:]
            return
        }
        environment.deleteExpiredAlarms()
        // Re-read the pruned set once, out of the loop (another decode per access).
        let alarms = environment.userAlarms
        var alarmsByVisit: [AlarmVisitIdentity: Alarm] = [:]
        for alarm in alarms {
            guard let deepLink = alarm.deepLink else { continue }
            alarmsByVisit[AlarmVisitIdentity(deepLink)] = alarm
        }

        var index: [String: Alarm] = [:]
        for departure in departures {
            if let match = alarmsByVisit[AlarmVisitIdentity(departure, regionID: region.regionIdentifier)] {
                index[departure.id] = match
            }
        }
        alarmsByDepartureID = index
    }
}
