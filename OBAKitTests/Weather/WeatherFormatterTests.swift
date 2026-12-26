//
//  WeatherFormatterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// Tests for `WeatherFormatter`: pure-function helpers feeding both the UIKit
/// weather button and the SwiftUI weather card.
@MainActor
@Suite(.serialized)
final class WeatherFormatterTests {

    // MARK: - systemImageName

    @Test func `System image name known keys`() {
        let cases: [(key: String, symbol: String)] = [
            ("clear-day", "sun.max.fill"),
            ("clear-night", "moon.stars.fill"),
            ("partly-cloudy-day", "cloud.sun.fill"),
            ("partly-cloudy-night", "cloud.moon.fill"),
            ("cloudy", "cloud.fill"),
            ("rain", "cloud.rain.fill"),
            ("sleet", "cloud.sleet.fill"),
            ("snow", "cloud.snow.fill"),
            ("wind", "wind"),
            ("fog", "cloud.fog.fill")
        ]
        for c in cases {
            #expect(WeatherFormatter.systemImageName(for: c.key) == c.symbol)
        }
    }

    @Test func `System image name unknown key falls back to cloud`() {
        #expect(WeatherFormatter.systemImageName(for: "tornado") == "cloud.fill")
        #expect(WeatherFormatter.systemImageName(for: "") == "cloud.fill")
    }

    // MARK: - conditionText

    @Test func `Condition text groups day and night variants`() {
        #expect(WeatherFormatter.conditionText(for: "clear-day") == WeatherFormatter.conditionText(for: "clear-night"))
        #expect(WeatherFormatter.conditionText(for: "partly-cloudy-day") == WeatherFormatter.conditionText(for: "partly-cloudy-night"))
    }

    @Test func `Condition text unknown key returns placeholder`() {
        #expect(WeatherFormatter.conditionText(for: "tornado") == "—")
    }

    // MARK: - Metadata single-source-of-truth

    /// Guards against the drift the fix for #1174 removes: every icon key the
    /// warning gate accepts must also produce a real condition string, not
    /// the "—" fallback. If a future key is added to the metadata table
    /// without a matching `ConditionKey` case, this fails.
    @Test func `Is known icon key implies condition text`() {
        let placeholder = OBALoc(
            "weather.condition.unknown",
            value: "—",
            comment: "Weather condition placeholder when the icon key is unknown."
        )
        for key in WeatherFormatter.knownIconKeys {
            #expect(WeatherFormatter.isKnownIconKey(key) == true)
            #expect(WeatherFormatter.conditionText(for: key) != placeholder)
        }
    }

    // MARK: - formatTemp (unit-dependent)

    @Test func `Format temp fahrenheit includes the unit`() {
        let result = WeatherFormatter.formatTemp(50, unit: .fahrenheit, locale: Locale(identifier: "en_US"))
        #expect(result == "50°F")
    }

    @Test func `Format temp celsius converts and includes the unit`() {
        // 50°F == 10°C
        let result = WeatherFormatter.formatTemp(50, unit: .celsius, locale: Locale(identifier: "en_US"))
        #expect(result == "10°C")
    }

    /// Arabic's short style uses the Celsius letter for both units, so the
    /// formatter must use the medium style to keep Fahrenheit labelled
    /// correctly.
    @Test func `Format temp labels Arabic Fahrenheit correctly`() {
        let fahrenheit = WeatherFormatter.formatTemp(50, unit: .fahrenheit, locale: Locale(identifier: "ar"))
        let celsius = WeatherFormatter.formatTemp(10, unit: .celsius, locale: Locale(identifier: "ar"))

        #expect(fahrenheit.contains("ف"))
        #expect(!fahrenheit.hasSuffix("م"))
        #expect(celsius.contains("م"))
    }

