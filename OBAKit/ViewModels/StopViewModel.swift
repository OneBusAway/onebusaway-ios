//
//  StopViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Observation
import UIKit
import UserNotifications
import OBAKitCore

/// Shared `@Observable` ViewModel coordinating the stop arrivals/departures screen.
///
/// Delegates arrivals fetching to `StopArrivalsStoreModel`, alarms and proximity
/// alerts to `StopAlarmsCoordinator`, and route/departure filtering to
/// `StopFilterController`, while owning inline hero survey coordination and
/// transient toast presentation.
@MainActor
@Observable
final class StopViewModel {

    // MARK: - Sub-Models

    let arrivalsStore: StopArrivalsStoreModel
    let alarmsCoordinator: StopAlarmsCoordinator
    let filterController: StopFilterController

    // MARK: - Survey & Toast State

    /// The survey to render as an inline hero card on this stop, or `nil`.
    private(set) var currentSurvey: Survey?

    /// Text of a transient confirmation toast shown on the SwiftUI stop page.
    private(set) var transientToast: String?

    /// Payload for `fullSurveyPresentations()`.
    struct FullSurveyPresentation {
        let survey: Survey
        let heroResponseID: String
        let stopLocation: CLLocationCoordinate2D?
    }

    // MARK: - Context & Untracked Internals

    let stopID: StopID

    /// Optional bookmark that opened this stop view.
    @ObservationIgnored var bookmarkContext: Bookmark? {
        get { arrivalsStore.bookmarkContext }
        set { arrivalsStore.bookmarkContext = newValue }
    }

    /// Transfer context, when opened as a transfer destination.
    @ObservationIgnored var transferContext: TransferContext?

    /// In-flight one-shot survey fetch started during initial stop setup.
    @ObservationIgnored private(set) var surveyRefreshTask: Task<Void, Never>?

    @ObservationIgnored private let environment: any StopViewModelEnvironment
    @ObservationIgnored private let surveyOrchestrator: SurveyOrchestrator
    @ObservationIgnored let announcementPolicy = AccessibleAnnouncementPolicy()
    @ObservationIgnored private var heroSubmitInFlight = false
    @ObservationIgnored private var transientToastDismissTask: Task<Void, Never>?
    @ObservationIgnored private let fullSurveyBroadcaster = AsyncEventBroadcaster<FullSurveyPresentation>()
    @ObservationIgnored private let surveyErrorBroadcaster = AsyncEventBroadcaster<Error>()

    // MARK: - Init & Deinit

    init(
        environment: any StopViewModelEnvironment,
        stopID: StopID,
        stop: Stop? = nil,
        bookmarkContext: Bookmark? = nil,
        transferContext: TransferContext? = nil
    ) {
        self.environment = environment
        self.stopID = stopID
        self.transferContext = transferContext

        let arrivalsStore = StopArrivalsStoreModel(
            environment: environment,
            stopID: stopID,
            stop: stop,
            bookmarkContext: bookmarkContext
        )
        let filterController = StopFilterController(environment: environment, stopID: stopID)
        let alarmsCoordinator = StopAlarmsCoordinator(
            environment: environment,
            stopID: stopID,
            departuresProvider: { [weak arrivalsStore] in
                arrivalsStore?.stopArrivals?.arrivalsAndDepartures
            }
        )

        self.arrivalsStore = arrivalsStore
        self.filterController = filterController
        self.alarmsCoordinator = alarmsCoordinator

        self.surveyOrchestrator = SurveyOrchestrator(
            surveyServiceProvider: { [environment] in environment.surveyService },
            promptCoordinator: environment.promptCoordinator
        )

        arrivalsStore.isRouteVisibleInList = { [weak filterController] routeID in
            filterController?.isRouteVisible(routeID) ?? true
        }
        arrivalsStore.onFetchApplied = { [weak self] in
            self?.alarmsCoordinator.rebuildAlarmIndex()
            self?.recomputeCurrentSurvey()
        }
        arrivalsStore.onInitialStopSetup = { [weak self] loadedStop in
            self?.filterController.disableFilterIfAllRoutesHidden(for: loadedStop)
            self?.refreshSurveys()
        }
    }

