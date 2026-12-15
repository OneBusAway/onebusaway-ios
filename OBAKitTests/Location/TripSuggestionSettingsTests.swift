//
//  TripSuggestionSettingsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class TripSuggestionSettingsTests: OBATestCase {

    // MARK: - Default State

    @Test func `Default state is enabled`() {
        let suiteName = "TripSuggestionSettingsTests.default.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(TripSuggestionSettings.isEnabled(userDefaults: defaults) == true)
    }

    // MARK: - Toggling

    @Test func `setEnabled changes the value`() {
        let suiteName = "TripSuggestionSettingsTests.toggle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        TripSuggestionSettings.setEnabled(false, userDefaults: defaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: defaults) == false)

        TripSuggestionSettings.setEnabled(true, userDefaults: defaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: defaults) == true)
    }

    // MARK: - UserDefaults Suite Isolation

    @Test func `Settings are isolated per UserDefaults suite`() {
        let suiteName1 = "TripSuggestionSettingsTests.isolation.\(UUID().uuidString)"
        let suiteName2 = "TripSuggestionSettingsTests.isolation.\(UUID().uuidString)"
        let suite1 = UserDefaults(suiteName: suiteName1)!
        let suite2 = UserDefaults(suiteName: suiteName2)!
        defer {
            suite1.removePersistentDomain(forName: suiteName1)
            suite2.removePersistentDomain(forName: suiteName2)
        }

        TripSuggestionSettings.setEnabled(false, userDefaults: suite1)
        TripSuggestionSettings.setEnabled(true, userDefaults: suite2)

        #expect(TripSuggestionSettings.isEnabled(userDefaults: suite1) == false)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: suite2) == true)
    }

    // MARK: - Key Constant

    @Test func `Key constant matches expected value`() {
        #expect(TripSuggestionSettings.enabledKey == "OBATripSuggestionsEnabled")
    }

    // MARK: - Concurrent Access

    @Test func `Concurrent reads and writes are safe`() async {
        let suiteName = "TripSuggestionSettingsTests.concurrent.\(UUID().uuidString)"

        await withTaskGroup(of: Void.self) { group in
            // Writers
            for i in 0..<100 {
                group.addTask {
                    let defaults = UserDefaults(suiteName: suiteName)!
                    TripSuggestionSettings.setEnabled(i % 2 == 0, userDefaults: defaults)
                }
            }
            // Readers
            for _ in 0..<100 {
                group.addTask {
                    let defaults = UserDefaults(suiteName: suiteName)!
                    _ = TripSuggestionSettings.isEnabled(userDefaults: defaults)
                }
            }
        }

        // Final value should be one of the written values
        let defaults = UserDefaults(suiteName: suiteName)!
        let finalValue = TripSuggestionSettings.isEnabled(userDefaults: defaults)
        #expect(finalValue == true || finalValue == false)

        // Also verify the key was actually persisted
        #expect(defaults.object(forKey: TripSuggestionSettings.enabledKey) != nil)

        defaults.removePersistentDomain(forName: suiteName)
    }
}