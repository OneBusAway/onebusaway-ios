//
//  SurveyViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Covers the submit affordance driven by `isSubmitting` (#1169 item 3):
/// "Submitting…" while in flight, idle title otherwise. The disabling itself is
/// `SurveyView`'s `.disabled(viewModel.isSubmitting)`. Close is enabled when idle;
/// while a submit is in flight, it and swipe-to-dismiss are blocked (#2349).
@Suite(.serialized)
@MainActor
final class SurveyViewControllerTests: OBATestCase {

    private var surveyService: SurveyService!
    private var dataStore: UserDefaultsStore!

    override init() async throws {
        try await super.init()
        dataStore = UserDefaultsStore(userDefaults: userDefaults)
        surveyService = SurveyService(apiService: nil, userDataStore: dataStore)
    }

    private func makeLoadedController() -> SurveyViewController {
        let survey = SurveysTestHelpers.makeSurvey(
            questions: [SurveysTestHelpers.makeSurveyQuestion(id: 1, type: .text)]
        )
        let controller = SurveyViewController(
            viewModel: SurveyViewModel(survey: survey, surveyService: surveyService)
        )
        controller.loadViewIfNeeded()
        return controller
    }

    // Titles use the English `value:` fallbacks from SurveyView — OBALoc is
    // defined in both OBAKit and OBAKitCore, so calling it from a dual-import test
    // target is ambiguous under `@testable`.
    private let submitTitle = "Submit Survey"
    private let submittingTitle = "Submitting…"

    @Test func `Controller is titled after the survey with Cancel enabled`() {
        let controller = makeLoadedController()

        #expect(controller.title == controller.rootView.viewModel.survey.name)
        #expect(controller.navigationItem.leftBarButtonItem?.isEnabled == true)
    }

    @Test func `Submit title reads Submitting while a submit is in flight`() {
        #expect(SurveyView.submitTitle(isSubmitting: false) == submitTitle)
        #expect(SurveyView.submitTitle(isSubmitting: true) == submittingTitle)
    }

    /// #2349: a swipe down must not abandon a submit in flight any more than Close
    /// can. Every presenter wraps the form in a navigation controller, so that is
    /// what UIKit asks. The hero POST is held at a gate so the in-flight state can
    /// be read.
    @Test(.timeLimit(.minutes(1)))
    func `A submit in flight blocks swipe-to-dismiss and the Close button`() async throws {
        let loader = MockDataLoader(testName: name)
        loader.mock(data: Fixtures.loadData(file: "survey_submission_response.json")) { _ in true }
        let gate = GatedDataLoader(loader)
        let config = APIServiceConfiguration(
            baseURL: URL(string: "https://api.pugetsound.onebusaway.org/")!,
            apiKey: "org.onebusaway.iphone.test",
            uuid: "test-uuid",
            appVersion: "2018.12.31",
            regionIdentifier: 1,
            surveyBaseURL: URL(string: "https://onebusaway.co")!
        )
        let liveService = SurveyService(apiService: RESTAPIService(config, dataLoader: gate), userDataStore: dataStore)

        let hero = SurveysTestHelpers.makeSurveyQuestion(id: 1, position: 1, type: .text)
        let viewModel = SurveyViewModel(survey: SurveysTestHelpers.makeSurvey(questions: [hero]), surveyService: liveService)
        viewModel.updateAnswer(for: hero, answer: "yes")
        let controller = SurveyViewController(viewModel: viewModel)
        let navigation = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()
        #expect(!navigation.isModalInPresentation)

        let submit = Task { await viewModel.submit() }
        await gate.waitForRequest()

        #expect(controller.isModalInPresentation)
        #expect(navigation.isModalInPresentation)
        #expect(controller.navigationItem.leftBarButtonItem?.isEnabled == false)

        gate.releaseRequest()
        await submit.value

        #expect(!controller.isModalInPresentation)
        #expect(!navigation.isModalInPresentation)
        #expect(controller.navigationItem.leftBarButtonItem?.isEnabled == true)
    }
}
