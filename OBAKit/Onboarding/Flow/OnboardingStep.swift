//
//  OnboardingStep.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import os
import UserNotifications
import OBAKitCore

/// A snapshot of the app state that onboarding eligibility predicates run against.
/// Pure data so the flow computation is synchronous and unit-testable; any async
/// gathering (the notification-settings fetch, when a push provider exists) happens
/// up front in `current(application:)`.
struct OnboardingEnvironment: Sendable {
    var hasDataToMigrate: Bool
    var shouldPerformMigration: Bool
    var locationAuthorizationDetermined: Bool
    var notificationAuthorizationDetermined: Bool
    var isPushServiceConfigured: Bool
    /// A region was already selected when onboarding was evaluated — someone who
    /// has used the app before, rather than a new install.
    var hasCurrentRegion: Bool = false
    /// The map panel is the root UI (`FeatureFlags.isMapPanelExperienceEnabled`).
    var usesMapPanelExperience: Bool = false

    @MainActor
    static func current(application: Application) async -> OnboardingEnvironment {
        // The notification-settings fetch is an XPC round trip on the launch path;
        // skip it when no push provider exists — the notifications predicate is
        // false regardless, so the answer can't matter.
        let isPushServiceConfigured = application.pushService != nil
        let notificationAuthorizationDetermined: Bool
        if isPushServiceConfigured {
            let status = await firstResult(timeout: notificationSettingsTimeout, fallback: .notDetermined) {
                await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            }
            notificationAuthorizationDetermined = status != .notDetermined
        } else {
            notificationAuthorizationDetermined = false
        }

        return OnboardingEnvironment(
            hasDataToMigrate: application.hasDataToMigrate,
            shouldPerformMigration: application.shouldPerformMigration,
            locationAuthorizationDetermined: !application.locationService.canRequestAuthorization,
            notificationAuthorizationDetermined: notificationAuthorizationDetermined,
            isPushServiceConfigured: isPushServiceConfigured,
            hasCurrentRegion: application.regionsService.currentRegion != nil,
            usesMapPanelExperience: FeatureFlags.isMapPanelExperienceEnabled(userDefaults: application.userDefaults))
    }

    /// How long launch waits for the notification settings before treating them
    /// as undecided.
    ///
    /// The window has no root view controller until onboarding is evaluated, so
    /// an XPC reply that never arrives would leave the app on a black screen
    /// forever. That happened on fresh iOS 27 installs. Undecided is the safe
    /// fallback: at worst a rider sees the notifications step they haven't
    /// marked seen yet, and its seen-store gate still applies.
    static let notificationSettingsTimeout: Duration = .seconds(1)

    /// The value `operation` produces, or `fallback` if it takes longer than
    /// `timeout`.
    ///
    /// Unlike a task group, this doesn't wait for a late `operation` to finish
    /// before returning: the system call can't be cancelled, and waiting for it
    /// is exactly what the timeout exists to avoid. A late result is dropped.
    nonisolated static func firstResult<Value: Sendable>(
        timeout: Duration,
        fallback: Value,
        operation: @escaping @Sendable () async -> Value
    ) async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let resumeOnce: @Sendable (Value) -> Void = { value in
                let isFirst = resumed.withLock { alreadyResumed in
                    defer { alreadyResumed = true }
                    return !alreadyResumed
                }
                if isFirst {
                    continuation.resume(returning: value)
                }
            }
            Task {
                resumeOnce(await operation())
            }
            Task {
                try? await Task.sleep(for: timeout)
                resumeOnce(fallback)
            }
        }
    }
}

/// One entry in the onboarding registry.
struct OnboardingStep: Identifiable, Sendable {
    let id: OnboardingStepID
    /// Sort key. Lower weights show earlier. Leave gaps so future steps can slot in.
    let weight: Int
    /// Bump to re-show a changed step to everyone who saw an older version.
    let version: Int
    /// When false, the seen-store is ignored and `isEligible` alone governs
    /// re-prompting (used by migration, which re-prompts until it succeeds).
    let tracksSeen: Bool
    let isEligible: @Sendable (OnboardingEnvironment) -> Bool

    init(id: OnboardingStepID, weight: Int, version: Int, tracksSeen: Bool = true, isEligible: @escaping @Sendable (OnboardingEnvironment) -> Bool) {
        // seenVersion defaults to 0, so a version below 1 could never exceed it and
        // would silently disable the step forever.
        precondition(version >= 1, "OnboardingStep.version must be >= 1")
        self.id = id
        self.weight = weight
        self.version = version
        self.tracksSeen = tracksSeen
        self.isEligible = isEligible
    }
}
