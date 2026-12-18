//
//  ProximityAlertFlow.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import CoreLocation
import UserNotifications
import OBAKitCore

/// Setting a destination proximity alert, taking it down, and everything that
/// has to be explained to a rider who cannot yet do either.
///
/// Its own type, rather than part of the screen that offers the alert, so every
/// screen offering one runs the same authorization dance, which is longer than
/// the flow itself. A screen keeps one instance: it holds that screen's
/// in-flight location request.
///
/// A tap runs as a `Task` that ``toggle(for:radiusMeters:screen:)`` hands back.
/// Cancelling it means the rider no longer wants the alert, as when a planned
/// trip ends mid-tap: nothing more is shown, and nothing is left armed.
///
/// Every decision here is made by ``ProximityAlertOutcome``, which is where they
/// are testable; this only carries them out.
@MainActor
final class ProximityAlertFlow: NSObject {

    /// What the flow needs from the screen whose tap started it.
    struct Screen {
        /// The alert the screen shows as set on the stop. Read each time the flow
        /// resolves, so a second pass sees what changed since the first.
        let existingAlert: () -> ProximityAlert?

        /// Tells the rider what happened in a few words, such as a toast.
        let showMessage: (String) -> Void

        /// The screen offered to set an alert that was already set: re-read it.
        let refresh: () -> Void

        /// The alert this tap armed, once it is stored and monitored.
        let armed: (ProximityAlert) -> Void

        /// Asked just before arming, after every prompt this tap raised. False
        /// arms nothing, and the screen has told the rider why. The Stop page
        /// always arms.
        var shouldArm: (Stop) -> Bool = { _ in true }
    }

    /// How long to wait for an answer before assuming no prompt was raised.
    private static let locationAuthorizationTimeout: Duration = .seconds(10)

    private let proximityAlertManager: ProximityAlertManager
    private let locationService: LocationService

    /// Opens the Settings URL from the settings alert.
    private let openURL: (URL) -> Void

    /// The controller to present alerts from, or nil when there is none. The
    /// argument says what was being presented, for the host's log line.
    private let presentingController: (_ action: String) -> UIViewController?

    /// `true` between asking iOS for Always authorization and hearing back.
    ///
    /// `LocationService.requestAlwaysAuthorization()` spends the one-time prompt
    /// flag synchronously, one line before it asks the system to raise the
    /// prompt. Nothing visible happens on that first tap — the prompt arrives a
    /// beat later — so a second tap is likely, and it would resolve
    /// `.locationBlocked` and push "Open Settings" in front of a rider still
    /// looking at the prompt they haven't answered yet.
    private var isRequestingLocationAuthorization = false

    /// Releases ``isRequestingLocationAuthorization`` if no authorization change
    /// ever arrives. iOS raises no prompt at all when the usage description is
    /// missing, and without this the guard would latch for the screen's lifetime.
    ///
    /// Deliberately not cancelled in a `deinit`, unlike the in-flight tasks the
    /// view models cancel. Reaching a main-actor-isolated property from a
    /// `deinit` needs an `isolated deinit`, and this object is released on
    /// whatever thread the last SwiftUI or UIKit reference drops it on. The task
    /// captures `self` weakly, so a flow released mid-wait is not held alive: the
    /// sleep finishes against a nil `self` and does nothing.
    private var locationAuthorizationTimeoutTask: Task<Void, Never>?

    init(
        proximityAlertManager: ProximityAlertManager,
        locationService: LocationService,
        openURL: @escaping (URL) -> Void,
        presentingController: @escaping (_ action: String) -> UIViewController?
    ) {
        self.proximityAlertManager = proximityAlertManager
        self.locationService = locationService
        self.openURL = openURL
        self.presentingController = presentingController
        super.init()
    }

    convenience init(application: Application, presentingController: @escaping (_ action: String) -> UIViewController?) {
        self.init(
            proximityAlertManager: application.proximityAlertManager,
            locationService: application.locationService,
            openURL: { [weak application] url in application?.open(url, options: [:], completionHandler: nil) },
            presentingController: presentingController
        )
    }

