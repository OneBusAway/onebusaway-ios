//
//  PromptCoordinator.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import UIKit

/// The kinds of ask that compete for a rider's attention.
enum PromptKind: String {
    case review
    case donationModal
    case surveyPrompt
}

/// Owns the app's cross-feature interruption budget so a rider is never asked
/// for money and for feedback in the same sitting.
///
/// **Only interruptions and engagements register here — inline card renders
/// never do.** `DonationsManager.shouldRequestDonations` has no per-session
/// throttle and `StopPageView` re-reads it on every refresh tick, so treating a
/// visible donation card as an "ask" would pin the cooldown permanently open
/// and the review prompt could never fire. What counts is the rider opening the
/// donation modal or answering/dismissing a survey.
@MainActor
final class PromptCoordinator {

    /// How long a donation or survey engagement blocks the review prompt.
    static let engagementCooldown: TimeInterval = 14 * 86400

    private let userDefaults: UserDefaults
    private let notificationCenter: NotificationCenter
    private let now: () -> Date
    private var observer: NSObjectProtocol?

    private var shownThisSession: Set<PromptKind> = []

    /// Records an engagement-date write made by a `noteShown(_:)` call so a
    /// matching `noteNotShown(_:)` can roll it back. Without this, gating a
    /// prompt (marking it shown to claim the session slot) and then not
    /// actually presenting it would leave the 14-day engagement cooldown
    /// running against a prompt the rider never saw.
    private struct PendingEngagementWrite {
        let kind: PromptKind
        let writtenDate: Date
    }

    /// The persisted `lastEngagementDate` from before the first entry in
    /// `pendingEngagementWrites`. Restored only when every pending write has
    /// been rolled back and nothing else has overwritten the key since.
    private var baselineEngagementDate: Date?

    /// Ordered pending writes from `noteShown(_:)` calls in the current
    /// session. Tracking them in order with a single baseline handles both
    /// LIFO and FIFO multi-kind rollbacks and same-timestamp writes without
    /// leaving a ghost cooldown or erasing another active kind's cooldown.
    private var pendingEngagementWrites: [PendingEngagementWrite] = []

    /// Set when a stop load fails. A rider who just watched the app fail is not
    /// a rider to ask for five stars.
    var sawErrorThisSession = false

    init(
        userDefaults: UserDefaults,
        notificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init
    ) {
        self.userDefaults = userDefaults
        self.notificationCenter = notificationCenter
        self.now = now

        observer = notificationCenter.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.beginNewSession() }
        }
    }

    isolated deinit {
        if let observer {
            notificationCenter.removeObserver(observer)
        }
    }

    private enum Keys {
        static let lastEngagementDate = "PromptCoordinator.lastEngagementDate"
    }

    // MARK: - Queries

    /// Whether the sentiment prompt may be presented right now.
    func canShowReviewPrompt() -> Bool {
        guard shownThisSession.isEmpty else { return false }
        guard !sawErrorThisSession else { return false }

        if let lastEngagement = userDefaults.object(forKey: Keys.lastEngagementDate) as? Date,
           now() < lastEngagement.addingTimeInterval(Self.engagementCooldown) {
            return false
        }

        return true
    }

    /// Whether inline donation and survey cards may render.
    ///
    /// Session-scoped and set by an event that fires at most once per session,
    /// so this is safe to read from `shouldRequestDonations` — which is re-read
    /// on every refresh tick — without the gate erasing the card the rider is
    /// currently looking at.
    func canShowInlineCards() -> Bool {
        !shownThisSession.contains(.review)
    }

    // MARK: - Recording

    func noteShown(_ kind: PromptKind) {
        shownThisSession.insert(kind)

        // A review prompt is not a donation/survey engagement; recording it as
        // one would start the very cooldown that gates the review prompt.
        if kind != .review {
            let currentDate = userDefaults.object(forKey: Keys.lastEngagementDate) as? Date
            if pendingEngagementWrites.isEmpty || currentDate != pendingEngagementWrites.last?.writtenDate {
                pendingEngagementWrites.removeAll()
                baselineEngagementDate = currentDate
            }

            let writtenDate = now()
            pendingEngagementWrites.removeAll { $0.kind == kind }
            pendingEngagementWrites.append(PendingEngagementWrite(kind: kind, writtenDate: writtenDate))
            userDefaults.set(writtenDate, forKey: Keys.lastEngagementDate)
        }
    }

    /// Releases a session slot claimed by a prompt that was gated but never
    /// actually presented. `MapViewModel` already rolls its own survey flag
    /// back in this case.
    ///
    /// Also undoes the engagement-cooldown write from the matching
    /// `noteShown(_:)`, if any — a gated-but-unpresented prompt is not an
    /// engagement and must not block the review prompt for 14 days. Only
    /// rewrites when the persisted date still matches the latest pending
    /// `noteShown(_:)` write, so a genuine `noteSurveyEngaged()` or external
    /// write in between is never clobbered.
    func noteNotShown(_ kind: PromptKind) {
        shownThisSession.remove(kind)

        let previousLatestDate = pendingEngagementWrites.last?.writtenDate
        guard let index = pendingEngagementWrites.firstIndex(where: { $0.kind == kind }) else { return }
        pendingEngagementWrites.remove(at: index)

        let currentDate = userDefaults.object(forKey: Keys.lastEngagementDate) as? Date
        if currentDate == previousLatestDate {
            if let remainingDate = pendingEngagementWrites.last?.writtenDate {
                userDefaults.set(remainingDate, forKey: Keys.lastEngagementDate)
            } else if let baselineEngagementDate {
                userDefaults.set(baselineEngagementDate, forKey: Keys.lastEngagementDate)
            } else {
                userDefaults.removeObject(forKey: Keys.lastEngagementDate)
            }
        }

        if pendingEngagementWrites.isEmpty {
            baselineEngagementDate = nil
        }
    }

    /// The rider answered or dismissed a survey card.
    func noteSurveyEngaged() {
        pendingEngagementWrites.removeAll()
        baselineEngagementDate = nil
        userDefaults.set(now(), forKey: Keys.lastEngagementDate)
    }

    /// Starts a fresh foreground session.
    func beginNewSession() {
        shownThisSession.removeAll()
        sawErrorThisSession = false
        pendingEngagementWrites.removeAll()
        baselineEngagementDate = nil
    }

    /// Clears persisted cooldown state. Called by the debug reset so a QA
    /// tester isn't blocked for 14 days after resetting the policy.
    func reset() {
        userDefaults.removeObject(forKey: Keys.lastEngagementDate)
        beginNewSession()
    }
}