    /// Convenience initializer for callers passing `Application` directly.
    convenience init(
        application: Application,
        stopID: StopID,
        stop: Stop? = nil,
        bookmarkContext: Bookmark? = nil,
        transferContext: TransferContext? = nil
    ) {
        self.init(
            environment: application,
            stopID: stopID,
            stop: stop,
            bookmarkContext: bookmarkContext,
            transferContext: transferContext
        )
    }

    isolated deinit {
        surveyRefreshTask?.cancel()
        transientToastDismissTask?.cancel()
        fullSurveyBroadcaster.finish()
        surveyErrorBroadcaster.finish()
    }

    // MARK: - Forwarded Arrivals State & Actions

    var stop: Stop? { arrivalsStore.stop }
    var arrivalsServerClock: ServerClockSample? { arrivalsStore.arrivalsServerClock }
    var stopArrivals: StopArrivals? { arrivalsStore.stopArrivals }
    var savedArrivals: SavedArrivalsFallback? { arrivalsStore.savedArrivals }
    var hasServiceAlerts: Bool { arrivalsStore.hasServiceAlerts }
    var hasSavedArrivals: Bool { arrivalsStore.hasSavedArrivals }
    var onDemandServices: [OnDemandService] { arrivalsStore.onDemandServices }
    var onDemandLoader: StopOnDemandServicesLoader { arrivalsStore.onDemandLoader }
    var isLoading: Bool { arrivalsStore.isLoading }
    var lastUpdated: Date? { arrivalsStore.lastUpdated }
    var statusText: String { arrivalsStore.statusText }
    var operationError: Error? { arrivalsStore.operationError }
    var operationErrorCount: UInt { arrivalsStore.operationErrorCount }
    var operationErrorMessage: String? { arrivalsStore.operationErrorMessage }
    var isBrokenBookmark: Bool { arrivalsStore.isBrokenBookmark }
    var stopIsMissing: Bool { arrivalsStore.stopIsMissing }
    var minutesBefore: UInt { arrivalsStore.minutesBefore }
    var minutesAfter: UInt { arrivalsStore.minutesAfter }
    var isLoadMoreExhausted: Bool { arrivalsStore.isLoadMoreExhausted }
    var formattersTimeZoneGeneration: Int { arrivalsStore.formattersTimeZoneGeneration }
    var statusTickGeneration: UInt { arrivalsStore.statusTickGeneration }
    var shouldRefresh: Bool { arrivalsStore.shouldRefresh }
    var shouldRequestDonations: Bool { environment.shouldRequestDonations }

    /// Starts periodic refresh/status tasks, refreshes proximity alerts, and fetches departures.
    func start() async {
        alarmsCoordinator.refreshProximityAlert()
        await arrivalsStore.start()
    }

    /// Stops periodic refresh/status tasks and cancels any in-flight refresh.
    func deactivate() { arrivalsStore.deactivate() }

    /// Fetches fresh arrivals/departures, coalescing concurrent callers.
    func refresh() async { await arrivalsStore.refresh() }

    /// Runs a rider-initiated refresh and returns `true` for at most one caller when new data lands.
    @discardableResult
    func refreshFromUserAction() async -> Bool { await arrivalsStore.refreshFromUserAction() }

    /// Upcoming arrivals matching the active route filter, excluding buses that have already departed.
    var visibleUpcomingArrivals: [ArrivalDeparture] {
        let arrivals = arrivalsStore.stopArrivals?.arrivalsAndDepartures ?? []
        return AccessibleAnnouncementPolicy.eligibleUpcomingArrivals(
            from: arrivals,
            isRouteVisible: { filterController.isRouteVisible($0) }
        )
    }