    /// Sets or cancels the destination proximity alert on `stop`.
    ///
    /// Two-phase by design: ``ProximityAlertManager/authorizationStep()`` is
    /// asked what is missing *before* the rider is offered anything, and
    /// `createProximityAlert` is only called from `.ready`. The manager's own
    /// documentation is explicit about why — it reports the same shortfalls, but
    /// only once the rider has committed, and in raw statuses that cannot say
    /// whether asking again would raise a prompt or silently do nothing.
    ///
    /// - Parameter radiusMeters: how close to the stop the alert fires.
    /// - Returns: the running tap, which finishes on every outcome: armed,
    ///   cancelled, refused, a prompt raised, an alert shown. Nil when the tap is
    ///   dropped because a location prompt is still outstanding.
    @discardableResult
    func toggle(
        for stop: Stop,
        radiusMeters: CLLocationDistance = ProximityAlert.defaultRadiusMeters,
        screen: Screen
    ) -> Task<Void, Never>? {
        guard !isRequestingLocationAuthorization else {
            // The menu has already closed, so there is nothing to disable and
            // nowhere to put a spinner. Dropping the tap is the whole mitigation.
            Logger.info("Ignoring a proximity alert tap for stop \(stop.id): the Always authorization prompt is still outstanding.")
            return nil
        }

        return Task { [weak self] in
            guard let self else { return }
            await self.resolve(for: stop, radiusMeters: radiusMeters, screen: screen, canResolveAgain: true)
        }
    }

    /// Takes `alert` down and tells the rider how that went. Needs no permission.
    func cancel(_ alert: ProximityAlert, showMessage: (String) -> Void) {
        // The store's change notification refreshes the screen on its own,
        // which is what flips its item back. A failed delete posts none, and
        // the alert is still set, so the item stays.
        if proximityAlertManager.cancelProximityAlert(alert) {
            showMessage(Self.proximityAlertCancelledText)
        } else {
            showMessage(Self.proximityAlertCancelFailedText)
        }
    }

    /// Asks what is missing, then acts on the answer.
    ///
    /// - Parameter canResolveAgain: `false` on the second pass, so a status that
    ///   keeps moving underneath us costs one retry and a log line rather than
    ///   looping.
    private func resolve(for stop: Stop, radiusMeters: CLLocationDistance, screen: Screen, canResolveAgain: Bool) async {
        let step = await proximityAlertManager.authorizationStep()
        let action = ProximityAlertOutcome.action(forStep: step, existing: screen.existingAlert())
        await perform(action, for: stop, radiusMeters: radiusMeters, screen: screen, canResolveAgain: canResolveAgain)
    }

    /// Arms an alert and acts on whatever the manager reports back.
    ///
    /// Checks for cancellation on both sides of the manager's call. Before, so a
    /// tap cancelled while it waited arms nothing. After, because the manager
    /// awaits the notification status and then arms in one go: a trip that ends
    /// inside that await still gets an alert back, which is taken down here
    /// before anyone hears of it.
    private func arm(for stop: Stop, radiusMeters: CLLocationDistance, screen: Screen, canResolveAgain: Bool) async {
        guard !Task.isCancelled else {
            Logger.info("Not arming a proximity alert on stop \(stop.id): the tap was cancelled.")
            return
        }
        guard screen.shouldArm(stop) else {
            Logger.info("Not arming a proximity alert on stop \(stop.id): the screen declined it.")
            return
        }

        let result = await proximityAlertManager.createProximityAlert(for: stop, radiusMeters: radiusMeters)

        let armedAlert: ProximityAlert?
        switch result {
        case .activated(let alert), .activatedWithClampedRadius(let alert, _, _):
            armedAlert = alert
        default:
            armedAlert = nil
        }

        if Task.isCancelled {
            if let armedAlert, !proximityAlertManager.cancelProximityAlert(armedAlert) {
                Logger.error("A proximity alert on stop \(stop.id) was armed after its tap was cancelled, and taking it down failed.")
            }
            Logger.info("Proximity alert tap for stop \(stop.id) was cancelled while arming; nothing is left set.")
            return
        }

        if let armedAlert {
            screen.armed(armedAlert)
        }
        let action = ProximityAlertOutcome.action(forResult: result)
        await perform(action, for: stop, radiusMeters: radiusMeters, screen: screen, canResolveAgain: canResolveAgain)
    }

