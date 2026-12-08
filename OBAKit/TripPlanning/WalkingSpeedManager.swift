//
//  WalkingSpeedManager.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Resolves the user's walking speed from the app's speed provider (if it has one and is authorized) or falls back to a user preference.
/// The sync itself is `SpeedSyncManager`'s. Back on manual, the speed is the preset nearest the stored speed.
final class WalkingSpeedManager: SpeedSyncManager {
    init(userDataStore: UserDataStore, provider: (any SpeedProviding)?) {
        super.init(
            userDataStore: userDataStore,
            provider: provider,
            speed: \.walkingSpeedMetersPerSecond,
            source: \.walkingSpeedSource,
            validRange: WalkingSpeed.validRange,
            logPrefix: "WalkingSpeedManager",
            speedAfterStopping: { WalkingSpeedPreset.nearest(to: $0).rawValue }
        )
    }
}
