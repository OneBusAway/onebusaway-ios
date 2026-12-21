//
//  DestinationStopPickerController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

// MARK: - Delegate

protocol DestinationStopPickerDelegate: AnyObject {
    func destinationStopPicker(
        _ controller: DestinationStopPickerController,
        didSelectStop stopTime: TripStopTime
    )

    /// Called when the trip has no stops after the boarding stop and the user
    /// chooses to share without a destination instead.
    func destinationStopPickerDidSkipDestination(_ controller: DestinationStopPickerController)

    func destinationStopPickerDidCancel(_ controller: DestinationStopPickerController)
}

// MARK: - Controller

/// Presents a list of stops along a trip so the user can select their destination,
/// either before sharing the trip or when bookmarking it with a destination.
/// See: https://github.com/OneBusAway/onebusaway-ios/issues/449
/// See: https://github.com/OneBusAway/onebusaway-ios/issues/1080
///
/// The list is `DestinationStopPickerView`, fed by `DestinationStopPickerModel`.
/// Cancel and Share Anyway stay UIKit bar buttons so their accessibility work
/// (#1348) carries over unchanged.
@MainActor
class DestinationStopPickerController: UIHostingController<DestinationStopPickerView>, AppContext {

    let application: Application

    let arrivalDeparture: ArrivalDeparture

    weak var delegate: DestinationStopPickerDelegate?

    /// Whether the picker offers to continue without a destination ("Share
    /// Anyway"). Sharing works without one; a destination bookmark doesn't, so
    /// the bookmark flow turns this off and leaves Cancel as the only exit.
    let allowsSkippingDestination: Bool

    let model: DestinationStopPickerModel

    // MARK: - Init

    init(application: Application, arrivalDeparture: ArrivalDeparture, allowsSkippingDestination: Bool = true) {
        let model = DestinationStopPickerModel(
            application: application,
            arrivalDeparture: arrivalDeparture,
            allowsSkippingDestination: allowsSkippingDestination
        )
        self.application = application
        self.arrivalDeparture = arrivalDeparture
        self.allowsSkippingDestination = allowsSkippingDestination
        self.model = model
        super.init(rootView: DestinationStopPickerView(model: model, formatters: application.formatters))

        model.onSelect = { [weak self] stopTime in
            guard let self else { return }
            self.delegate?.destinationStopPicker(self, didSelectStop: stopTime)
        }
        model.onSkip = { [weak self] in
            self?.shareWithoutDestinationTapped()
        }
        model.onStateChange = { [weak self] in
            self?.updateShareEscapeVisibility()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - UIViewController

    override func viewDidLoad() {
        super.viewDidLoad()

        title = OBALoc(
            "destination_stop_picker.title",
            value: "Select Destination",
            comment: "Navigation bar title for the destination stop picker when sharing a trip."
        )

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: self,
            action: #selector(cancelTapped)
        )

        // The model's `onStateChange` keeps this current from here on, but it
        // does not fire for the initial `.loading` value, so seed it once.
        updateShareEscapeVisibility()

        model.load()
    }

    // MARK: - Actions

    @objc private func cancelTapped() {
        delegate?.destinationStopPickerDidCancel(self)
    }

    @objc private func shareWithoutDestinationTapped() {
        // The same delegate call the empty state's share button makes, so both
        // escapes converge on one path. The delegate is weak by design: if it
        // has gone away there is no sharing flow left to drive, which is the
        // contract `TripSharingCoordinator` documents for its own presenter.
        delegate?.destinationStopPickerDidSkipDestination(self)
    }

    // MARK: - Share Escape

    /// The navigation bar shares its width with the title and Cancel, where the
    /// full phrase does not fit — Russian runs to 32 characters. A distinct key
    /// because this is a shorter phrase for a narrower surface, not a second key
    /// for the same words. The bar button's accessibility label still carries the
    /// full phrase, so the shorter visible title costs VoiceOver nothing.
    /// See: https://github.com/OneBusAway/onebusaway-ios/issues/1348
    private static let shareWithoutDestinationBarButtonTitle = OBALoc(
        "destination_stop_picker.share_without_destination_bar_button",
        value: "Share Anyway",
        comment: "Short navigation bar button that shares the trip without a destination stop, used where the full phrase will not fit."
    )

    /// Built once rather than per state change: the item carries no state, so
    /// there is nothing to rebuild.
    private lazy var shareWithoutDestinationButton: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: Self.shareWithoutDestinationBarButtonTitle,
            style: .plain,
            target: self,
            action: #selector(shareWithoutDestinationTapped)
        )
        item.accessibilityLabel = OBALoc(
            "destination_stop_picker.share_without_destination_a11y_label",
            value: "Share trip without a destination stop",
            comment: "VoiceOver label for the navigation bar button that shares the trip when no destination could be loaded."
        )
        // Voice Control matches the spoken phrase against these rather than the
        // accessibility label, which is deliberately longer than the title. Without
        // them, "Tap Share Anyway" — the words actually on screen — matches nothing,
        // and the gap is widest in the locales where the short title shares no words
        // with the full phrase.
        item.accessibilityUserInputLabels = [
            Self.shareWithoutDestinationBarButtonTitle,
            DestinationStopPickerView.shareWithoutDestinationTitle
        ]
        return item
    }()

    /// Offers the destination-less share in `.error`, where the only other exits
    /// are Try Again and Cancel. The destination is optional, so a failed fetch
    /// need not block sharing.
    ///
    /// `.empty` deliberately does not get it: that state already offers the same
    /// action as its body button, and putting the identical control on screen
    /// twice reads as a bug. `.loading` and `.data` are not dead ends — the list
    /// is still coming, or it has arrived and the user should pick a stop.
    private func updateShareEscapeVisibility() {
        guard allowsSkippingDestination else {
            navigationItem.rightBarButtonItem = nil
            return
        }

        switch model.state {
        case .error:
            navigationItem.rightBarButtonItem = shareWithoutDestinationButton
        case .loading, .empty, .data:
            navigationItem.rightBarButtonItem = nil
        }
    }
}
