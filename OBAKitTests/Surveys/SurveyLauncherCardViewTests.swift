//
//  SurveyLauncherCardViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class SurveyLauncherCardViewTests: OBATestCase {

    private func makeCard(style: SurveyLauncherCardView.Style) -> SurveyLauncherCardView {
        let card = SurveyLauncherCardView(style: style)
        card.translatesAutoresizingMaskIntoConstraints = false
        return card
    }

    private func fittedSize(of card: SurveyLauncherCardView, width: CGFloat = 358) -> CGSize {
        card.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
    }

    private func findButtons(in view: UIView) -> [UIButton] {
        var result: [UIButton] = []
        for subview in view.subviews {
            if let button = subview as? UIButton {
                result.append(button)
            }
            result.append(contentsOf: findButtons(in: subview))
        }
        return result
    }

    @Test func `configure(title:subtitle:) increases height when subtitle is non-empty`() {
        let withoutSubtitle = makeCard(style: .grouped)
        withoutSubtitle.configure(title: "Quick transit survey", subtitle: nil)
        let sizeWithout = fittedSize(of: withoutSubtitle)

        let withSubtitle = makeCard(style: .grouped)
        withSubtitle.configure(title: "Quick transit survey", subtitle: "Help improve local transit in 30 seconds.")
        let sizeWith = fittedSize(of: withSubtitle)

        #expect(sizeWith.height > sizeWithout.height)
    }

    @Test(arguments: [
        SurveyLauncherCardView.Style.grouped,
        SurveyLauncherCardView.Style.floating,
    ])
    func `SurveyLauncherCardView lays out with positive height across styles`(style: SurveyLauncherCardView.Style) {
        let card = makeCard(style: style)
        card.configure(title: "Rider Survey", subtitle: "Tell us about your trip")
        let size = fittedSize(of: card)
        #expect(size.width == 358)
        #expect(size.height >= 88)
    }

    @Test func `action buttons invoke onTakeSurvey and onDismiss callbacks`() {
        let card = makeCard(style: .floating)
        card.configure(title: "Rider Survey", subtitle: nil)

        var takeCount = 0
        var dismissCount = 0
        card.onTakeSurvey = { takeCount += 1 }
        card.onDismiss = { dismissCount += 1 }

        let buttons = findButtons(in: card)
        #require(buttons.count == 2, "Expected exactly two buttons")

        // Find buttons by their titles to avoid relying on order
        let takeSurveyButton = buttons.first { $0.titleLabel?.text == Strings.takeSurvey }
        let dismissButton = buttons.first { $0.titleLabel?.text == Strings.notNow }

        #require(takeSurveyButton != nil, "Take Survey button not found")
        #require(dismissButton != nil, "Dismiss button not found")

        takeSurveyButton!.sendActions(for: .touchUpInside)
        #expect(takeCount == 1)
        #expect(dismissCount == 0)

        dismissButton!.sendActions(for: .touchUpInside)
        #expect(takeCount == 1)
        #expect(dismissCount == 1)
    }
}