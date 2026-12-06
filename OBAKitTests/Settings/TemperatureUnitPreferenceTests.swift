//
//  TemperatureUnitPreferenceTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

@testable import OBAKit
import Foundation
import Testing

/// Tests for the persisted weather temperature choice: the explicit units and
/// the system option that follows the iPhone's Language & Region setting.
@MainActor
@Suite(.serialized)
final class TemperatureUnitPreferenceTests: OBATestCase {

    @Test func `Explicit units ignore the locale`() {
        let usLocale = Locale(identifier: "en_US")
        let frenchLocale = Locale(identifier: "fr_FR")

        #expect(TemperatureUnitPreference.celsius.unit(for: usLocale) == .celsius)
        #expect(TemperatureUnitPreference.celsius.unit(for: frenchLocale) == .celsius)
        #expect(TemperatureUnitPreference.fahrenheit.unit(for: usLocale) == .fahrenheit)
        #expect(TemperatureUnitPreference.fahrenheit.unit(for: frenchLocale) == .fahrenheit)
    }

    /// The system option delegates to `UnitTemperature(forLocale:)`, the API
    /// that honors the iPhone's Temperature Unit override.
    @Test func `System follows the locale's temperature unit`() {
        let locale = Locale(identifier: "fr_FR")
        #expect(TemperatureUnitPreference.system.unit(for: locale) == UnitTemperature(forLocale: locale))
    }
}
