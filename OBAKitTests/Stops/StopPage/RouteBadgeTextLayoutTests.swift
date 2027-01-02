//
//  RouteBadgeTextLayoutTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreGraphics
import Testing
@testable import OBAKit

/// How a route badge sets its text. A route with only a name ("First Hill
/// Streetcar") was shrunk onto one line at about 6 points and still cut short.
@MainActor
@Suite(.serialized)
struct RouteBadgeTextLayoutTests {
    typealias TextLayout = OBAKit.RouteBadgeView.TextLayout

    @Test(arguments: [("8", 18), ("44", 18), ("554X", 13), ("C Line", 13)])
    func `A code sets on one line`(name: String, pointSize: Int) {
        let layout = TextLayout(for: name)

        #expect(layout.lineLimit == 1)
        #expect(layout.pointSize == CGFloat(pointSize))
    }

    @Test func `A name sets on up to three lines at the legible minimum, unshrunk`() {
        let layout = TextLayout(for: "First Hill Streetcar")

        #expect(layout.lineLimit == 3)
        #expect(layout.pointSize == 11)
        #expect(layout.minimumScaleFactor == 1)
    }

    @Test func `A small badge gives a name fewer lines`() {
        #expect(TextLayout(for: "First Hill Streetcar", side: 32).lineLimit == 2)
        #expect(TextLayout(for: "First Hill Streetcar", side: 48).lineLimit == 3)
    }
}
