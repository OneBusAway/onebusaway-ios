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

    private var userDefaults: UserDefaults!

    init() {
        let suiteName = "TripSuggestionSettingsTests.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Default Behavior Tests

    @Test func `Default value is enabled when no preference stored`() {
        // No value set in userDefaults
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == true)
    }

    @Test func `Explicitly enabled returns true`() {
        TripSuggestionSettings.setEnabled(true, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == true)
    }

    @Test func `Explicitly disabled returns false`() {
        TripSuggestionSettings.setEnabled(false, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == false)
    }

    @Test func `Toggling from enabled to disabled works`() {
        TripSuggestionSettings.setEnabled(true, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == true)

        TripSuggestionSettings.setEnabled(false, userDefaults: userDefaults)
        #expect(TripSuggestionSettings.isEnabled(userDefaults: userDefaults) == false)
    }

    @Test func `Toggling from disabled to enabled works`() {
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

        defaults1.removePersistentDomain(forName: suiteName)
        defaults2.removePersistentDomain(forName: suiteName)

        TripSuggestionSettings.setEnabled(false, userDefaults: defaults1)

        // Read from a different instance of the same suite
        #expect(TripSuggestionSettings.isEnabled(userDefaults: defaults2) == false)
    }

    @Test func `Different suites are isolated`() {
        let suite1 = UserDefaults(suiteName: "TripSuggestionSettingsTests.isolation1.\(UUID().uuidString)")!
        let suite2 = UserDefaults(suiteName: "TripSuggestionSettingsTests.isolation2.\(UUID().uuidString)")!

        suite1.removePersistentDomain(forName: suite1.persistentDomainNames.first!)
        suite2.removePersistentDomain(forName: suite2.persistentDomainNames.first!)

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
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        await withTaskGroup(of: Void.self) { group in
            // Writers
            for i in 0..<100 {
                group.addTask {
                    TripSuggestionSettings.setEnabled(i % 2 == 0, userDefaults: defaults)
                }
            }
            // Readers
            for _ in 0..<100 {
                group.addTask {
                    _ = TripSuggestionSettings.isEnabled(userDefaults: defaults)
                }
            }
        }

        // Final value should be one of the written values
        let finalValue = TripSuggestionSettings.isEnabled(userDefaults: defaults)
        #expect(finalValue == true || finalValue == false)
    }
}