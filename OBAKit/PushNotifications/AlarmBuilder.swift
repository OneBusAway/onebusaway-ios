//
//  AlarmBuilder.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// The `AlarmBuilder` shows the loading HUD itself when it begins its request;
/// the delegate takes ownership of it from the moment either method below is
/// called, replacing it with a success message or dismissing it on failure.
protocol AlarmBuilderDelegate: NSObjectProtocol {

    /// Delegate method that gets called when the `AlarmBuilder` has successfully created an `Alarm`.
    /// - Parameter alarmBuilder: The `AlarmBuilder` object.
    /// - Parameter alarm: The created `Alarm`.
    func alarmBuilder(_ alarmBuilder: AlarmBuilder, alarmCreated alarm: Alarm)

    /// Delegate method that gets called when the `AlarmBuilder` experiences an error while creating an `Alarm`.
    /// - Parameter alarmBuilder: The `AlarmBuilder` object.
    /// - Parameter error: The `Error` preventing the creation of an `Alarm`.
    func alarmBuilder(_ alarmBuilder: AlarmBuilder, error: Error)
}

/// Manages the creation of `Alarm` objects. Shows the lead time picker as a `PromptCard`, then
/// posts the alarm for the lead time the rider confirms.
class AlarmBuilder: NSObject {
    private let arrivalDeparture: ArrivalDeparture
    private let application: Application

    // MARK: - Delegate

    public weak var delegate: AlarmBuilderDelegate?

    // MARK: - Picker

    /// The lead times on offer, the one chosen, and the Track on Lock Screen switch.
    let picker: AlarmTimePickerModel

    /// Whether the "Track on Lock Screen" toggle was on when the user tapped Add Alarm.
    var trackOnLockScreen: Bool { picker.trackOnLockScreen }

    private let presenter: PromptCardPresenter

    /// The window `presenter` put the picker in. Weak: the presenter lets go of it once the
    /// card has left the screen.
    private weak var pickerWindow: UIWindow?

    /// The longest `waitForPickerDismissal` waits unless its caller says otherwise.
    private let dismissalTimeout: Duration

    // MARK: - Init

    /// - Parameter initialMinutes: Pre-selects this lead time in the picker.
    ///   Pass the current alarm's lead time when showing the picker again to
    ///   change an existing alarm; `nil` falls back to the user's default alarm
    ///   lead time preference.
    /// - Parameter presenter: Puts the picker on screen. Tests pass one of their own.
    /// - Parameter dismissalTimeout: How long a follow-up alert waits for the picker to leave.
    ///   Tests pass a longer one, so a slow machine can't run it out.
    init(
        arrivalDeparture: ArrivalDeparture,
        application: Application,
        initialMinutes: Int? = nil,
        delegate: AlarmBuilderDelegate?,
        presenter: PromptCardPresenter = .shared,
        dismissalTimeout: Duration = AlarmBuilder.defaultDismissalTimeout
    ) {
        self.arrivalDeparture = arrivalDeparture
        self.application = application
        self.delegate = delegate
        self.presenter = presenter
        self.dismissalTimeout = dismissalTimeout
        self.picker = AlarmTimePickerModel(
            minutesUntilDeparture: arrivalDeparture.arrivalDepartureMinutes,
            initialMinutes: initialMinutes ?? application.userDataStore.defaultAlarmLeadTimeMinutes,
            userDefaults: application.userDefaults
        )

        super.init()
    }

    // MARK: - Public Methods

    /// The picker as a card. Add Alarm posts the chosen lead time; like the close button, it
    /// then closes the card.
    var card: PromptCard {
        PromptCard(
            title: AlarmTimePickerModel.title,
            content: AnyView(AlarmTimePickerView(model: picker)),
            primary: PromptCard.Action(title: Strings.addAlarm) { [weak self] in
                self?.addAlarm()
            }
        )
    }

    /// Shows the picker over the app, on the scene the rider is using. A no-op while another
    /// card is up; `PromptCardPresenter` enforces that.
    func showPicker(in application: UIApplication = .shared) {
        if presenter.show(card, in: application) {
            pickerWindow = presenter.window
        }
    }

    /// Shows the picker on `scene`, as `showPicker(in:)` does on the rider's scene.
    func showPicker(in scene: UIWindowScene) {
        if presenter.show(card, in: scene) {
            pickerWindow = presenter.window
        }
    }

    /// What Add Alarm does: posts the alarm for the lead time the wheel is on.
    /// - Returns: The request, for tests to await; nil when there's no lead time to post.
    @discardableResult
    func addAlarm() -> Task<Void, Never>? {
        // No selectable lead time: the departure slipped inside a minute
        // between the row rendering its alarm affordance and the user
        // confirming the picker. Nothing to arm; the card just closes.
        guard let minutes = picker.selectedMinutes else { return nil }

        return Task {
            await createAlarm(minutes: minutes)
        }
    }

    /// Whether the picker's card is on screen, or still on its way out.
    var isShowingPicker: Bool {
        pickerWindow.map { !$0.isHidden } ?? false
    }

    /// Whether the picker's card is up and waiting for the rider. False as soon as it starts
    /// to close.
    private var isPickerOpen: Bool {
        guard let pickerWindow else { return false }
        return presenter.window === pickerWindow && presenter.card != nil
    }

