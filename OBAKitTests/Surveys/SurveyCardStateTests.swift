//
//  SurveyCardStateTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// The stop page survey card's rules: what it asks for each kind of hero
/// question, and the answer Next sends.
@Suite(.serialized)
final class SurveyCardStateTests: OBATestCase {

    private static let prompt = "How was your trip?"

    /// A card for a survey whose hero question (position 1) is of `type`.
    private func card(_ type: QuestionType, required: Bool = true, options: [String]? = nil) -> SurveyCardState {
        let hero = SurveysTestHelpers.makeSurveyQuestion(
            position: 1,
            required: required,
            type: type,
            labelText: Self.prompt,
            options: options
        )
        return SurveyCardState(survey: SurveysTestHelpers.makeSurvey(questions: [hero]))
    }

    // MARK: - Kinds

    @Test func `Each kind of hero question gets its own answer area`() {
        #expect(card(.radio, options: ["Good", "Bad"]).kind == .choices(options: ["Good", "Bad"], allowsMultiple: false, isRequired: true))
        #expect(card(.checkbox, options: ["Good", "Bad"]).kind == .choices(options: ["Good", "Bad"], allowsMultiple: true, isRequired: true))
        #expect(card(.checkbox, required: false, options: ["Good", "Bad"]).kind == .choices(options: ["Good", "Bad"], allowsMultiple: true, isRequired: false))
        #expect(card(.text, required: true).kind == .text(isRequired: true))
        #expect(card(.text, required: false).kind == .text(isRequired: false))
        #expect(card(.label).kind == .label)
        #expect(card(.externalSurvey).kind == .external(buttonTitle: "Open Survey"))
        #expect(card(.radio, options: ["Good", "Bad"]).prompt == Self.prompt)
    }

    /// Only the question at position 1 is a hero.
    @Test func `A survey with no hero question shows the default prompt`() {
        let later = SurveysTestHelpers.makeSurveyQuestion(position: 2, type: .radio, labelText: Self.prompt, options: ["Good"])
        let state = SurveyCardState(survey: SurveysTestHelpers.makeSurvey(questions: [later]))

        #expect(state.kind == .noHero)
        #expect(state.prompt == "Take survey to help improve transit")
    }

    // MARK: - Radio

    @Test func `A radio question answers with the option picked last`() {
        var state = card(.radio, options: ["Good", "Fine", "Bad"])
        #expect(!state.isNextEnabled)
        #expect(state.pendingAnswer == nil)

        state.choose(2)
        #expect(state.pendingAnswer == "Bad")

        state.choose(0)
        #expect(state.isSelected(0))
        #expect(!state.isSelected(2))
        #expect(state.pendingAnswer == "Good")

        // Picking the same option again keeps it.
        state.choose(0)
        #expect(state.pendingAnswer == "Good")
    }

    /// A radio answer is an option's title, so there is no answer meaning
    /// none, even when the question is optional.
    @Test func `An optional radio question still needs a pick`() {
        var state = card(.radio, required: false, options: ["Good", "Bad"])
        #expect(!state.isNextEnabled)

        state.choose(1)
        #expect(state.pendingAnswer == "Bad")
    }

    @Test func `A tap outside the options changes nothing`() {
        var state = card(.radio, options: ["Good", "Bad"])

        state.choose(2)
        state.choose(-1)

        #expect(state.pendingAnswer == nil)
    }

    // MARK: - Checkbox

    /// Radio questions always showed every option. A checkbox question
    /// showed only its first three, with nothing to say there were more.
    @Test func `A checkbox question shows every option, and the last can be ticked`() throws {
        let options = ["a", "b", "c", "d", "e", "f"]
        var state = card(.checkbox, options: options)

        #expect(state.kind == .choices(options: options, allowsMultiple: true, isRequired: true))

        state.choose(5)
        #expect(state.pendingAnswer == (try SurveyService.formatCheckboxAnswer(["f"])))
    }

    @Test func `A checkbox answer lists the options in the survey's order, whatever the tap order`() throws {
        var state = card(.checkbox, options: ["c", "a", "b"])

        let twoTicked = try SurveyService.formatCheckboxAnswer(["c", "b"])
        let allTicked = try SurveyService.formatCheckboxAnswer(["c", "a", "b"])

        state.choose(2)
        state.choose(0)
        #expect(state.pendingAnswer == twoTicked)

        state.choose(1)
        #expect(state.pendingAnswer == allTicked)
    }

