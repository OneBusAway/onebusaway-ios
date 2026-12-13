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

/// Configures launch arguments and UserDefaults (both standard and active App Group
/// suites) so UI tests launch past onboarding directly onto the main map UI across
/// clean and existing simulator instances and across white-label targets
/// (OneBusAway and KiedyBus).
///
/// Injecting the current region is not enough. `OnboardingStepStore.backfillIfNeeded`
/// only marks `.welcome`, `.location`, `.region` and `.done` as seen, deliberately
/// leaving `.notifications` out, and that step is eligible whenever a push service is
/// configured and notification authorization is still undetermined. Both hold on a
/// fresh simulator, so the app launches into "Stay ahead of disruptions" and no test
/// that waits on the main UI can ever pass.
///
/// Writing the seen-version store directly through both `UserDefaults` suites and the
/// `NSArgumentDomain` makes every registry step seen, so the computed flow is empty.
/// The keys mirror `OnboardingStepID`'s raw values; a UI test bundle cannot import
/// OBAKit's internals, so adding a step to the registry means adding it here too.
/// `nonisolated` so the `nonisolated` XCTestCase subclasses can read it: the target
/// defaults to main-actor isolation, which would otherwise make these properties
/// unreachable from `setUpWithError()`.
nonisolated enum OnboardingBypass {

    private final class BundleToken {}

    static let defaultRegionID = 1
    static let currentRegionIdentifierKey = "OBACurrentRegionIdentifierUserDefaultsKey"
    static let automaticallySelectRegionKey = "OBAAutomaticallySelectRegionUserDefaultsKey"
    static let seenStepVersionsKey = "OBAOnboardingSeenStepVersions"
    static let useMapPanelExperienceKey = "OBAUseMapPanelExperience"

    /// Known white-label App Group suites so repeated UI runs prime any host suite
    /// even when the UI test runner derives a target bundle ID dynamically.
    static let knownAppGroupIdentifiers: [String] = [
        "group.org.onebusaway.iphone",
        "group.pl.kiedybus.iphone"
    ]

    /// Keep in sync with `OnboardingStepID`. `.migration` is omitted on purpose: it
    /// does not track seen state and is only eligible when there is data to migrate.
    static let seenStepVersionsDictionary: [String: Int] = [
        "welcome": 1,
        "location": 1,
        "region": 1,
        "notifications": 1,
        "mapPanelIntro": 1,
        "done": 1
    ]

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

    /// Resolves the active App Group identifier from the running test bundle
    /// (supporting OneBusAway, KiedyBus, and custom white-label forks), falling
    /// back to known white-label suites.
    static func resolvedAppGroupIdentifiers(
        bundle: Bundle = Bundle(for: BundleToken.self),
        extraSuites: [String] = []
    ) -> [String] {
        var suites: [String] = []

        if let config = bundle.object(forInfoDictionaryKey: "OBAKitConfig") as? [String: Any],
           let explicitGroup = config["AppGroup"] as? String,
           !explicitGroup.isEmpty {
            suites.append(explicitGroup)
        }

        if let bundleID = bundle.bundleIdentifier {
            // UI test runners use "<hostBundleID>.OBAKitUITests" or "...UITests-Runner".
            let trimmed = bundleID
                .replacingOccurrences(of: ".OBAKitUITests-Runner", with: "")
                .replacingOccurrences(of: ".OBAKitUITests", with: "")
                .replacingOccurrences(of: "-Runner", with: "")
            if !trimmed.isEmpty, trimmed != bundleID {
                suites.append("group.\(trimmed)")
            }
        }

        suites.append(contentsOf: knownAppGroupIdentifiers)
        suites.append(contentsOf: extraSuites)

        var seen = Set<String>()
        return suites.filter { seen.insert($0).inserted }
    }

    /// Writes onboarding completion flags and default region ID into both
    /// `UserDefaults.standard` and resolved target App Group suites.
    static func seedDefaults(
        regionID: Int = defaultRegionID,
        useClassicUI: Bool = true,
        extraSuites: [String] = []
    ) {
        let targetDefaults = [UserDefaults.standard] + resolvedAppGroupIdentifiers(extraSuites: extraSuites)
            .compactMap { UserDefaults(suiteName: $0) }

        for defaults in targetDefaults {
            defaults.set(regionID, forKey: currentRegionIdentifierKey)
            defaults.set(false, forKey: automaticallySelectRegionKey)
            defaults.set(seenStepVersionsDictionary, forKey: seenStepVersionsKey)
            defaults.set(!useClassicUI, forKey: useMapPanelExperienceKey)
        }
    }

    /// Configures `app` to bypass onboarding across clean and existing simulator states.
    @MainActor
    static func configure(
        _ app: XCUIApplication,
        regionID: Int = defaultRegionID,
        useClassicUI: Bool = true,
        suppressTips: Bool = false,
        suppressAlertBulletins: Bool = true,
        skipStateRestoration: Bool = true,
        extraSuites: [String] = []
    ) {
        seedDefaults(regionID: regionID, useClassicUI: useClassicUI, extraSuites: extraSuites)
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
