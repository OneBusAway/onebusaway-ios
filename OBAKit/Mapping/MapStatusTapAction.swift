//
//  MapStatusTapAction.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// What tapping the map's location status pill does, on the UIKit map
/// (`MapLocationPromptPresenter.didTapMapStatus`) and the panel
/// (`MapPanelRootView.handlePermissionTap`) alike.
///
/// Where iOS can still prompt, the tap raises the system prompt directly. A
/// custom alert in front of it with a way out is what App Review rejects under
/// guideline 5.1.1(iv); the rider declines in the system prompt instead. Once
/// iOS won't prompt again, the tap offers Settings.
enum MapStatusTapAction: Equatable {
    /// Raise the system location prompt.
    case requestAuthorization
    /// Raise the system prompt for precise location, for now.
    case requestFullAccuracy
    /// Offer to open Settings, as iOS won't prompt again.
    case offerSettings
    /// Nothing the rider can do, or nothing to fix.
    case nothing

    init(_ state: MapStatusView.LocationState) {
        switch state {
        case .notDetermined: self = .requestAuthorization
        case .impreciseLocation: self = .requestFullAccuracy
        case .locationServicesOff: self = .offerSettings
        case .locationServicesUnavailable, .locationServicesOn: self = .nothing
        }
    }

    init(_ state: MapViewModel.TopPillState) {
        switch state {
        case .notDetermined: self = .requestAuthorization
        case .impreciseLocation: self = .requestFullAccuracy
        case .locationServicesOff: self = .offerSettings
        case .hidden, .zoomInForStops, .zoomInForRentals, .locationServicesUnavailable: self = .nothing
        }
    }
}
