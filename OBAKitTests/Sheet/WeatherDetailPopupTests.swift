//
//  WeatherDetailPopupTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class WeatherDetailPopupTests: OBATestCase {

    private func makeDisplay() throws -> WeatherDisplay {
        let data = Fixtures.loadData(file: "pugetsound-weather.json")
        let forecast = try JSONDecoder.obacoServiceDecoder.decode(WeatherForecast.self, from: data)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return WeatherDisplay(
            forecast: forecast,
            locale: Locale(identifier: "en_US"),
            unit: .fahrenheit,
            now: Date(timeIntervalSince1970: 1539810000),
            calendar: calendar
        )
    }

    @Test func `WeatherDetailPopup renders zero size when not presented or display is nil`() throws {
        let hiddenView = WeatherDetailPopup(display: try makeDisplay(), isPresented: .constant(false))
        let hiddenHost = UIHostingController(rootView: hiddenView)
        let hiddenFitted = hiddenHost.sizeThatFits(in: CGSize(width: 390, height: 844))
        #expect(hiddenFitted == .zero)

        let nilDisplayView = WeatherDetailPopup(display: nil, isPresented: .constant(true))
        let nilHost = UIHostingController(rootView: nilDisplayView)
        let nilFitted = nilHost.sizeThatFits(in: CGSize(width: 390, height: 844))
        #expect(nilFitted == .zero)
    }

    @Test func `WeatherDetailPopup renders card in regular and compact vertical size classes`() throws {
        let display = try makeDisplay()
        let popup = WeatherDetailPopup(display: display, isPresented: .constant(true))

        let regularHost = UIHostingController(rootView: popup.environment(\.verticalSizeClass, .regular))
        let regularFitted = regularHost.sizeThatFits(in: CGSize(width: 390, height: 844))

        let compactHost = UIHostingController(rootView: popup.environment(\.verticalSizeClass, .compact))
        let compactFitted = compactHost.sizeThatFits(in: CGSize(width: 844, height: 390))

        #expect(regularFitted.height > 0)
        #expect(compactFitted.width > 0)
    }

    @Test func `WeatherDetailPopup grows height at accessibility Dynamic Type`() throws {
        let display = try makeDisplay()
        let popup = WeatherDetailPopup(display: display, isPresented: .constant(true))

        let largeHost = UIHostingController(rootView: popup.environment(\.dynamicTypeSize, .large))
        let largeFitted = largeHost.sizeThatFits(in: CGSize(width: 390, height: 1200))

        let a11yHost = UIHostingController(rootView: popup.environment(\.dynamicTypeSize, .accessibility3))
        let a11yFitted = a11yHost.sizeThatFits(in: CGSize(width: 390, height: 1200))

        #expect(a11yFitted.height > largeFitted.height)
    }
}
