//
//  TemperatureUnitPreference.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Persisted choice of temperature unit for weather.
///
/// The default follows Settings > General > Language & Region > Temperature
/// Unit. `UnitTemperature(forLocale:)` is the public API that honors that
/// override; `Locale.measurementSystem` only describes the region and misses
/// riders who keep a US region but set Celsius.
enum TemperatureUnitPreference: String, CaseIterable {
    case system
    case celsius
    case fahrenheit

    static let defaultsKey = "temperatureUnitPreference"

    init(userDefaults: UserDefaults) {
        self = userDefaults.string(forKey: Self.defaultsKey)
            .flatMap(Self.init(rawValue:)) ?? .system
    }

    func unit(for locale: Locale) -> UnitTemperature {
        switch self {
        case .system:
            return UnitTemperature(forLocale: locale)
        case .celsius:
            return .celsius
        case .fahrenheit:
            return .fahrenheit
        }
    }

    var localizedTitle: String {
        switch self {
        case .system:
            return OBALoc(
                "settings_controller.weather_section.temperature_unit.system",
                value: "Use iPhone Setting",
                comment: "Temperature unit option that follows the iPhone's Language & Region setting"
            )
        case .celsius:
            return OBALoc(
                "settings_controller.weather_section.temperature_unit.celsius",
                value: "Celsius (°C)",
                comment: "Temperature unit option that always shows Celsius"
            )
        case .fahrenheit:
            return OBALoc(
                "settings_controller.weather_section.temperature_unit.fahrenheit",
                value: "Fahrenheit (°F)",
                comment: "Temperature unit option that always shows Fahrenheit"
            )
        }
    }
}
