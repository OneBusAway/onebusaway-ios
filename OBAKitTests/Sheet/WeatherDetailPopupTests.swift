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

    private func makeDisplay() -> WeatherDisplay {
        let now = Date(timeIntervalSinceReferenceDate: 1_700_000_000)
        let hourly = (0..<6).map { offset in
            WeatherDisplay.HourlyItem(
                id: offset,
                time: now.addingTimeInterval(Double(offset) * 3600),
                symbolName: "sun.max.fill",
                temperatureCelsius: 18.0 + Double(offset)
            )
        }
        return WeatherDisplay(
            currentTemperatureCelsius: 19.5,
            conditionSymbolName: "sun.max.fill",
            conditionDescription: "Clear",
            highCelsius: 23.0,
            lowCelsius: 12.0,
            precipitationChance: 10,
            windSpeedKph: 11.0,
            humidityPercent: 55,
            hourly: hourly,
            locationName: "Seattle",
            attributionURL: URL(string: "https://example.com/weather")
        )
    }

    @Test func `WeatherDetailPopup renders zero size when not presented or display is nil`() {
        let hiddenView = WeatherDetailPopup(display: makeDisplay(), isPresented: .constant(false))
        let hiddenHost = UIHostingController(rootView: hiddenView)
        let hiddenFitted = hiddenHost.sizeThatFits(in: CGSize(width: 390, height: 844))
        #expect(hiddenFitted == .zero)

        let nilDisplayView = WeatherDetailPopup(display: nil, isPresented: .constant(true))
        let nilHost = UIHostingController(rootView: nilDisplayView)
        let nilFitted = nilHost.sizeThatFits(in: CGSize(width: 390, height: 844))
        #expect(nilFitted == .zero)
    }

    @Test func `WeatherDetailPopup renders card in regular and compact vertical size classes`() {
        let display = makeDisplay()
        let popup = WeatherDetailPopup(display: display, isPresented: .constant(true))

        let regularHost = UIHostingController(rootView: popup.environment(\.verticalSizeClass, .regular))
        let regularFitted = regularHost.sizeThatFits(in: CGSize(width: 390, height: 844))

        let compactHost = UIHostingController(rootView: popup.environment(\.verticalSizeClass, .compact))
        let compactFitted = compactHost.sizeThatFits(in: CGSize(width: 844, height: 390))

        #expect(regularFitted.height > 0)
        #expect(compactFitted.width > 0)
    }

    @Test func `WeatherDetailPopup grows height at accessibility Dynamic Type`() {
        let display = makeDisplay()
        let popup = WeatherDetailPopup(display: display, isPresented: .constant(true))

        let largeHost = UIHostingController(rootView: popup.environment(\.dynamicTypeSize, .large))
        let largeFitted = largeHost.sizeThatFits(in: CGSize(width: 390, height: 844))

        let a11yHost = UIHostingController(rootView: popup.environment(\.dynamicTypeSize, .accessibility3))
        let a11yFitted = a11yHost.sizeThatFits(in: CGSize(width: 390, height: 1200))

        #expect(a11yFitted.height >= largeFitted.height)
    }
}