    /// Extends the departure time window and reloads.
    func loadMoreDepartures() async { await arrivalsStore.loadMoreDepartures() }

    /// Runs one auto-refresh poller tick if stale.
    func handleAutoRefreshTimerTick() async { await arrivalsStore.handleAutoRefreshTimerTick() }

    #if DEBUG
    func supersedeInFlightRefreshForTesting() { arrivalsStore.supersedeInFlightRefreshForTesting() }
    #endif

    // MARK: - Forwarded Filter & Travel Time State

    var stopPreferences: StopPreferences { filterController.stopPreferences }

    var isListFiltered: Bool {
        get { filterController.isListFiltered }
        set { filterController.isListFiltered = newValue }
    }

    var arrivalDepartureFilter: ArrivalDepartureFilter { filterController.arrivalDepartureFilter }
    var hasCustomizedPreferences: Bool { filterController.hasCustomizedPreferences }
    var walkTime: WalkTimeInfo? { filterController.walkTime(to: stop?.location) }
    var headerWalkTime: WalkTimeInfo? { filterController.headerWalkTime(to: stop?.location) }
    var headerBikeTime: WalkTimeInfo? { filterController.headerBikeTime(to: stop?.location) }
    var isBikeModeEnabled: Bool { filterController.isBikeModeEnabled }

    func updateStopPreferences(_ prefs: StopPreferences) { filterController.updateStopPreferences(prefs, stop: stop) }
    func updateSortType(_ sortType: StopSort) { filterController.updateSortType(sortType, stop: stop) }
    func updateArrivalDepartureFilter(_ filter: ArrivalDepartureFilter) { filterController.updateArrivalDepartureFilter(filter) }
    func seedSortType(_ sortType: StopSort) { filterController.seedSortType(sortType) }

    // MARK: - Forwarded Alarm & Proximity Alert State

    typealias AlarmCancellationError = StopAlarmsCoordinator.AlarmCancellationError

    var alarmsByDepartureID: [String: Alarm] { alarmsCoordinator.alarmsByDepartureID }
    var alarmError: Error? { alarmsCoordinator.alarmError }
    func alarmErrors() -> AsyncStream<Error> { alarmsCoordinator.alarmErrors() }
    var alarmPermissionDenied: Bool { alarmsCoordinator.alarmPermissionDenied }
    var proximityAlert: ProximityAlert? { alarmsCoordinator.proximityAlert }
    var defaultAlarmLeadTime: Int { alarmsCoordinator.defaultAlarmLeadTime }

    var notificationAuthorizationStatus: () async -> UNAuthorizationStatus {
        get { alarmsCoordinator.notificationAuthorizationStatus }
        set { alarmsCoordinator.notificationAuthorizationStatus = newValue }
    }

    func alarm(for arrivalDeparture: ArrivalDeparture) -> Alarm? { alarmsCoordinator.alarm(for: arrivalDeparture) }
    func alarmLeadTimeMinutes(_ alarm: Alarm) -> Int { alarmsCoordinator.alarmLeadTimeMinutes(alarm) }
    func canCreateAlarm(for arrivalDeparture: ArrivalDeparture) -> Bool { alarmsCoordinator.canCreateAlarm(for: arrivalDeparture) }
    func recordAlarmCreated(_ alarm: Alarm) { alarmsCoordinator.recordAlarmCreated(alarm) }
    func registerAlarm(_ alarm: Alarm, for arrivalDeparture: ArrivalDeparture) { alarmsCoordinator.registerAlarm(alarm, for: arrivalDeparture) }
    func setAlarm(for arrivalDeparture: ArrivalDeparture, leadTimeMinutes: Int) async { await alarmsCoordinator.setAlarm(for: arrivalDeparture, leadTimeMinutes: leadTimeMinutes) }
    @discardableResult
    func cancelAlarm(for arrivalDeparture: ArrivalDeparture) async -> Bool { await alarmsCoordinator.cancelAlarm(for: arrivalDeparture) }
    func toggleAlarm(for arrivalDeparture: ArrivalDeparture) async { await alarmsCoordinator.toggleAlarm(for: arrivalDeparture) }
    func clearAlarmPermissionDenied() { alarmsCoordinator.clearAlarmPermissionDenied() }
    func replaceAlarm(with newAlarm: Alarm, for arrivalDeparture: ArrivalDeparture) async { await alarmsCoordinator.replaceAlarm(with: newAlarm, for: arrivalDeparture) }
    func refreshProximityAlert() { alarmsCoordinator.refreshProximityAlert() }