    @Test func `Format temp without unit keeps the selected unit across locales`() {
        #expect(WeatherFormatter.formatTempWithoutUnit(50, unit: .fahrenheit, locale: Locale(identifier: "en_US")) == "50°")
        #expect(WeatherFormatter.formatTempWithoutUnit(50, unit: .celsius, locale: Locale(identifier: "en_US")) == "10°")
        #expect(WeatherFormatter.formatTempWithoutUnit(50, unit: .fahrenheit, locale: Locale(identifier: "fr_FR")) == "50°")
        #expect(WeatherFormatter.formatTempWithoutUnit(50, unit: .celsius, locale: Locale(identifier: "fr_FR")) == "10°")
    }

    // MARK: - formatWindSpeed

    @Test func `Format wind speed us locale uses mph`() {
        let result = WeatherFormatter.formatWindSpeed(16.0934, locale: Locale(identifier: "en_US"))
        #expect(result == "10 mph")
    }

    @Test func `Format wind speed uk locale uses mph`() {
        let result = WeatherFormatter.formatWindSpeed(16.0934, locale: Locale(identifier: "en_GB"))
        #expect(result == "10 mph")
    }

    @Test func `Format wind speed metric locale uses kmh`() {
        let result = WeatherFormatter.formatWindSpeed(10, locale: Locale(identifier: "fr_FR"))
        // French separates number and unit with a narrow no-break space, not ASCII.
        #expect(result == "10\u{202F}km/h")
    }

    @Test func `Format wind speed uses the locale's unit symbol and digits`() {
        let russian = WeatherFormatter.formatWindSpeed(10, locale: Locale(identifier: "ru_RU"))
        #expect(russian.contains("км/ч"))

        let arabic = WeatherFormatter.formatWindSpeed(10, locale: Locale(identifier: "ar_SA"))
        #expect(arabic.contains("١٠"))
        #expect(!arabic.contains("km/h"))
    }

    // MARK: - formatTime

    @Test func `Format time us locale has am pm marker`() {
        // Don't pin to a specific hour — the formatter renders in whatever
        // `NSTimeZone.default` is, which OBATestCase pins to GMT for the bundle
        // but this suite does not inherit. The contract for en_US is
        // "12-hour clock with an AM/PM marker", which we can check regardless
        // of which hour the date lands on.
        let date = Date(timeIntervalSince1970: 1782525600)
        let result = WeatherFormatter.formatTime(date, locale: Locale(identifier: "en_US")).uppercased()
        #expect((result.contains("AM") || result.contains("PM")) == true)
    }

    @Test func `Format time 24 hour locale has no am pm`() {
        let date = Date(timeIntervalSince1970: 1782525600)
        let result = WeatherFormatter.formatTime(date, locale: Locale(identifier: "fr_FR")).uppercased()
        #expect(!result.contains("AM"))
        #expect(!result.contains("PM"))
    }

    // MARK: - highLow

    @Test func `High low returns nil for empty forecasts`() {
        #expect(WeatherFormatter.highLow(from: [], unit: .fahrenheit, locale: Locale(identifier: "en_US")) == nil)
    }

