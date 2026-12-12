//
//  BikeModeManager.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Resolves the user's cycling speed from the app's speed provider (if it has one and is authorized) or falls back to
/// `BikeSpeed.defaultMetersPerSecond`. Does not own whether Bike Mode itself is enabled —
/// that's `UserDataStore.bikeModeEnabled`, set directly by the Settings UI. This manager only
/// owns `bikeSpeedMetersPerSecond` / `bikeSpeedSource`; the sync itself is `SpeedSyncManager`'s.
/// Unlike walking there's no manual speed to snap to, so stopping leaves the stored speed as it is.
final class BikeModeManager: SpeedSyncManager {
    init(userDataStore: UserDataStore, provider: (any SpeedProviding)?) {
        super.init(
            userDataStore: userDataStore,
            provider: provider,
            speed: \.bikeSpeedMetersPerSecond,
            source: \.bikeSpeedSource,
            validRange: BikeSpeed.validRange,
            logPrefix: "BikeModeManager"
        )
    }
}