    // MARK: - Inline Hero Survey

    /// Returns a stream of full-survey presentations when a hero answer leaves remaining questions.
    func fullSurveyPresentations() -> AsyncStream<FullSurveyPresentation> { fullSurveyBroadcaster.stream() }

    /// Returns a stream of errors thrown while submitting an inline hero answer.
    func surveySubmissionErrors() -> AsyncStream<Error> { surveyErrorBroadcaster.stream() }

    private func refreshSurveys() {
        surveyRefreshTask = Task { [weak self] in
            guard let self else { return }
            await self.surveyOrchestrator.refreshSurveys()
            guard self.surveyOrchestrator.lastError == nil else { return }
            self.recomputeCurrentSurvey()
        }
    }

    private func recomputeCurrentSurvey() {
        guard surveyOrchestrator.isEligible(), environment.promptCoordinator.canShowInlineCards(), let stop else {
            if currentSurvey != nil { currentSurvey = nil }
            return
        }
        currentSurvey = surveyOrchestrator.findStopSurvey(stopID: stopID, routeIDs: stop.routes.map(\.id))
    }

    /// Submits the hero answer for `currentSurvey`.
    func submitHeroAnswer(_ answer: String, stopLocation: CLLocationCoordinate2D?) async {
        guard !heroSubmitInFlight, let survey = currentSurvey, survey.heroQuestion != nil else { return }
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
                currentSurvey = nil
                fullSurveyBroadcaster.send(.init(survey: survey, heroResponseID: heroResponseID, stopLocation: stopLocation))
            }
        } catch {
            Logger.error("Survey \(survey.id) hero submission failed: \(error)")
            surveyErrorBroadcaster.send(error)
        }
    }

    /// Dismisses the currently displayed survey card and pushes the reminder out.
    func dismissCurrentSurvey() {
        guard let survey = currentSurvey else { return }
        surveyOrchestrator.dismiss(survey)
        currentSurvey = nil
    }

    /// Launches the external survey for `survey` (or `currentSurvey` if `nil`).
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

    // MARK: - Transient Toast & Analytics Helpers

    /// How long a toast stays visible, extended when assistive technology is active.
    nonisolated static func toastDwell(isAssistiveTechRunning: Bool) -> Duration {
        isAssistiveTechRunning ? .seconds(6) : .seconds(2)
    }

    /// Briefly shows `text` as a non-blocking toast on the SwiftUI stop page.
    func signalToast(_ text: String) {
        transientToastDismissTask?.cancel()
        transientToast = text
        let dwell = Self.toastDwell(isAssistiveTechRunning: UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning)
        transientToastDismissTask = Task { [weak self] in
            do {
                try await Task.sleep(for: dwell)
                try Task.checkCancellation()
            } catch {
                return
            }
            self?.transientToast = nil
        }
    }

    static let analyticsLocationAccuracyThreshold = StopArrivalsStoreModel.analyticsLocationAccuracyThreshold

    static func analyticsDistanceBucket(userLocation: CLLocation?, stopLocation: CLLocation) -> String {
        StopArrivalsStoreModel.analyticsDistanceBucket(userLocation: userLocation, stopLocation: stopLocation)
    }
}
