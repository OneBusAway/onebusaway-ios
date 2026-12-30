//
//  AppShortcutParametersRefresher.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Refreshes App Shortcut parameters on creation, when the store posts
/// `.bookmarksDidChange` or `.recentStopsDidChange`, and whenever `refresh()` is called.
///
/// The parameter list is process-wide, so `Application` creates one of these at
/// launch rather than in `init`. The unit-test host builds thousands of
/// `Application`s that never launch; each refresh there fails and logs a line.
@MainActor
final class AppShortcutParametersRefresher {

    private let updateParameters: @Sendable () -> Void

    /// Only changes from the launched app's store should refresh its shortcuts.
    init(userDataStore: UserDataStore, updateParameters: @escaping @Sendable () -> Void) {
        self.updateParameters = updateParameters
        for name in [Notification.Name.bookmarksDidChange, .recentStopsDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: userDataStore)
        }
        refresh()
    }

    /// Store notifications can arrive off the main actor.
    @objc nonisolated func refresh() {
        updateParameters()
    }
}
