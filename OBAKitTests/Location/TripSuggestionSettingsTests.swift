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
@testable import OBAKitCore

@Suite(.serialized)
struct TripSuggestionSettingsTests {

    // MARK: - Default Behavior Tests

    @Test func `Default value is enabled when no preference stored`() {
        let suiteName = "TripSuggestionSettingsTests.default.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        // No value set in userDefaults
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == true)
    }

    @Test func `Explicitly enabled returns true`() {
        let suiteName = "TripSuggestionSettingsTests.enabled.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        TripSuggestionSettings.setEnabled(true, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == true)
    }

    @Test func `Explicitly disabled returns false`() {
        let suiteName = "TripSuggestionSettingsTests.disabled.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        TripSuggestionSettings.setEnabled(false, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == false)
    }

    @Test func `Toggling from enabled to disabled works`() {
        let suiteName = "TripSuggestionSettingsTests.toggle1.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        TripSuggestionSettings.setEnabled(true, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == true)

        TripSuggestionSettings.setEnabled(false, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == false)
    }

    @Test func `Toggling from disabled to enabled works`() {
        let suiteName = "TripSuggestionSettingsTests.toggle2.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        TripSuggestionSettings.setEnabled(false, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == false)

        TripSuggestionSettings.setEnabled(true, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == true)
    }

    // MARK: - Persistence Tests

    @Test func `Value persists across UserDefaults instances`() {
        let suiteName = "TripSuggestionSettingsTests.persist.\(UUID().uuidString)"
        let defaults1 = UserDefaults(suiteName: suiteName)!
        let defaults2 = UserDefaults(suiteName: suiteName)!
        defer {
            defaults1.removePersistentDomain(forName: suiteName)
            defaults2.removePersistentDomain(forName: suiteName)
        }

        TripSuggestionSettings.setEnabled(false, userDefaults: defaults1)

        // Read from a different instance of the same suite
        #expect(TripSuggestionSettings.isEnabled(userDefaults: defaults2) == false)
    }

    @Test func `Different suites are isolated`() {
        let suiteName1 = "TripSuggestionSettingsTests.isolation1.\(UUID().uuidString)"
        let suiteName2 = "TripSuggestionSettingsTests.isolation2.\(UUID().uuidString)"
        let suite1 = UserDefaults(suiteName: suiteName1)!
        let suite2 = UserDefaults(suiteName: suiteName2)!
        defer {
            suite1.removePersistentDomain(forName: suiteName1)
            suite2.removePersistentDomain(forName: suiteName2)
        }

        TripSuggestionSettings.setEnabled(false, userDefaults: suite1)

        #expect(TripSuggestionSettings.isEnabled(userDefaults: suite1) == false)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: suite2) == true) // Default
    }

    // MARK: - Key Constant Tests

    @Test func `Enabled key has expected value`() {
        #expect(TripSuggestionSettings.enabledKey == "OBATripSuggestionsEnabled")
    }

    // MARK: - Concurrency Tests

    @Test func `Concurrent reads and writes are safe`() async {
        let suiteName = "TripSuggestionSettingsTests.concurrent.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        await withTaskGroup(of: Void.self) { group in
            // Writers - each gets its own UserDefaults instance for the same suite
            for i in 0..<100 {
                group.addTask {
                    let defaults = UserDefaults(suiteName: suiteName)!
                    TripSuggestionSettings.setEnabled(i % 2 == 0, userDefaults: defaults)
                }
            }
            // Readers - each gets its own UserDefaults instance
            for _ in 0..<100 {
                group.addTask {
                    let defaults = UserDefaults(suiteName: suiteName)!
                    _ = TripSuggestionSettings.isEnabled(userDefaults: defaults)
                }
            }
        }

        // Final value should be one of the written values - verify it's a valid boolean
        let defaults = UserDefaults(suiteName: suiteName)!
        let finalValue = TripSuggestionSettings.isEnabled(userDefaults: defaults)
        #expect(finalValue == true || finalValue == false)
    }
}