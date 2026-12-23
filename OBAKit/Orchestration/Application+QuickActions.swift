//
//  Application+QuickActions.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKitCore

// MARK: - Home Screen quick actions

extension Application {
    /// Starts keeping the Home Screen quick actions in step with the current
    /// region's stops, and writes them now. That first write replaces whatever
    /// the menu held, including items an older version left there (#182).
    /// Called from `application(_:didFinishLaunching:)`.
    func startQuickActionPublishing(on application: UIApplication) {
        quickActionPublisher = QuickActionPublisher(
            userDataStore: userDataStore,
            currentRegionID: { [weak self] in self?.currentRegion?.regionIdentifier },
            publish: { [weak application] in application?.shortcutItems = $0 }
        )
    }

    /// Opens the stop a Home Screen quick action names, through the same stash,
    /// region check and onboarding guard as a stop deep link. A stop from
    /// another region isn't loaded from this one's server.
    ///
    /// - Returns: false for an item this version doesn't publish.
    @discardableResult
    public func performQuickAction(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        guard let destination = StopQuickAction.destination(type: shortcutItem.type, userInfo: shortcutItem.userInfo as [String: Any]?) else {
            Logger.warn("Ignoring a Home Screen quick action of type \(shortcutItem.type) that this version doesn't publish.")
            return false
        }

        queueOrOpenStop(destination)
        return true
    }
}
