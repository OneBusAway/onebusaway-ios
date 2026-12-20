//
//  ExternalSurveyButtonTitleTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
@testable import OBAKit
@testable import OBAKitCore

/// The external survey button's title follows the question's `button_label`,
/// on both the stop-page card and the full survey screen.
@Suite(.serialized)
@MainActor
struct ExternalSurveyButtonTitleTests {

    @Test(arguments: [
        (ExternalSurveyButtonLabel.openSurvey, "Open Survey"),
        (.learnMore, "Learn More"),
        (.shareFeedback, "Share Feedback"),
        (.signUp, "Sign Up")
    ])
    func `Each label has an English title`(label: ExternalSurveyButtonLabel, title: String) {
        #expect(label.localizedTitle == title)
    }

    /// The stop card's state for an external survey hero with `buttonLabel`.
    private func makeCard(buttonLabel: String?) -> SurveyCardState {
        let hero = SurveysTestHelpers.makeSurveyQuestion(
            position: 1,
            type: .externalSurvey,
            url: "https://example.com/survey",
            buttonLabel: buttonLabel
        )
        return SurveyCardState(survey: SurveysTestHelpers.makeSurvey(questions: [hero]))
    }

    @Test func `Stop card uses the question's button label`() {
        #expect(makeCard(buttonLabel: "learn_more").kind == .external(buttonTitle: "Learn More"))
    }

    @Test func `Stop card shows Open Survey without a button label`() {
        #expect(makeCard(buttonLabel: nil).kind == .external(buttonTitle: "Open Survey"))
    }

    @Test func `Stop card shows Open Survey for an unknown button label`() {
        #expect(makeCard(buttonLabel: "book_a_ride").kind == .external(buttonTitle: "Open Survey"))
    }
}
