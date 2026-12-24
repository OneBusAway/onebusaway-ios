//
//  QuickActionPublisher.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKitCore

/// Keeps the Home Screen quick action menu in step with the rider's stops. It
/// publishes once when created, again on every bookmark or recent stop change,
/// and on `refresh()`, which `Application` calls when the region changes.
///
/// `Application` creates one at launch and keeps it, so only a launched app
/// writes the menu.
@MainActor
final class QuickActionPublisher {
    private let userDataStore: UserDataStore
    private let currentRegionID: () -> Int?
    private let publish: ([UIApplicationShortcutItem]) -> Void

    /// What the menu holds, as last written. Nil until the first write, which
    /// always happens, so a menu left by an older version is replaced (#182).
    private(set) var published: [StopQuickAction]?

    /// Observes only `userDataStore`, which posts both notifications with
    /// itself as the object, so another store, such as a test's, can't drive it.
    init(
        userDataStore: UserDataStore,
        currentRegionID: @escaping () -> Int?,
        publish: @escaping ([UIApplicationShortcutItem]) -> Void
    ) {
        self.userDataStore = userDataStore
        self.currentRegionID = currentRegionID
        self.publish = publish

        for name in [Notification.Name.bookmarksDidChange, .recentStopsDidChange] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(storeDidChange),
                name: name,
                object: userDataStore
            )
        }
        refresh()
    }

    /// Rebuilds the menu, and writes it only when it changed: viewing a stop
    /// rewrites the recent stops even when its place in them stays the same.
    func refresh() {
        let actions = StopQuickActionBuilder.actions(
            bookmarks: userDataStore.bookmarks,
            recentStops: userDataStore.recentStops,
            regionID: currentRegionID()
        )
        guard actions != published else { return }

        published = actions
        publish(actions.map(\.shortcutItem))
    }

    /// The store can post from any thread, so this hops to the main actor when
    /// it isn't already there.
    @objc private nonisolated func storeDidChange() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { refresh() }
        } else {
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }
}