    /// Whether the rider can still finish this alarm, or its request is running. A page must
    /// not open another picker meanwhile: that would replace this builder, which the card
    /// holds only weakly, and leave its Add Alarm button doing nothing.
    var isInProgress: Bool { isPickerOpen || isCreatingAlarm }

    private static let defaultDismissalTimeout: Duration = .seconds(2)
    private static let defaultDismissalPollInterval: Duration = .milliseconds(50)

    /// Waits until the picker's card has left the screen, bounded by `timeout`, or by the
    /// builder's `dismissalTimeout` without one.
    ///
    /// The card's window sits above the app at alert level until its exit animation ends,
    /// so an alert presented on the page before then would be drawn under it. The bound
    /// keeps a card that never leaves from holding a follow-up alert back for good.
    func waitForPickerDismissal(
        timeout: Duration? = nil,
        pollInterval: Duration = AlarmBuilder.defaultDismissalPollInterval
    ) async {
        let timeout = timeout ?? dismissalTimeout
        let deadline = ContinuousClock.now + timeout
        while isShowingPicker, ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }

        // Falling through on the deadline is deliberate: better an alert under the
        // card than none at all.
        if isShowingPicker {
            Logger.error("AlarmBuilder: alarm picker still showing after \(timeout); reporting under it.")
        }
    }

    /// Closes the picker if its card is still up, as it is when `createAlarm` runs without
    /// the card's button. Leaves any other card alone.
    private func closePicker() {
        guard isPickerOpen else { return }
        presenter.dismiss()
    }

    // MARK: - Alarm Creation

    /// `true` from the moment a request starts until it finishes. A second call
    /// meanwhile returns at once, so a repeated Add Alarm can't post a duplicate
    /// alarm. The pages read it too: the card is gone by then, and the spinner lets
    /// touches through, so they must not open another picker until it's done.
    private(set) var isCreatingAlarm = false

    /// Internal, not private, so tests can post a lead time without the card.
    func createAlarm(minutes: Int) async {
        guard
            !isCreatingAlarm,
            let modelService = application.obacoService,
            let pushService = application.pushService,
            let currentRegion = application.currentRegion
        else { return }

        isCreatingAlarm = true

        let arrivalDeparture = self.arrivalDeparture

        LoadingOverlayPresenter.show()

        defer {
            Task { @MainActor in
                // The delegate owns the HUD from here: it shows a self-dismissing
                // success message on creation, and dismisses on failure.
                // Dismissing here too would hide "Alarm created" the instant it
                // appeared — `showSuccessAndDismiss` schedules its own dismissal,
                // and this ran immediately after it.
                //
                // The delegate is weak, so with nobody left to own it, fall back
                // to dismissing here rather than stranding a spinner on screen.
                if self.delegate == nil {
                    LoadingOverlayPresenter.dismiss()
                }
                self.closePicker()
                self.isCreatingAlarm = false
            }
        }

        let alarm: Alarm
        do {
            // Throws when notification permission is denied or APNs
            // registration fails, rather than suspending here forever.
            let userPushID = try await pushService.pushID()
            alarm = try await modelService.postAlarm(minutesBefore: minutes, arrivalDeparture: arrivalDeparture, userPushID: userPushID)
        } catch {
            // No actor hop needed: OBAKit builds with
            // `SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor`, so this type, this
            // method and `AlarmBuilderDelegate` are all already main-actor
            // isolated. When the delegate has gone, the `defer` above sees the
            // same nil and dismisses the HUD itself.
            //
            // The error itself, not a stand-in: the delegate tells a rider whose
            // notifications are off how to turn them on, and words the rest.
            guard let delegate else {
                // The page that words the failure has gone. Say so anyway, or
                // the rider leaves believing an alarm is set.
                await application.displayError(error)
                return
            }
            delegate.alarmBuilder(self, error: error)
            return
        }

        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: self.arrivalDeparture, regionID: currentRegion.regionIdentifier)
        alarm.set(tripDate: self.arrivalDeparture.arrivalDepartureDate, alarmOffset: minutes)

        guard let delegate else {
            // The page that asked for the alarm has gone, and it is the page
            // that stores one. The server has it regardless, so keep it, or the
            // rider gets a notification for an alarm they can't see or cancel.
            Self.store(alarm, replacingEarlierIn: application)
            return
        }
        delegate.alarmBuilder(self, alarmCreated: alarm)
    }

    /// Stores `alarm` when the page that would have recorded it has gone.
    ///
    /// The page also deletes the alarm a changed one replaces. Without that, the
    /// earlier alarm on the same visit stays on the server and in the store: the
    /// stop page shows one alarm per departure, so the earlier one would fire
    /// with no way left to cancel it.
    static func store(_ alarm: Alarm, replacingEarlierIn application: Application) {
        let visit = alarm.deepLink.map(AlarmVisitIdentity.init)
        let earlier = application.userDataStore.alarms.filter { stored in
            guard let visit, stored.url != alarm.url else { return false }
            return stored.deepLink.map(AlarmVisitIdentity.init) == visit
        }

        application.userDataStore.add(alarm: alarm)

        guard !earlier.isEmpty else { return }
        let remover = AlarmRemover(application: application)
        Task { @MainActor in
            for old in earlier {
                do {
                    try await remover.remove(old)
                } catch {
                    Logger.error("Failed to delete replaced alarm \(old.url): \(error)")
                }
            }
        }
    }
}
