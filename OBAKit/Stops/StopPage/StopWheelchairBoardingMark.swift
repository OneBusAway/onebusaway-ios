//
//  StopWheelchairBoardingMark.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// How the stop page headers show whether a rider in a wheelchair can board.
///
/// An accessible stop gets the wheelchair symbol after its code and direction: in a
/// region that reports it, almost every stop is accessible, so words there would repeat
/// on every page. One that isn't gets "Not wheelchair accessible" on a line of its own,
/// since that is the stop a rider has to plan around. A stop whose agency doesn't say
/// gets nothing, because unknown is not the same as not accessible.
///
/// Only drawn: each header's spoken label says the same thing in words.
nonisolated enum StopWheelchairBoardingMark: Equatable {
    /// The symbol, after the subtitle.
    case symbol
    /// The symbol and these words, on their own line under the subtitle.
    case line(String)

    static let symbolName = "figure.roll"

    init?(_ boarding: WheelchairBoarding) {
        switch boarding {
        case .accessible:
            self = .symbol
        case .notAccessible:
            guard let text = Formatters.wheelchairBoardingText(boarding) else { return nil }
            self = .line(text)
        case .unknown:
            return nil
        }
    }

    /// `subtitle`, followed by the symbol when the stop is accessible. One `Text`, so
    /// the symbol wraps with the subtitle in a container that wraps text. The pushed
    /// page's `FlowLayout` doesn't, so it draws the symbol as an item of its own.
    static func subtitle(_ subtitle: String, boarding: WheelchairBoarding) -> Text {
        guard Self(boarding) == .symbol else { return Text(subtitle) }
        return Text("\(subtitle) · \(Image(systemName: symbolName))")
    }

    /// The line under the subtitle for a stop that isn't accessible; nil otherwise.
    /// A plain wrapping `Text`, so the words are never cut off at large text sizes.
    static func line(for boarding: WheelchairBoarding) -> Text? {
        guard case .line(let text) = Self(boarding) else { return nil }
        return Text("\(Image(systemName: symbolName)) \(text)")
    }
}
