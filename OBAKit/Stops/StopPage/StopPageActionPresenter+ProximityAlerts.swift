//
//  StopPageActionPresenter+ProximityAlerts.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore

/// The Stop page's destination proximity alert. The flow itself, with every
/// permission prompt and alert around it, is ``ProximityAlertFlow``; this hands
/// it the page's stop and says how the page shows the result.
extension StopPageActionPresenter {

    /// Sets or cancels the alert on whichever stop the page currently holds.
    ///
    /// Both menus offer the item before the stop's details have landed — it is
    /// never hidden and never disabled — so the stop is resolved here, at the
    /// moment of the tap, rather than captured when the menu was built.
    func toggleProximityAlert(viewModel: StopViewModel) {
        guard let stop = viewModel.stop else {
            Logger.warn("Ignoring a proximity alert tap for stop \(viewModel.stopID): its details have not loaded yet, so there is no coordinate to watch.")
            return
        }
        proximityAlertFlow.toggle(for: stop, screen: ProximityAlertFlow.Screen(
            existingAlert: { viewModel.proximityAlert },
            showMessage: { viewModel.signalToast($0) },
            refresh: { viewModel.refreshProximityAlert() },
            // The page learns of a new alert from the store's change
            // notification, like every other screen showing that stop.
            armed: { _ in }
        ))
    }
}