    /// `highLow` summarises whatever window it's handed — `upcomingHourly` is
    /// the helper that caps at 24, drops past-hour entries, and de-dupes, so
    /// the cap test belongs there. This test pins the cap end-to-end: feed
    /// 25 raw entries with an outlier 25th, send them through `upcomingHourly`
    /// → `highLow`, and confirm the outlier is dropped.
    @Test func `High low through upcoming hourly capped at 24 entries`() {
        // Anchor "now" at epoch 0 (UTC) so the upcomingHourly past-hour filter
        // sees the synthesised entries as upcoming.
        let now = Date(timeIntervalSince1970: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!

        // First 24 entries stay in the 50–60°F band; entry 25 is a 200°F
        // outlier that must be ignored if the 24-cap holds.
        var json: [[String: Any]] = (0..<24).map { i in
            [
                "icon": "clear-day",
                "precip_per_hour": 0.0,
                "precip_probability": 0.0,
                "summary": "Clear",
                "temperature": 50.0 + Double(i % 10),
                "temperature_feels_like": 0.0,
                "time": TimeInterval(i * 3600),
                "wind_speed": 0.0
            ]
        }
        json.append([
            "icon": "clear-day",
            "precip_per_hour": 0.0,
            "precip_probability": 0.0,
            "summary": "Hot",
            "temperature": 200.0,
            "temperature_feels_like": 0.0,
            "time": TimeInterval(25 * 3600),
            "wind_speed": 0.0
        ])
        let data = try! JSONSerialization.data(withJSONObject: json)
        let hourly = try! JSONDecoder().decode([WeatherForecast.HourlyForecast].self, from: data)

        // A missing observation leaves a gap. The next day's outlier must
        // stay outside the forecast even when fewer than 24 entries remain.
        let sparse = WeatherFormatter.upcomingHourly(from: Array(hourly.dropFirst()), now: now, calendar: calendar)
        #expect(sparse.count == 23)
        #expect(sparse.map(\.temperature).max() == 59)

        let window = WeatherFormatter.upcomingHourly(from: hourly, now: now, calendar: calendar)
        let result = WeatherFormatter.highLow(from: window, unit: .fahrenheit, locale: Locale(identifier: "en_US"))

        #expect(result != nil)
        // 200°F would clearly show up if the cap weren't enforced.
        #expect(result?.high.contains("200") == false)
        #expect(result?.high.contains("59") == true)
        #expect(result?.low.contains("50") == true)
        #expect(result?.high.contains("°F") == true)
    }

    // MARK: - upcomingHourly Edge Cases

    @Test func `Upcoming hourly deduplicates identical timestamps and drops past hours`() {
        let now = Date(timeIntervalSince1970: 3600 * 5) // Hour 5
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!

        // Create entries: hour 3 (past), hour 4 (past), hour 5 (current hour start),
        // hour 6 (duplicate 1), hour 6 (duplicate 2 with different temperature), hour 7.
        let json: [[String: Any]] = [
            ["icon": "clear-day", "precip_per_hour": 0.0, "precip_probability": 0.0, "summary": "Past", "temperature": 40.0, "temperature_feels_like": 0.0, "time": TimeInterval(3600 * 3), "wind_speed": 0.0],
            ["icon": "clear-day", "precip_per_hour": 0.0, "precip_probability": 0.0, "summary": "Past", "temperature": 42.0, "temperature_feels_like": 0.0, "time": TimeInterval(3600 * 4), "wind_speed": 0.0],
            ["icon": "clear-day", "precip_per_hour": 0.0, "precip_probability": 0.0, "summary": "Current", "temperature": 55.0, "temperature_feels_like": 0.0, "time": TimeInterval(3600 * 5), "wind_speed": 0.0],
            ["icon": "clear-day", "precip_per_hour": 0.0, "precip_probability": 0.0, "summary": "DupFirst", "temperature": 60.0, "temperature_feels_like": 0.0, "time": TimeInterval(3600 * 6), "wind_speed": 0.0],
            ["icon": "rain", "precip_per_hour": 0.0, "precip_probability": 0.0, "summary": "DupSecond", "temperature": 99.0, "temperature_feels_like": 0.0, "time": TimeInterval(3600 * 6), "wind_speed": 0.0],
            ["icon": "cloudy", "precip_per_hour": 0.0, "precip_probability": 0.0, "summary": "Next", "temperature": 65.0, "temperature_feels_like": 0.0, "time": TimeInterval(3600 * 7), "wind_speed": 0.0]
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)
        let hourly = try! JSONDecoder().decode([WeatherForecast.HourlyForecast].self, from: data)

        let window = WeatherFormatter.upcomingHourly(from: hourly, now: now, calendar: calendar)

        // Past hours (3, 4) must be dropped
        #expect(window.count == 3)
        #expect(window[0].time == Date(timeIntervalSince1970: 3600 * 5))
        #expect(window[0].temperature == 55.0)

        // Duplicate hour 6 must keep the first occurrence (temperature 60.0, not 99.0)
        #expect(window[1].time == Date(timeIntervalSince1970: 3600 * 6))
        #expect(window[1].temperature == 60.0)

        #expect(window[2].time == Date(timeIntervalSince1970: 3600 * 7))
        #expect(window[2].temperature == 65.0)
    }
}
