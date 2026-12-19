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
            viewModel: makeViewModel(),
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
                    from: viewModel?.tripConvertible.arrivalDeparture
                )
                onSelectStop(row.stopID, transferContext)
            },
            onSelectTrip: onSelectTrip
        )
    }
}

/// Owns the `@StateObject` lifetimes for `TripViewModel`, `TripPageActionPresenter`,
/// and `TripMapFocusDriver` across parent sheet-stack re-evaluations.
private struct TripPageSheetContent: View {
    @Environment(\.isCoveredBySheet) private var isCoveredBySheet
    @StateObject private var viewModel: TripViewModel
    @StateObject private var presenter: TripPageActionPresenter
    @StateObject private var focusDriver: TripMapFocusDriver
    @State private var userActivity: NSUserActivity?

    private let userDefaults: UserDefaults
    private let onMapFocusChanged: (TripMapFocus?) -> Void
    private let onSelectStop: (StopID, TransferContext?) -> Void
    private let onSelectTrip: (TripConvertible) -> Void
    private let onClose: () -> Void

    init(
        viewModel: @autoclosure @escaping () -> TripViewModel,
        presenter: @autoclosure @escaping () -> TripPageActionPresenter,
        userDefaults: UserDefaults,
        onMapFocusChanged: @escaping (TripMapFocus?) -> Void,
        onSelectStop: @escaping (StopID, TransferContext?) -> Void,
        onSelectTrip: @escaping (TripConvertible) -> Void,
        onClose: @escaping () -> Void
    ) {
        _viewModel = StateObject(wrappedValue: viewModel())
        _presenter = StateObject(wrappedValue: presenter())
        _focusDriver = StateObject(wrappedValue: TripMapFocusDriver(isEstimationEnabled: {
            FeatureFlags.isVehicleEstimationEnabled(userDefaults: userDefaults)
        }))
        self.userDefaults = userDefaults
        self.onMapFocusChanged = onMapFocusChanged
        self.onSelectStop = onSelectStop
        self.onSelectTrip = onSelectTrip
        self.onClose = onClose
    }

    var body: some View {
        let actions = TripPageSheetView.makeActions(
            viewModel: viewModel,
            presenter: presenter,
            onSelectStop: onSelectStop,
            onSelectTrip: onSelectTrip,
            onClose: onClose
        )

        TripPageView(
            viewModel: viewModel,
            originTitle: nil,
            actions: actions,
            backBehavior: .dismiss,
            showsBackRow: true,
            hasAlarm: presenter.existingAlarm != nil,
            isTrackingLiveActivity: presenter.isTrackingLiveActivity,
            isCollapsed: false,
            isVehiclePositionEstimated: focusDriver.isVehiclePositionEstimated
        )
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
        .onReceive(viewModel.$tripConvertible) { convertible in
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
