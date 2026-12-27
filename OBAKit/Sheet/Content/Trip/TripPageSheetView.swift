//
//  TripPageSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// Native SwiftUI trip details sheet for the map panel's `AppSheetRoute.tripDetails`.
///
/// Replaces `TripPageSheetHost` (the UIKit `UIViewControllerRepresentable` wrapper
/// around `TripPageViewController`) so the sheet lives directly in SwiftUI's
/// `FloatingSheetContainer`, driven by `TripViewModel`, `TripPageActionPresenter`,
/// and `TripMapFocusDriver`.
///
/// Applies `.defaultAppStorage(userDefaults)` and `.environment(\.obaFormatters, formatters)`
/// above `TripPageSheetContent` so `@AppStorage` preferences (compact mode, reduced
/// colors) and region formatters reach every subview without mutating global defaults.
struct TripPageSheetView: View {
    let tripConvertible: TripConvertible
    let destinationStopID: StopID?
    let makeViewModel: () -> TripViewModel
    let makePresenter: () -> TripPageActionPresenter
    let userDefaults: UserDefaults
    let formatters: Formatters

    /// Hands the sheet's `TripMapFocus` to the map panel so the map draws the trip.
    let onMapFocusChanged: (TripMapFocus?) -> Void

    /// Opens a tapped stop in the panel's sheet stack with its visit transfer context.
    let onSelectStop: (StopID, TransferContext?) -> Void

    /// Opens what the trip starts as or continues as in the panel's sheet stack.
    let onSelectTrip: (TripConvertible) -> Void

    /// Closes this sheet when Back/Close or the VoiceOver escape gesture is triggered.
    let onClose: () -> Void

    var body: some View {
        TripPageSheetContent(
            makeViewModel: makeViewModel,
            presenter: makePresenter(),
            userDefaults: userDefaults,
            onMapFocusChanged: onMapFocusChanged,
            onSelectStop: onSelectStop,
            onSelectTrip: onSelectTrip,
            onClose: onClose
        )
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, formatters)
    }

    /// Builds `TripPageActions` wiring the sheet's navigation closures and presenter flows.
    ///
    /// Exposed internally so tests can verify action wiring and transfer-context
    /// construction without installing a `UIHostingController`.
    func makeActions(viewModel: TripViewModel, presenter: TripPageActionPresenter) -> TripPageActions {
        Self.makeActions(
            viewModel: viewModel,
            presenter: presenter,
            onSelectStop: onSelectStop,
            onSelectTrip: onSelectTrip,
            onClose: onClose
        )
    }

    static func makeActions(
        viewModel: TripViewModel,
        presenter: TripPageActionPresenter,
        onSelectStop: @escaping (StopID, TransferContext?) -> Void,
        onSelectTrip: @escaping (TripConvertible) -> Void,
        onClose: @escaping () -> Void
    ) -> TripPageActions {
        presenter.makeActions(
            viewModel: viewModel,
            convertible: viewModel.tripConvertible,
            details: viewModel.tripDetails,
            onBack: onClose,
            onSelectStop: { [weak viewModel] row in
                // Use the row's own arrival time: loop routes call at a stop twice.
                let transferContext = TransferContext.toStop(
                    row.stopID,
                    arrivalDate: row.date,
                    isLaterVisitToBoardingStop: row.isLaterVisitToBoardingStop,
                    from: viewModel?.tripConvertible.arrivalDeparture
                )
                onSelectStop(row.stopID, transferContext)
            },
            onSelectTrip: onSelectTrip
        )
    }
}

/// Owns the lifetimes of `TripViewModel`, `TripPageActionPresenter`, and
/// `TripMapFocusDriver` across parent sheet-stack re-evaluations.
private struct TripPageSheetContent: View {
    @Environment(\.isCoveredBySheet) private var isCoveredBySheet

    /// The page's two `@Observable` models, which live and go together.
    private struct Models {
        let viewModel: TripViewModel
        let focusDriver: TripMapFocusDriver
    }

    /// Built on first appear rather than in `init`, as `StopDetailsSheetView`
    /// builds its model: `@State`'s initial value would be built, and thrown
    /// away, on every parent body pass during map drags.
    @State private var models: Models?
    @StateObject private var presenter: TripPageActionPresenter
    @State private var userActivity: NSUserActivity?

