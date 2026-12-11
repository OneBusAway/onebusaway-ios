//
//  IntentDonor.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import Foundation
import OBAKitCore

/// Donates App Intents, so Siri can learn what a rider does and suggest it (#1556).
/// Tests substitute a fake that records each donation.
protocol IntentDonor {
    func donateOpenStop(_ stop: StopEntity)
    func donateNextDepartures(_ bookmark: BookmarkEntity, summary: String)
    func donateTrackBookmark(_ bookmark: BookmarkEntity)
    func deleteBookmarkDonations(for identifiers: Set<UUID>)
}

/// Donates through `IntentDonationManager`.
final class SystemIntentDonor: IntentDonor {
    private let queue = IntentDonationQueue()

    func donateOpenStop(_ stop: StopEntity) {
        let intent = OpenStopIntent()
        intent.target = stop
        queue.enqueue {
            do {
                try await IntentDonationManager.shared.donate(intent: intent)
            } catch {
                Logger.error("Couldn't donate Open Stop for \(stop.id): \(error)")
            }
        }
    }

    func donateNextDepartures(_ bookmark: BookmarkEntity, summary: String) {
        let intent = NextDeparturesIntent(bookmark: bookmark)
        queue.enqueue {
            do {
                try await IntentDonationManager.shared.donate(intent: intent, result: .result(value: summary))
            } catch {
                Logger.error("Couldn't donate Next Departures for \(bookmark.id): \(error)")
            }
        }
    }

    func donateTrackBookmark(_ bookmark: BookmarkEntity) {
        let intent = TrackBookmarkIntent(bookmark: bookmark)
        queue.enqueue {
            do {
                try await IntentDonationManager.shared.donate(intent: intent)
            } catch {
                Logger.error("Couldn't donate Track Bookmark for \(bookmark.id): \(error)")
            }
        }
    }

    func deleteBookmarkDonations(for identifiers: Set<UUID>) {
        guard !identifiers.isEmpty else { return }
        let entities = identifiers.map { EntityIdentifier(for: BookmarkEntity.self, identifier: $0) }
        queue.enqueue {
            if #available(iOS 26.4, *) {
                do {
                    try await IntentDonationManager.shared.deleteDonations(matching: .entityIdentifiers(entities))
                } catch {
                    Logger.error("Couldn't delete bookmark intent donations: \(error)")
                }
            } else {
                for entity in entities {
                    do {
                        try await IntentDonationManager.shared.deleteDonations(matching: .entityIdentifier(entity))
                    } catch {
                        Logger.error("Couldn't delete bookmark intent donations: \(error)")
                    }
                }
            }
        }
    }
}