    private func perform(
        _ action: ProximityAlertUIAction,
        for stop: Stop,
        radiusMeters: CLLocationDistance,
        screen: Screen,
        canResolveAgain: Bool
    ) async {
        // A cancelled tap shows nothing more: no prompt, no alert, no toast.
        guard !Task.isCancelled else {
            Logger.info("Dropping \(action) for the proximity alert on stop \(stop.id): the tap was cancelled.")
            return
        }

        switch action {
        case .cancel(let alert):
            cancel(alert, showMessage: screen.showMessage)
        case .arm:
            await arm(for: stop, radiusMeters: radiusMeters, screen: screen, canResolveAgain: canResolveAgain)
        case .confirmActivated:
            screen.showMessage(String(format: Self.proximityAlertSetFormat, stop.name))
        case .requestLocation:
            beginLocationAuthorizationRequest(for: stop)
        case .requestNotifications:
            await requestNotificationAuthorization(for: stop, radiusMeters: radiusMeters, screen: screen, canResolveAgain: canResolveAgain)
        case .showSettings(let reason):
            showSettingsAlert(reason: reason)
        case .showLimit(let limit):
            showLimitAlert(limit: limit)
        case .showSaveFailed:
            screen.showMessage(Self.proximityAlertSetFailedText)
        case .refresh:
            // The menu offered "Alert Me" while one was already set. Correct the
            // screen silently: the rider's tap changed nothing, and a confirmation
            // would claim otherwise.
            screen.refresh()
        case .resolveAgain:
            guard canResolveAgain else {
                Logger.error("Proximity alert for stop \(stop.id) still reports missing authorization after one re-resolve; giving up on this tap.")
                return
            }
            await resolve(for: stop, radiusMeters: radiusMeters, screen: screen, canResolveAgain: false)
        }
    }