    private let makeViewModel: () -> TripViewModel
    private let userDefaults: UserDefaults
    private let onMapFocusChanged: (TripMapFocus?) -> Void
    private let onSelectStop: (StopID, TransferContext?) -> Void
    private let onSelectTrip: (TripConvertible) -> Void
    private let onClose: () -> Void

    init(
        makeViewModel: @escaping () -> TripViewModel,
        presenter: @autoclosure @escaping () -> TripPageActionPresenter,
        userDefaults: UserDefaults,
        onMapFocusChanged: @escaping (TripMapFocus?) -> Void,
        onSelectStop: @escaping (StopID, TransferContext?) -> Void,
        onSelectTrip: @escaping (TripConvertible) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.makeViewModel = makeViewModel
        _presenter = StateObject(wrappedValue: presenter())
        self.userDefaults = userDefaults
        self.onMapFocusChanged = onMapFocusChanged
        self.onSelectStop = onSelectStop
        self.onSelectTrip = onSelectTrip
        self.onClose = onClose
    }

    var body: some View {
        Group {
            if let models {
                page(viewModel: models.viewModel, focusDriver: models.focusDriver)
            } else {
                Color.clear
            }
        }
        .onAppear {
            guard models == nil else { return }
            let userDefaults = userDefaults
            models = Models(
                viewModel: makeViewModel(),
                focusDriver: TripMapFocusDriver(isEstimationEnabled: {
                    FeatureFlags.isVehicleEstimationEnabled(userDefaults: userDefaults)
                })
            )
        }
    }

    private func pageView(viewModel: TripViewModel, focusDriver: TripMapFocusDriver) -> TripPageView {
        TripPageView(
            viewModel: viewModel,
            originTitle: nil,
            actions: TripPageSheetView.makeActions(
                viewModel: viewModel,
                presenter: presenter,
                onSelectStop: onSelectStop,
                onSelectTrip: onSelectTrip,
                onClose: onClose
            ),
            backBehavior: .dismiss,
            showsBackRow: true,
            hasAlarm: presenter.existingAlarm != nil,
            isTrackingLiveActivity: presenter.isTrackingLiveActivity,
            isCollapsed: false,
            isVehiclePositionEstimated: focusDriver.isVehiclePositionEstimated
        )
    }

    private func page(viewModel: TripViewModel, focusDriver: TripMapFocusDriver) -> some View {
        pageView(viewModel: viewModel, focusDriver: focusDriver)
        .accessibilityAction(.escape) { onClose() }
        .keepsScreenAwake()
        .refreshesOnForeground(
            onForeground: {
                guard !isCoveredBySheet else { return }
                viewModel.start()
                focusDriver.resume()
            },
            onBackground: {
                viewModel.deactivate()
                focusDriver.pause()
            }
        )
        .onAppear {
            presenter.currentDeparture = { [weak viewModel] in
                viewModel?.tripConvertible.arrivalDeparture
            }
            focusDriver.bind(to: viewModel, userDefaults: userDefaults)
            presenter.refreshAlarmState(for: viewModel.tripConvertible.arrivalDeparture)
            if !isCoveredBySheet {
                viewModel.start()
                focusDriver.resume()
            }
            onMapFocusChanged(focusDriver.mapFocus)
            publishUserActivity(for: viewModel.tripConvertible)
        }
        .onChange(of: isCoveredBySheet) { _, isCovered in
            if isCovered {
                viewModel.deactivate()
                focusDriver.pause()
            } else {
                presenter.refreshAlarmState(for: viewModel.tripConvertible.arrivalDeparture)
                viewModel.start()
                focusDriver.resume()
            }
        }
        // Each load brings a new `TripConvertible`, an `NSObject` compared by
        // identity, so this runs once per load, as the old publisher did.
        .onChange(of: viewModel.tripConvertible) { _, convertible in
            presenter.refreshAlarmState(for: convertible.arrivalDeparture)
            publishUserActivity(for: convertible)
        }
        .onDisappear {
            viewModel.deactivate()
            focusDriver.pause()
            invalidateUserActivity()
        }
    }

    private func publishUserActivity(for convertible: TripConvertible) {
        let next = presenter.makeUserActivity(for: convertible)
        userActivity?.invalidate()
        next?.becomeCurrent()
        userActivity = next
    }

    private func invalidateUserActivity() {
        userActivity?.invalidate()
        userActivity = nil
    }
}
