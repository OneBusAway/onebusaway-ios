//
//  MarqueeTextTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit

/// When the trip page's title scrolls, how many lines it takes, and how far it has moved,
/// without a view.
@MainActor
@Suite(.serialized)
struct MarqueeTextTests {

    private let wide = MarqueeMotion(textWidth: 300, availableWidth: 200, reduceMotion: false)

    // MARK: - Whether it scrolls

    @Test func `Text that fits sits still`() {
        #expect(!MarqueeMotion(textWidth: 120, availableWidth: 200, reduceMotion: false).scrolls)
    }

    @Test func `Text exactly as wide as its space sits still`() {
        #expect(!MarqueeMotion(textWidth: 200, availableWidth: 200, reduceMotion: false).scrolls)
    }

    @Test func `Text wider than its space scrolls`() {
        #expect(wide.scrolls)
    }

    @Test func `Reduce Motion keeps wide text still`() {
        let motion = MarqueeMotion(textWidth: 300, availableWidth: 200, reduceMotion: true)
        #expect(!motion.scrolls)
        #expect(motion.offset(after: MarqueeMotion.pause + 2) == 0)
    }

    /// The first layout pass reports no width yet; that isn't a reason to scroll.
    @Test func `Nothing scrolls before its space is measured`() {
        #expect(!MarqueeMotion(textWidth: 300, availableWidth: 0, reduceMotion: false).scrolls)
    }

    // MARK: - How many lines it takes

    @Test func `With Reduce Motion on, text that may wrap has no line limit`() {
        let motion = MarqueeMotion(textWidth: 300, availableWidth: 200, reduceMotion: true)
        #expect(motion.lineLimit(wrapsWhenStill: true) == nil)
    }

    /// The trip page's title at the sheet's smallest detent, where a second line would be clipped.
    @Test func `With Reduce Motion on, text that may not wrap keeps to one line`() {
        let motion = MarqueeMotion(textWidth: 300, availableWidth: 200, reduceMotion: true)
        #expect(motion.lineLimit(wrapsWhenStill: false) == 1)
    }

    @Test func `With Reduce Motion off, text keeps to one line whether or not it may wrap`() {
        #expect(wide.lineLimit(wrapsWhenStill: true) == 1)
        #expect(wide.lineLimit(wrapsWhenStill: false) == 1)
    }

    // MARK: - How far it has moved

    @Test func `It rests at home before each pass`() {
        #expect(wide.offset(after: 0) == 0)
        #expect(wide.offset(after: MarqueeMotion.pause / 2) == 0)
        #expect(wide.offset(after: MarqueeMotion.pause + 1) > 0)
    }

    /// Text plus gap per pass brings the second copy to where the first began.
    @Test func `Each pass moves the text by its width and the gap`() {
        let quarter = wide.offset(after: MarqueeMotion.pause + MarqueeMotion.passDuration / 4)
        let threeQuarters = wide.offset(after: MarqueeMotion.pause + MarqueeMotion.passDuration * 3 / 4)
        #expect(abs((threeQuarters - quarter) - (300 + MarqueeMotion.gap) / 2) < 0.001)
    }

    @Test func `It starts again after each pass`() {
        let cycle = MarqueeMotion.pause + MarqueeMotion.passDuration
        let first = wide.offset(after: MarqueeMotion.pause + 2)
        let second = wide.offset(after: cycle + MarqueeMotion.pause + 2)
        #expect(first > 0)
        #expect(abs(first - second) < 0.001)
    }
}
