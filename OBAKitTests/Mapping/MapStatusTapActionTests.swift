//
//  MapStatusTapActionTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
@testable import OBAKit

/// Both maps' pills follow one rule: the system prompt where iOS can still
/// show one (App Review 5.1.1(iv)), Settings once it can't.
@Suite(.serialized)
struct MapStatusTapActionTests {

    @Test func `Where iOS can still prompt, the tap raises the system prompt`() {
        #expect(MapStatusTapAction(MapStatusView.LocationState.notDetermined) == .requestAuthorization)
        #expect(MapStatusTapAction(MapViewModel.TopPillState.notDetermined) == .requestAuthorization)
        #expect(MapStatusTapAction(MapStatusView.LocationState.impreciseLocation) == .requestFullAccuracy)
        #expect(MapStatusTapAction(MapViewModel.TopPillState.impreciseLocation) == .requestFullAccuracy)
    }

    @Test func `Once iOS won't prompt, the tap offers Settings`() {
        #expect(MapStatusTapAction(MapStatusView.LocationState.locationServicesOff) == .offerSettings)
        #expect(MapStatusTapAction(MapViewModel.TopPillState.locationServicesOff) == .offerSettings)
    }

    /// Restricted location can't be changed in Settings, so there's nothing to offer.
    @Test func `A state the rider can't change does nothing`() {
        #expect(MapStatusTapAction(MapStatusView.LocationState.locationServicesUnavailable) == .nothing)
        #expect(MapStatusTapAction(MapStatusView.LocationState.locationServicesOn) == .nothing)
        for state in [MapViewModel.TopPillState.hidden, .zoomInForStops, .zoomInForRentals, .locationServicesUnavailable] {
            #expect(MapStatusTapAction(state) == .nothing)
        }
    }
}
