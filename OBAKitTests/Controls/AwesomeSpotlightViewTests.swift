//
//  AwesomeSpotlightViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import Testing
import OBAKitCore
@testable import OBAKit

@MainActor
@Suite(.serialized)
final class AwesomeSpotlightViewTests {

    @Test func testAwesomeSpotlightViewConvenienceInitConfiguresState() {
        let frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let spotlight1 = AwesomeSpotlight(rect: CGRect(x: 10, y: 10, width: 50, height: 30), attributedText: NSAttributedString(string: "Step 1"))
        let spotlight2 = AwesomeSpotlight(rect: CGRect(x: 10, y: 100, width: 50, height: 30), attributedText: NSAttributedString(string: "Step 2"))

        let view = AwesomeSpotlightView(frame: frame, spotlight: [spotlight1, spotlight2])

        #expect(view.spotlightsArray.count == 2)
        #expect(view.currentIndex == 0)
        #expect(!view.isShowed)
        #expect(view.frame == frame)
    }

    @Test func testCustomSpotlightMaskColorUpdatesLayer() throws {
        let frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let spotlight = AwesomeSpotlight(rect: CGRect(x: 10, y: 10, width: 50, height: 30), attributedText: NSAttributedString(string: "Step 1"))
        let view = AwesomeSpotlightView(frame: frame, spotlight: [spotlight])

        let customColor = UIColor.red
        view.spotlightMaskColor = customColor

        let shapeLayer = try #require(view.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        #expect(shapeLayer.fillColor == customColor.cgColor)
    }

    @Test func testSkipSpotlightDefaultTitles() {
        let frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let spotlight = AwesomeSpotlight(rect: CGRect(x: 10, y: 10, width: 50, height: 30), attributedText: NSAttributedString(string: "Step 1"))
        let view = AwesomeSpotlightView(frame: frame, spotlight: [spotlight])

        #expect(view.skipButtonModel.title == Strings.skip)
        #expect(view.skipButtonLastStepTitle == Strings.done)
    }

    @Test(.timeLimit(.minutes(1))) func `Skip button turns into Done on the last step`() async throws {
        let frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let spotlight1 = AwesomeSpotlight(rect: CGRect(x: 10, y: 10, width: 50, height: 30), attributedText: NSAttributedString(string: "Step 1"))
        let spotlight2 = AwesomeSpotlight(rect: CGRect(x: 10, y: 100, width: 50, height: 30), attributedText: NSAttributedString(string: "Step 2"))
        let view = AwesomeSpotlightView(frame: frame, spotlight: [spotlight1, spotlight2])
        view.skipButtonModel.isEnable = true
        view.animationDuration = 0

        // `start` shows the first step straight after calling its completion,
        // before this test resumes.
        await withCheckedContinuation { continuation in
            view.start { continuation.resume() }
        }
        // The button is private; it's the view's only button.
        let skipButton = try #require(view.subviews.compactMap { $0 as? UIButton }.first)
        #expect(skipButton.title(for: .normal) == Strings.skip)

        view.userDidTap(UITapGestureRecognizer())

        #expect(view.currentIndex == 1)
        #expect(skipButton.title(for: .normal) == Strings.done)
    }
}
