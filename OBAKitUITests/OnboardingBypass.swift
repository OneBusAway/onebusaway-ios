//
//  OnboardingBypass.swift
//  OBAKitUITests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import XCTest

/// Configures launch arguments and environment overrides so UI tests launch past
/// onboarding directly onto the main map UI across clean and existing simulator
/// states and across white-label targets (OneBusAway and KiedyBus).
///
/// Injecting the current region is not enough. `OnboardingStepStore.backfillIfNeeded`
/// only marks `.welcome`, `.location`, `.region` and `.done` as seen, deliberately
/// leaving `.notifications` out, and that step is eligible whenever a push service is
/// configured and notification authorization is still undetermined. Both hold on a
/// fresh simulator, so the app launches into "Stay ahead of disruptions" and no test
/// that waits on the main UI can ever pass.
///
/// Because XCUITest code runs in a separate runner process without access to the app's
/// App Group container, `OnboardingBypass` injects the region, seen-step dictionary,
/// and UI experience flags via launch arguments (`NSArgumentDomain`). `UserDefaults`
/// resolves `NSArgumentDomain` ahead of persisted App Group suite values, overriding any
/// existing simulator state. The keys mirror `OnboardingStepID`'s raw values; a UI test
/// bundle cannot import OBAKit's internals, so adding a step to the registry means
/// adding it here too.
/// `nonisolated` so the `nonisolated` XCTestCase subclasses can read it: the target
/// defaults to main-actor isolation, which would otherwise make these properties
/// unreachable from `setUpWithError()`.
nonisolated enum OnboardingBypass {

    static let defaultRegionID = 1
    static let currentRegionIdentifierKey = "OBACurrentRegionIdentifierUserDefaultsKey"
    static let automaticallySelectRegionKey = "OBAAutomaticallySelectRegionUserDefaultsKey"
    static let seenStepVersionsKey = "OBAOnboardingSeenStepVersions"
    static let useMapPanelExperienceKey = "OBAUseMapPanelExperience"

    /// Keep in sync with `OnboardingStepID`. `.migration` is omitted on purpose: it
    /// does not track seen state and is only eligible when there is data to migrate.
    static let seenStepVersions = """
        <dict>\
        <key>welcome</key><integer>1</integer>\
        <key>location</key><integer>1</integer>\
        <key>region</key><integer>1</integer>\
        <key>notifications</key><integer>1</integer>\
        <key>mapPanelIntro</key><integer>1</integer>\
        <key>done</key><integer>1</integer>\
        </dict>
        """

    /// Default launch arguments targeting Puget Sound (OneBusAway) / PKS Poznan (KiedyBus),
    /// both bundled under region ID `1` in their respective `regions.json`.
    static var launchArguments: [String] {
        launchArguments(regionID: defaultRegionID, useClassicUI: true)
    }

    /// The map panel is the default; classic UI tests pass `-OBAUseMapPanelExperience NO`.
    static let classicUIArguments: [String] = ["-\(useMapPanelExperienceKey)", "NO"]

    /// Builds deterministic launch arguments for a given region ID and UI style.
    static func launchArguments(
        regionID: Int = defaultRegionID,
        useClassicUI: Bool = true,
        suppressTips: Bool = false
    ) -> [String] {
        var args = [
            "-AppleLanguages", "(en)",
            "-\(currentRegionIdentifierKey)", "<integer>\(regionID)</integer>",
            "-\(automaticallySelectRegionKey)", "NO",
            "-\(seenStepVersionsKey)", seenStepVersions,
            "-\(useMapPanelExperienceKey)", useClassicUI ? "NO" : "YES"
        ]
        if suppressTips {
            args += ["-com.apple.TipKit.HideAllTips", "1"]
        }
        return args
    }

    /// Configures `app` to bypass onboarding via `NSArgumentDomain` launch arguments
    /// and deterministic test environment flags.
    @MainActor
    static func configure(
        _ app: XCUIApplication,
        regionID: Int = defaultRegionID,
        useClassicUI: Bool = true,
        suppressTips: Bool = false,
        suppressAlertBulletins: Bool = true,
        skipStateRestoration: Bool = true
    ) {
        app.launchArguments += launchArguments(
            regionID: regionID,
            useClassicUI: useClassicUI,
            suppressTips: suppressTips
        )
        if suppressAlertBulletins {
            app.launchEnvironment["TEST_SUPPRESS_ALERT_BULLETINS"] = "1"
        }
        if skipStateRestoration {
            app.launchEnvironment["TEST_SKIP_STATE_RESTORATION"] = "1"
        }
    }
}
