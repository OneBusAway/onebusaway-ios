//
//  TripPageActionPresenter.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import ActivityKit
import Combine
import SwiftUI
import UIKit
import OBAKitCore

/// Owns every action flow and modal presentation for the trip screen: alarms,
/// bookmarks, schedules, Live Activities, ghost bus reports, trip sharing, and
/// service alerts.
///
/// Extracted from `TripPageViewController` so both the native SwiftUI
/// `TripPageSheetView` and the ClassicUI `TripPageViewController` share one
/// tested implementation.
@MainActor
final class TripPageActionPresenter: NSObject,
    ObservableObject,
    AlarmBuilderDelegate,
    BookmarkEditorDelegate {

    let application: Application
    let presentingController: () -> UIViewController?

    /// Test seams for driving Live Activity authorization and failure paths without
    /// requiring ActivityKit entitlements in the test host.
    var liveActivitiesEnabled: () -> Bool = { ActivityAuthorizationInfo().areActivitiesEnabled }
    var startProminentLiveActivity: ((TripAttributes.StaticData, TripAttributes.ContentState) throws -> Void)?

    /// Whether a Live Activity was started for this trip during the screen's lifetime.
    @Published private(set) var isTrackingLiveActivity = false

    /// The alarm the rider currently has set for this departure, if any.
    @Published private(set) var existingAlarm: Alarm?

    /// Notified when `existingAlarm` or `isTrackingLiveActivity` changes so
    /// UIKit hosts (e.g. `TripPageViewController`) can rebuild `rootView`.
    var onStateChanged: (() -> Void)?

    /// Resolves the active departure for delegate callbacks (e.g. `AlarmBuilderDelegate`)
    /// when `showAlarmPicker` was bypassed in tests.
    var currentDeparture: (() -> ArrivalDeparture?)?

    /// Readable by tests, which start the alarm through it: the picker's card needs a
    /// foreground-active scene, which a CI runner's test host doesn't have.
    private(set) var alarmBuilder: AlarmBuilder?
    private var alarmBuilderDeparture: ArrivalDeparture?
    private var isRemovingAlarm = false
    private var tripSharingCoordinator: TripSharingCoordinator?

    init(application: Application, presentingController: @escaping () -> UIViewController?) {
        self.application = application
        self.presentingController = presentingController
        super.init()
    }

    // MARK: - Capability Gates

    /// Resolves the route identifier from available departure or trip details.
    func routeID(convertible: TripConvertible, details: TripDetails?) -> RouteID? {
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

    /// Whether a route or stop schedule can be presented for the current trip state.
    func canSchedule(convertible: TripConvertible, details: TripDetails?) -> Bool {
        let stopID = convertible.arrivalDeparture?.stopID ?? details?.stopTimes.first?.stopID
        return routeID(convertible: convertible, details: details) != nil
            && ScheduleViewControllerFactory.canPresentSchedule(stopID: stopID, application: application)
    }

    /// Mirrors `StopViewModel.canCreateAlarm(for:)`. Alarms require Obaco + push
    /// and a departure more than one minute away.
    func canCreateAlarm(for departure: ArrivalDeparture) -> Bool {
        application.features.obaco == .running
            && application.features.push == .running
            && departure.arrivalDepartureMinutes > 1
    }

    /// Whether the alarm button should be visible (an existing alarm can always be removed).
    func canAlarm(for departure: ArrivalDeparture?) -> Bool {
        existingAlarm != nil || (departure.map(canCreateAlarm) ?? false)
    }

    /// Whether Live Activity tracking is supported and a departure exists to count down to.
    func canStartLiveActivity(for departure: ArrivalDeparture?) -> Bool {
        departure != nil && liveActivitiesEnabled()
    }

    /// Whether a ghost bus report can be filed for this trip.
    func canReportGhostBus(convertible: TripConvertible) -> Bool {
        application.features.obaco == .running && makeGhostBusReportDraft(convertible: convertible) != nil
    }

    /// Whether the trip can be shared via `TripSharingCoordinator`.
    func canShareTrip(for departure: ArrivalDeparture?) -> Bool {
        departure != nil
    }

    // MARK: - Actions Builder

    /// Builds `TripPageActions` for the given trip state and host navigation closures.
    func makeActions(
        viewModel: TripViewModel,
        convertible: TripConvertible,
        details: TripDetails?,
        onBack: @escaping () -> Void,
        onSelectStop: @escaping (TripStopListModel.Row) -> Void,
        onSelectTrip: @escaping (TripConvertible) -> Void
    ) -> TripPageActions {
        let departure = convertible.arrivalDeparture
        var actions = TripPageActions()

        actions.canSchedule = canSchedule(convertible: convertible, details: details)
        actions.canAlarm = canAlarm(for: departure)
        actions.canStartLiveActivity = canStartLiveActivity(for: departure)
        actions.canReportGhostBus = canReportGhostBus(convertible: convertible)
        actions.canShare = canShareTrip(for: departure)

        actions.onBack = onBack
        actions.onSelectStop = onSelectStop
        actions.onSelectAdjacentTrip = { [weak viewModel] order in
            viewModel?.openAdjacentTrip(order, then: onSelectTrip)
        }
        actions.onBookmark = { [weak self, weak viewModel] in
            self?.showBookmarkEditor(for: viewModel?.tripConvertible.arrivalDeparture)
        }
        actions.onSchedule = { [weak self, weak viewModel] in
            guard let self, let viewModel else { return }
            showSchedule(convertible: viewModel.tripConvertible, details: viewModel.tripDetails)
        }
        actions.onAlarm = { [weak self, weak viewModel] in
            self?.toggleAlarm(for: viewModel?.tripConvertible.arrivalDeparture)
        }
        actions.onLiveActivity = { [weak self, weak viewModel] in
            self?.startLiveActivity(for: viewModel?.tripConvertible.arrivalDeparture)
        }
        actions.onReportGhostBus = { [weak self, weak viewModel] in
            guard let self, let viewModel else { return }
            showGhostBusReport(for: viewModel.tripConvertible)
        }
        actions.onShare = { [weak self, weak viewModel] in
            self?.shareTrip(for: viewModel?.tripConvertible.arrivalDeparture)
        }
        actions.onSelectAlert = { [weak self] alert in
            self?.showServiceAlert(alert)
        }

        return actions
    }

    // MARK: - Alarm Lookup & Actions

    /// Refreshes `existingAlarm` from `application.userDataStore`, pruning expired alarms.
    @discardableResult
    func refreshAlarmState(for departure: ArrivalDeparture?, notify: Bool = true) -> Alarm? {
        let alarm = lookUpAlarm(for: departure)
        if existingAlarm != alarm {
            existingAlarm = alarm
            if notify {
                onStateChanged?()
            }
        }
        return alarm
    }

    private func lookUpAlarm(for departure: ArrivalDeparture?) -> Alarm? {
        guard let departure, let regionID = application.currentRegion?.regionIdentifier else { return nil }
        let store = application.userDataStore
        guard !store.alarms.isEmpty else { return nil }
        store.deleteExpiredAlarms()
        return AlarmVisitIdentity.alarm(for: departure, regionID: regionID, in: store.alarms)
    }

    /// Toggles the alarm: removes an existing alarm, or presents the alarm picker for a new one.
    func toggleAlarm(for departure: ArrivalDeparture?) {
        if let existingAlarm {
            removeAlarm(existingAlarm, departure: departure)
        } else {
            showAlarmPicker(for: departure)
        }
    }

    private func showAlarmPicker(for departure: ArrivalDeparture?) {
        guard let departure, canCreateAlarm(for: departure) else { return }
        // Add Alarm closes the card before the server answers, and until it does the
        // button still offers a new alarm: a second picker would post a second one. A
        // card still waiting for the rider keeps its builder too.
        guard alarmBuilder?.isInProgress != true else { return }

        alarmBuilderDeparture = departure
        alarmBuilder = AlarmBuilder(arrivalDeparture: departure, application: application, delegate: self)
        alarmBuilder?.showPicker()
    }

    private func removeAlarm(_ alarm: Alarm, departure: ArrivalDeparture?) {
        guard !isRemovingAlarm else { return }
        isRemovingAlarm = true
        Task { @MainActor in
            defer { isRemovingAlarm = false }
            do {
                try await AlarmRemover(application: application).remove(alarm)
            } catch {
                if let host = presentationHost(for: "remove alarm error") {
                    await AlertPresenter.show(error: error, presentingController: host)
                }
                return
            }
            existingAlarm = lookUpAlarm(for: departure)
            onStateChanged?()
            AccessibilityNotification.Announcement(AlarmVisitIdentity.removedAnnouncement).post()
        }
    }

    // MARK: - Schedule, Bookmark, Share, Alerts

    /// Presents the route schedule (or stop schedule fallback) modally.
    func showSchedule(convertible: TripConvertible, details: TripDetails?) {
        let stopID = convertible.arrivalDeparture?.stopID ?? details?.stopTimes.first?.stopID
        guard let routeID = routeID(convertible: convertible, details: details),
              let host = presentationHost(for: "schedule"),
              let scheduleVC = ScheduleViewControllerFactory.makeScheduleViewController(
                  routeID: routeID,
                  stopID: stopID,
                  application: application
              )
        else { return }
        host.present(scheduleVC, animated: true)
    }

    /// Presents the bookmark editor modally for `departure`.
    func showBookmarkEditor(for departure: ArrivalDeparture?) {
        guard let departure, let host = presentationHost(for: "bookmark editor") else { return }
        let editor = EditBookmarkViewController(
            application: application,
            arrivalDeparture: departure,
            bookmark: nil,
            delegate: self
        )
        application.viewRouter.present(UINavigationController(rootViewController: editor), from: host)
    }

    /// Starts the destination-picker -> system share sheet flow for `departure`.
    func shareTrip(for departure: ArrivalDeparture?) {
        guard let departure, let host = presentationHost(for: "share trip") else { return }
        let coordinator = TripSharingCoordinator(application: application, presenter: host)
        tripSharingCoordinator = coordinator
        coordinator.start(arrivalDeparture: departure)
    }

    /// Presents a service alert detail modal above the current presenting controller.
    func showServiceAlert(_ alert: ServiceAlert) {
        guard let host = presentationHost(for: "service alert") else { return }
        application.viewRouter.navigateTo(alert: alert, from: host)
    }

    // MARK: - Ghost Bus Report

    /// Builds a ghost bus report draft from `convertible`, returning `nil` if no trip can be identified.
    func makeGhostBusReportDraft(convertible: TripConvertible) -> GhostBusReportDraft? {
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
            guard let trip = convertible.trip else { return nil }
            draft = GhostBusReportDraft(tripID: trip.id, serviceDate: convertible.serviceDate)
            draft.routeID = trip.routeID
            draft.vehicleID = convertible.vehicleID
        }
        return draft
    }

    /// Presents the ghost bus report sheet above the current presenting controller.
    func showGhostBusReport(for convertible: TripConvertible) {
        guard let draft = makeGhostBusReportDraft(convertible: convertible),
              let host = presentationHost(for: "ghost bus report") else { return }

        weak var presentedSheet: UIViewController?
        let reportView = makeGhostBusReportView(
            draft: draft,
            convertible: convertible,
            onDismiss: { presentedSheet?.dismiss(animated: true) }
        )
        let sheetVC = UIHostingController(rootView: reportView)
        presentedSheet = sheetVC

        if let sheet = sheetVC.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        host.present(sheetVC, animated: true)
    }

    func makeGhostBusReportView(
        draft: GhostBusReportDraft,
        convertible: TripConvertible,
        onDismiss: @escaping () -> Void
    ) -> GhostBusReportView {
        let departure = convertible.arrivalDeparture
        let trip = convertible.trip
        let sourceRegionID = departure?.regionIdentifier ?? trip?.regionIdentifier ?? application.currentRegion?.regionIdentifier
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

        return GhostBusReportView(
            context: context,
            defaultShareLocation: application.userDefaults.bool(forKey: shareLocationKey),
            submit: { [weak self] waitDurationMinutes, comment, shareLocation in
                // `submit` is `async throws`, and `GhostBusReportView.performSubmit` reads a
                // plain return as success and calls `onSubmitted`. A guard failure has to
                // throw, not return, or the rider is told their report went out when it
                // never did (here, or in `submitGhostBusReport`'s own guard).
                guard let self else { throw GhostBusReportSubmissionError.serviceUnavailable }
                try await submitGhostBusReport(
                    draft: draft,
                    sourceRegionID: sourceRegionID,
                    waitDurationMinutes: waitDurationMinutes,
                    comment: comment,
                    shareLocation: shareLocation,
                    shareLocationKey: shareLocationKey
                )
            },
            onSubmitted: {
                onDismiss()
                Self.showGhostBusReportSent()
            },
            onFailure: { [weak self] error in
                Task { await self?.application.displayError(error) }
            },
            onDismiss: onDismiss
        )
    }

    private func submitGhostBusReport(
        draft: GhostBusReportDraft,
        sourceRegionID: RegionIdentifier?,
        waitDurationMinutes: Int,
        comment: String?,
        shareLocation: Bool,
        shareLocationKey: String
    ) async throws {
        // A report always belongs to the trip's region, even if the active
        // region changed after the rider opened the trip.
        guard let sourceRegionID, let obacoService = application.obacoService(forRegionID: sourceRegionID) else {
            throw GhostBusReportSubmissionError.serviceUnavailable
        }
        application.userDefaults.set(shareLocation, forKey: shareLocationKey)

        var submitted = draft
        submitted.waitDurationMinutes = waitDurationMinutes
        submitted.comment = comment
        if shareLocation, let location = application.locationService.currentLocation {
            submitted.userLatitude = location.coordinate.latitude
            submitted.userLongitude = location.coordinate.longitude
        }

        do {
            _ = try await obacoService.postGhostBusReport(submitted, userID: application.userUUID)
        } catch APIError.requestFailure(let response) where response.statusCode == 422 {
            throw GhostBusReportSubmissionError.alreadyReported
        }
    }

    private static func showGhostBusReportSent() {
        LoadingOverlayPresenter.showSuccessAndDismiss(message: OBALoc(
            "trip_page.ghost_bus_report_sent",
            value: "Thanks! Your report was sent.",
            comment: "Confirmation shown after a ghost bus report (a scheduled bus that never came) is submitted."
        ))
    }

    /// Ghost bus report failures with localized descriptions.
    enum GhostBusReportSubmissionError: LocalizedError {
        case serviceUnavailable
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
                OBALoc(
                    "ghost_bus_report.error.already_reported",
                    value: "It looks like this trip has already been reported from this device.",
                    comment: "Error message when the server rejects a duplicate ghost bus report."
                )
            }
        }
    }

    // MARK: - Live Activity

    /// Starts or promotes a Lock Screen Live Activity for `departure`.
    func startLiveActivity(for departure: ArrivalDeparture?) {
        guard let departure, liveActivitiesEnabled() else { return }

        let staticData = TripAttributes.StaticData(
            routeShortName: departure.routeShortName,
            routeDisplayName: departure.routeDisplayName,
            routeHeadsign: departure.tripHeadsign ?? "",
            stopID: departure.stopID,
            routeColorHex: departure.route?.color?.toHex(),
            regionID: application.currentRegion?.regionIdentifier ?? 0,
            tripID: departure.tripID
        )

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
                let coalescer = application.liveActivityUpdateCoalescer
                Task {
                    await coalescer.promote(activityID: existingID, state: contentState)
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
            onStateChanged?()
        } catch {
            Logger.error("Failed to start Live Activity: \(error)")
            presentationHost(for: "live activity error")?.showLiveActivityErrorAlert()
        }
    }

    // MARK: - NSUserActivity

    /// Builds a Handoff-only `NSUserActivity` for `convertible` when a region is active.
    func makeUserActivity(for convertible: TripConvertible) -> NSUserActivity? {
        guard let region = application.regionsService.currentRegion else { return nil }
        return application.userActivityBuilder?.userActivity(for: convertible, region: region)
    }

    // MARK: - Presenting Host

    /// Resolves the UIKit controller used to present modals from this trip screen.
    func presentationHost(for action: String) -> UIViewController? {
        guard let controller = presentingController() else {
            Logger.error("TripPageActionPresenter: dropping \(action) — no presenting controller resolved.")
            return nil
        }
        return controller
    }

    // MARK: - AlarmBuilderDelegate

    func alarmBuilder(_ alarmBuilder: AlarmBuilder, alarmCreated alarm: Alarm) {
        // `AlarmBuilder` doesn't persist what it creates. Without this the page
        // can't find the alarm it just set, so the button kept saying "Add alarm".
        application.userDataStore.add(alarm: alarm)
        existingAlarm = alarm
        onStateChanged?()

        if alarmBuilder.trackOnLockScreen {
            // Wait until the alarm picker has left before starting the Live
            // Activity, because a failed request presents an error alert on the
            // presenting controller, under the picker's window while it's still
            // up. The activity starts after the picker goes away, not
            // immediately; `self` is weak, so if it's released in that window no
            // activity starts.
            let departure = alarmBuilderDeparture ?? currentDeparture?()
            Task { @MainActor [weak self] in
                await alarmBuilder.waitForPickerDismissal()
                self?.startLiveActivity(for: departure)
            }
        }

        let message = OBALoc("stop_controller.alarm_created_message", value: "Alarm created", comment: "A message that appears when a user's alarm is created.")
        LoadingOverlayPresenter.showSuccessAndDismiss(message: message)
    }

    func alarmBuilder(_ alarmBuilder: AlarmBuilder, error: Error) {
        LoadingOverlayPresenter.dismiss()
        // Wait until the alarm picker has left, so the error alert isn't
        // presented under the picker's window.
        Task { @MainActor [weak self] in
            await alarmBuilder.waitForPickerDismissal()
            guard let self, let host = presentationHost(for: "alarm error") else { return }
            if error as? PushErrors == .authorizationDenied {
                host.present(UIAlertController.alarmPermissionDenied(application: application), animated: true)
            } else {
                await AlertPresenter.show(error: error, presentingController: host)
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
}
