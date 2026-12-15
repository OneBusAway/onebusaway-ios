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

    @Test func `WeatherDetailPopup renders without crashing in regular and compact vertical size classes`() throws {
        let display = try makeDisplay()
        let popup = WeatherDetailPopup(display: display, isPresented: .constant(true))

        let regularHost = UIHostingController(rootView: popup.environment(\.verticalSizeClass, .regular))
        regularHost.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        regularHost.view.layoutIfNeeded()

        let compactHost = UIHostingController(rootView: popup.environment(\.verticalSizeClass, .compact))
        compactHost.view.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
        compactHost.view.layoutIfNeeded()
    }

    @Test func `WeatherDetailPopup renders without crashing at accessibility Dynamic Type`() throws {
        let display = try makeDisplay()
        let popup = WeatherDetailPopup(display: display, isPresented: .constant(true))

        let a11yHost = UIHostingController(rootView: popup.environment(\.dynamicTypeSize, .accessibility3))
        a11yHost.view.frame = CGRect(x: 0, y: 0, width: 390, height: 1200)
        a11yHost.view.layoutIfNeeded()
    }
}
