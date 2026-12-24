//
//  TripPageHeightTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit

/// The trip page's height reading, which caps its action bar at accessibility sizes.
///
/// Dragging the trip sheet at those sizes read the page back as two heights one
/// floating-point step apart, and writing each moved the cap that produced the other:
/// one render pass that never ended. That loop can't be shown in a hosted test, because
/// it never returns, and no time limit can interrupt a main thread that never yields.
/// So these pin the reading instead, with the values recorded from the frozen app.
@Suite(.serialized)
struct TripPageHeightTests {

    @Test func `The two heights a 3x sheet drag read back are one value`() {
        let first = TripPageView.pixelAligned(471.3333333333333, scale: 3)
        let second = TripPageView.pixelAligned(471.33333333333326, scale: 3)

        #expect(first == second)
    }

    @Test func `Readings either side of a half point at 2x are one value`() {
        let below = TripPageView.pixelAligned(471.49999999999994, scale: 2)
        let above = TripPageView.pixelAligned(471.50000000000006, scale: 2)

        #expect(below == above)
        #expect(below == 471.5)
    }

    /// The cap has to follow the sheet, so a real change, however small, still counts.
    @Test func `A one pixel change in the sheet's height still changes the reading`() {
        #expect(TripPageView.pixelAligned(471.3333333333333, scale: 3) < TripPageView.pixelAligned(471.6666666666667, scale: 3))
        #expect(TripPageView.pixelAligned(471.5, scale: 2) < TripPageView.pixelAligned(472, scale: 2))
    }
}
