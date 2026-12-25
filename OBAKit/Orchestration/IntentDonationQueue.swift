//
//  IntentDonationQueue.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Donation and deletion calls finish in the order they were requested, so a
/// donation already in flight cannot recreate a bookmark's deleted donation.
@MainActor
final class IntentDonationQueue {
    private var lastOperation: Task<Void, Never>?

    func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = lastOperation
        lastOperation = Task {
            await previous?.value
            await operation()
        }
    }

    func waitForPendingOperations() async {
        await lastOperation?.value
    }
}
