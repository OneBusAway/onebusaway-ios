//
//  ObservedChangeCounter.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Observation

/// Counts the changes an observer of what `read` reads is told about, in the turn
/// they're made: what `objectWillChange` counted for an `ObservableObject`.
///
/// `withObservationTracking` reports one change and stops, so this reads again
/// after each. Everything it reads must belong to the main actor.
@MainActor
final class ObservedChangeCounter {
    private(set) var count = 0
    private let read: @MainActor () -> Void

    init(reading read: @escaping @MainActor () -> Void) {
        self.read = read
        track()
    }

    private func track() {
        withObservationTracking(read) { [weak self] in
            MainActor.assumeIsolated {
                self?.count += 1
                self?.track()
            }
        }
    }
}