    @Test func `Unticking every checkbox turns Next off again`() {
        var state = card(.checkbox, options: ["a", "b"])

        state.choose(1)
        #expect(state.isNextEnabled)

        state.choose(1)
        #expect(!state.isSelected(1))
        #expect(!state.isNextEnabled)
    }

    /// An optional text question can go on with no answer, so an optional
    /// checkbox question can go on with none ticked. Its answer is the empty
    /// list the full survey screen stores for a checkbox question cleared
    /// again, so the server still sees one encoding.
    @Test func `An optional checkbox question can go on with none ticked`() throws {
        let hero = SurveysTestHelpers.makeSurveyQuestion(id: 7, position: 1, required: false, type: .checkbox, options: ["Shelter", "Lighting"])
        let survey = SurveysTestHelpers.makeSurvey(questions: [hero])
        let surveyService = SurveyService(apiService: nil, userDataStore: UserDefaultsStore(userDefaults: userDefaults))
        let fullSurvey = SurveyViewModel(survey: survey, surveyService: surveyService, stop: nil, stopID: nil, stopLocation: nil, heroResponseID: nil)
        fullSurvey.toggleCheckbox(option: "Lighting", selected: true, for: hero)
        fullSurvey.toggleCheckbox(option: "Lighting", selected: false, for: hero)

        var state = SurveyCardState(survey: survey)
        #expect(state.isNextEnabled)
        #expect(state.pendingAnswer == (try SurveyService.formatCheckboxAnswer([])))
        #expect(state.pendingAnswer == fullSurvey.storedAnswer(for: hero))

        state.choose(1)
        #expect(state.pendingAnswer == (try SurveyService.formatCheckboxAnswer(["Lighting"])))
    }

    /// The card and the full survey screen send the same JSON for the same
    /// choices, so the server sees one encoding (#1169).
    @Test func `A checkbox answer matches the full survey screen's encoding`() {
        let options = ["Shelter", "Lighting", "Seating"]
        let hero = SurveysTestHelpers.makeSurveyQuestion(id: 7, position: 1, required: true, type: .checkbox, options: options)
        let survey = SurveysTestHelpers.makeSurvey(questions: [hero])
        let surveyService = SurveyService(apiService: nil, userDataStore: UserDefaultsStore(userDefaults: userDefaults))
        let fullSurvey = SurveyViewModel(survey: survey, surveyService: surveyService, stop: nil, stopID: nil, stopLocation: nil, heroResponseID: nil)

        var state = SurveyCardState(survey: survey)
        state.choose(2)
        state.choose(0)
        fullSurvey.toggleCheckbox(option: "Seating", selected: true, for: hero)
        fullSurvey.toggleCheckbox(option: "Shelter", selected: true, for: hero)

        #expect(state.pendingAnswer != nil)
        #expect(state.pendingAnswer == fullSurvey.storedAnswer(for: hero))
    }

    // MARK: - Text

    @Test func `Blank text doesn't answer a required text question`() {
        var state = card(.text, required: true)
        #expect(!state.isNextEnabled)

        state.text = "  \n "
        #expect(state.pendingAnswer == nil)

        state.text = " Buses were late "
        #expect(state.pendingAnswer == " Buses were late ")
    }

    @Test func `An optional text question can go on with no answer`() {
        var state = card(.text, required: false)
        #expect(state.pendingAnswer == "")

        state.text = "   "
        #expect(state.pendingAnswer == "")

        state.text = "Buses were late"
        #expect(state.pendingAnswer == "Buses were late")
    }

    // MARK: - No answer to give

    /// A label asks nothing, so Next sends an empty answer straight away.
    @Test func `A label question can go on straight away`() {
        let state = card(.label)

        #expect(state.isNextEnabled)
        #expect(state.pendingAnswer == "")
    }

    /// An external survey has its own button and no Next.
    @Test func `An external survey has no answer to send`() {
        let state = card(.externalSurvey)

        #expect(!state.isNextEnabled)
        #expect(state.pendingAnswer == nil)
    }

    /// Only Dismiss works on a survey without a hero question.
    @Test func `A survey with no hero question never enables Next`() {
        let later = SurveysTestHelpers.makeSurveyQuestion(position: 2, type: .radio, options: ["Good"])
        var state = SurveyCardState(survey: SurveysTestHelpers.makeSurvey(questions: [later]))

        state.choose(0)
        state.text = "Good"

        #expect(!state.isNextEnabled)
        #expect(state.pendingAnswer == nil)
    }
}