    /// Raises the system Always-location prompt, and deliberately stops there.
    ///
    /// The answer arrives through `locationService(_:authorizationStatusChanged:)`
    /// rather than from this call, which returns immediately. The flow is not
    /// continued from that callback: the rider has been sent to a system
    /// prompt they may not answer for a while, and arming an alert on their
    /// return is an action they did not take. They tap the item again, the step
    /// now resolves `.ready` — or `.promptForNotifications` — and it proceeds.
    ///
    /// The notification branch does arm inline once granted, and the asymmetry
    /// is the point: that prompt is a blocking sheet that resolves in seconds,
    /// inside the flow the rider just started. This one can be a banner that
    /// sits there indefinitely, and iOS may answer it provisionally and ask
    /// again later.
    private func beginLocationAuthorizationRequest(for stop: Stop) {
        isRequestingLocationAuthorization = true

        // Registered only for the length of the request rather than for the
        // screen's life: this is the one moment the flow cares about location
        // authorization. The service holds delegates weakly, so there is no cycle
        // and nothing to unregister in a `deinit`.
        locationService.addDelegate(self)

        locationAuthorizationTimeoutTask?.cancel()
        locationAuthorizationTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.locationAuthorizationTimeout)
            } catch {
                // Cancelled by the status callback, which has already released
                // the guard. Clearing it a second time here would be harmless but
                // would also log a timeout that didn't happen.
                return
            }
            guard let self else { return }
            Logger.warn("No location authorization change arrived within \(Self.locationAuthorizationTimeout) of requesting Always for stop \(stop.id); iOS may have raised no prompt. Releasing the proximity alert guard.")
            self.endLocationAuthorizationRequest()
        }

        locationService.requestAlwaysAuthorization()
    }

    private func endLocationAuthorizationRequest() {
        isRequestingLocationAuthorization = false
        locationAuthorizationTimeoutTask?.cancel()
        locationAuthorizationTimeoutTask = nil
        locationService.removeDelegate(self)
    }

    /// Raises the system notification prompt and, if granted, arms the alert in
    /// the same flow.
    private func requestNotificationAuthorization(
        for stop: Stop,
        radiusMeters: CLLocationDistance,
        screen: Screen,
        canResolveAgain: Bool
    ) async {
        let granted: Bool
        do {
            // The `async` form rather than the completion-handler one: it resumes
            // back on this main-actor-isolated method, so the screen updates
            // below need no hop of their own.
            granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            guard !Task.isCancelled else {
                Logger.info("Proximity alert tap for stop \(stop.id) was cancelled while the notification prompt was up.")
                return
            }
            Logger.error("Requesting notification authorization for a proximity alert on stop \(stop.id) failed: \(error)")
            showSettingsAlert(reason: .notifications)
            return
        }

        // The rider may have ended the trip while the prompt was up. A cancelled
        // tap shows nothing more, a Settings alert included.
        guard !Task.isCancelled else {
            Logger.info("Proximity alert tap for stop \(stop.id) was cancelled while the notification prompt was up.")
            return
        }

        guard granted else {
            Logger.info("The rider declined notifications when setting a proximity alert on stop \(stop.id); the alert cannot be delivered.")
            showSettingsAlert(reason: .notifications)
            return
        }

        await arm(for: stop, radiusMeters: radiusMeters, screen: screen, canResolveAgain: canResolveAgain)
    }

    // MARK: - Proximity Alert Alerts

    /// Sends a rider whose permissions can no longer be asked for to Settings.
    ///
    /// Same shape as `StopPageActionPresenter.showAlarmPermissionDeniedAlert(onPresented:)`:
    /// Cancel plus Open Settings, and a body that names the app through
    /// `Bundle.main.appName` rather than a literal — this is a white-label
    /// framework and the alert ships in every agency's build.
    func showSettingsAlert(reason: ProximityAlertSettingsReason) {
        let alert = UIAlertController(
            title: reason.alertTitle,
            message: reason.alertMessage,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: Strings.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Self.openSettingsTitle, style: .default) { [weak self] _ in
            guard let self, let url = URL(string: UIApplication.openSettingsURLString) else { return }
            self.openURL(url)
        })
        presentingController("proximity alert settings guidance")?.present(alert, animated: true)
    }

    /// Tells a rider that iOS will not monitor another region for them.
    ///
    /// Informational, with no action beyond dismissing it: there is no screen
    /// listing a rider's alerts yet, so there is nowhere for a "Manage Alerts"
    /// button to go, and inventing one is a different change.
    func showLimitAlert(limit: Int) {
        let alert = UIAlertController(
            title: OBALoc(
                "stop_page.proximity_alert.region_limit.title",
                value: "Too Many Alerts",
                comment: "Title of the alert shown when iOS will not monitor another region because the app is already at its limit."
            ),
            message: String(
                format: OBALoc(
                    "stop_page.proximity_alert.region_limit.message_fmt",
                    value: "iOS lets %1$@ watch for %2$d places at once. Cancel one to add another.",
                    comment: "Body of the alert shown when the app is already monitoring every region iOS allows. %1$@ is the app name and %2$d is the number of regions."
                ),
                Bundle.main.appName,
                limit
            ),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: Strings.dismiss, style: .cancel))
        presentingController("proximity alert region limit")?.present(alert, animated: true)
    }

    private static var openSettingsTitle: String {
        OBALoc(
            "stop_page.proximity_alert.open_settings",
            value: "Open Settings",
            comment: "Button that opens the system Settings app so the rider can grant what a nearby alert needs."
        )
    }

    private static var proximityAlertSetFormat: String {
        OBALoc(
            "stop_page.proximity_alert.toast.set_fmt",
            value: "We'll let you know when you're near %@",
            comment: "Toast confirming a nearby alert was set. %@ is the name of the stop."
        )
    }

    private static var proximityAlertCancelledText: String {
        OBALoc(
            "stop_page.proximity_alert.toast.cancelled",
            value: "Nearby alert cancelled",
            comment: "Toast confirming the rider's nearby alert for this stop was taken down."
        )
    }

    private static var proximityAlertCancelFailedText: String {
        OBALoc(
            "stop_page.proximity_alert.toast.cancel_failed",
            value: "Couldn't cancel the nearby alert",
            comment: "Toast shown when the rider's nearby alert for this stop couldn't be taken down. The alert stays set."
        )
    }

    /// Internal so a screen that fails before reaching the flow, such as a trip
    /// whose stop could not be found, says the same thing.
    static var proximityAlertSetFailedText: String {
        OBALoc(
            "stop_page.proximity_alert.toast.set_failed",
            value: "Couldn't set the nearby alert",
            comment: "Toast shown when a nearby alert couldn't be saved, so none was set."
        )
    }
}

// MARK: - LocationServiceDelegate

extension ProximityAlertFlow: LocationServiceDelegate {
    /// Releases the in-flight guard as soon as the rider answers the Always
    /// prompt — in either direction. The flow is deliberately not continued from
    /// here; see ``beginLocationAuthorizationRequest(for:)``.
    ///
    /// Registered only while a request is outstanding, so this fires for one
    /// answer and the flow then stops listening.
    func locationService(_ service: LocationService, authorizationStatusChanged status: CLAuthorizationStatus) {
        Logger.info("Location authorization answered with \(status) while a proximity alert request was outstanding.")
        endLocationAuthorizationRequest()
    }
}
