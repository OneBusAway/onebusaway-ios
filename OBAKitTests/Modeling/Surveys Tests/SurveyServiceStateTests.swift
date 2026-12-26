//
//  SurveyServiceStateTests.swift
//  OBAKitTests
//
//  Created by Mohamed Sliem on 13/12/2025.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
final class SurveyServiceStateTests: OBATestCase {

    nonisolated(unsafe) private var surveyService: SurveyService!
    nonisolated(unsafe) private var testUserDefaults: UserDefaults!
    nonisolated(unsafe) private var testUserDataStore: UserDefaultsStore!

    override init() async throws {
        try await super.init()

        testUserDefaults = buildUserDefaults(suiteName: "\(userDefaultsSuiteName).state")
        testUserDefaults.removePersistentDomain(forName: "\(userDefaultsSuiteName).state")
        testUserDataStore = UserDefaultsStore(userDefaults: testUserDefaults)
        surveyService = SurveyService(apiService: nil, userDataStore: testUserDataStore)
    }

    isolated deinit {
        testUserDefaults.removePersistentDomain(forName: "\(userDefaultsSuiteName).state")
    }

    // MARK: - shouldShowSurvey

    @Test func `Should show survey returns false when feature disabled`() {
        testUserDataStore.isSurveyEnabled = false
        // Even with correct launch count, disabled means no survey
        setAppLaunchCount(3)

        let result = surveyService.shouldShowSurvey()
        #expect(!result)
    }

    @Test func `Should show survey returns false when app launch is zero`() {
        testUserDataStore.isSurveyEnabled = true
        setAppLaunchCount(0)

        let result = surveyService.shouldShowSurvey()
        #expect(!result)
    }

    @Test func `Should show survey returns false when launch count not multiple of three`() {
        testUserDataStore.isSurveyEnabled = true
        setAppLaunchCount(4)

        let result = surveyService.shouldShowSurvey()
        #expect(!result)
    }

    @Test func `Should show survey returns true when launch count is multiple of three`() {
        testUserDataStore.isSurveyEnabled = true
        setAppLaunchCount(6)

        let result = surveyService.shouldShowSurvey()
        #expect(result)
    }

    @Test func `Should show survey returns false when next reminder date is in future`() {
        testUserDataStore.isSurveyEnabled = true
        setAppLaunchCount(6)
        testUserDataStore.nextSurveyReminderDate = Date().addingTimeInterval(3600)

        let result = surveyService.shouldShowSurvey()
        #expect(!result)
    }

    @Test func `Should show survey returns true when next reminder date is in past`() {
        testUserDataStore.isSurveyEnabled = true
        setAppLaunchCount(6)
        testUserDataStore.nextSurveyReminderDate = Date().addingTimeInterval(-300)

        let result = surveyService.shouldShowSurvey()
        #expect(result)
    }

    @Test func `Should show survey returns true when reminder date is nil`() {
        testUserDataStore.isSurveyEnabled = true
        setAppLaunchCount(6)
        testUserDataStore.nextSurveyReminderDate = nil

        let result = surveyService.shouldShowSurvey()
        #expect(result)
    }

    // MARK: - Issue 9: alwaysShowSurveysOnStops should not bypass isSurveyEnabled

    @Test func `Should show survey returns false when disabled even if always show is on`() {
        testUserDataStore.isSurveyEnabled = false
        testUserDataStore.alwaysShowSurveysOnStops = true
        setAppLaunchCount(3)

        let result = surveyService.shouldShowSurvey()
        #expect(!result)
    }

    @Test func `Should show survey returns true when enabled and always show is on`() {
        testUserDataStore.isSurveyEnabled = true
        testUserDataStore.alwaysShowSurveysOnStops = true
        // Launch count 1 — NOT a multiple of 3, but alwaysShow should bypass that
        setAppLaunchCount(1)

        let result = surveyService.shouldShowSurvey()
        #expect(result)
    }

    // MARK: - setNextReminderDate

    @Test func `Set next reminder date sets date three days ahead`() {
        let now = Date()

        surveyService.setNextReminderDate()

        let storedDate = testUserDataStore.nextSurveyReminderDate
        #expect(storedDate != nil)

        let diff = Calendar.current.dateComponents([.day], from: now, to: storedDate!).day
        #expect(diff == 3)
    }

    @Test func `Set next reminder date overwrites existing date`() {
        testUserDataStore.nextSurveyReminderDate = Date().addingTimeInterval(-50)

        surveyService.setNextReminderDate()

        let newDate = testUserDataStore.nextSurveyReminderDate
        #expect(newDate != nil)
        // `newDate` is Date?; Swift won't compare Date? to Date. `map` keeps
        // Nimble's beGreaterThan semantics, where a nil actual is a failure.
        #expect(newDate.map { $0 > Date() } == true)
    }

    // MARK: - markSurveyCompleted

    @Test func `Mark survey completed tracks survey`() {
        let survey = makeSurvey(id: 7)
        surveyService.markSurveyCompleted(survey)

        let userID = testUserDataStore.surveyUserIdentifier
        #expect(self.testUserDataStore.isSurveyCompleted(surveyId: 7, userIdentifier: userID))
    }

    // MARK: - markSurveyForLater

    @Test func `Mark survey for later tracks survey`() {
        let survey = makeSurvey(id: 9)
        surveyService.markSurveyForLater(survey)

        let userID = testUserDataStore.surveyUserIdentifier
        // Immediately after marking, shouldShowSurveyLater returns false (0 launches since marking)
        #expect(!self.testUserDataStore.shouldShowSurveyLater(surveyId: 9, userIdentifier: userID))
    }

    // MARK: - Combined Behavior

    @Test func `Should show survey minimum valid case`() {
        testUserDataStore.isSurveyEnabled = true
        setAppLaunchCount(3)

        #expect(self.surveyService.shouldShowSurvey())
    }

    @Test func `Should show survey when launch is third but feature disabled returns false`() {
        testUserDataStore.isSurveyEnabled = false
        setAppLaunchCount(3)

        #expect(!self.surveyService.shouldShowSurvey())
    }

    // MARK: - formatCheckboxAnswer

    @Test func `Format checkbox answer normal case`() throws {
        let result = try SurveyService.formatCheckboxAnswer(["Option A", "Option B"])
        #expect(result == "[\"Option A\",\"Option B\"]")
    }

    @Test func `Format checkbox answer empty array`() throws {
        let result = try SurveyService.formatCheckboxAnswer([])
        #expect(result == "[]")
    }

    @Test func `Format checkbox answer single item`() throws {
        let result = try SurveyService.formatCheckboxAnswer(["Only"])
        #expect(result == "[\"Only\"]")
    }

    // MARK: - createQuestionResponse

    @Test func `Create question response returns correct fields`() {
        let question = SurveyQuestion(
            id: 42,
            position: 1,
            required: true,
            content: QuestionContent(labelText: "How are you?", type: .text)
        )

        let response = SurveyService.createQuestionResponse(question: question, answer: "Great")

        #expect(response.questionId == 42)
        #expect(response.questionType == "text")
        #expect(response.questionLabel == "How are you?")
        #expect(response.answer == "Great")
    }

    @Test func `Create question response radio type`() {
        let question = SurveyQuestion(
            id: 10,
            position: 2,
            required: false,
            content: QuestionContent(labelText: "Pick one", type: .radio, options: ["A", "B"])
        )

        let response = SurveyService.createQuestionResponse(question: question, answer: "A")

        #expect(response.questionType == "radio")
        #expect(response.questionLabel == "Pick one")
    }

    // MARK: - Submit methods with nil apiService

    @Test func `Submit hero question nil api service throws`() async {
        let survey = makeSurvey(id: 1, questions: makeQuestions())
        let response = SurveyService.createQuestionResponse(
            question: survey.questions[0],
            answer: "test"
        )

        // `_ =`: `surveyService` is @MainActor, so its return value is
        // main-actor-isolated and can't be handed back as the macro's `sending`
        // result. The test only cares about the thrown error.
        let thrown = await #expect(throws: APIError.self) {
            _ = try await self.surveyService.submitHeroQuestion(
                survey: survey,
                heroQuestionResponse: response
            )
        }
        guard case .surveyServiceNotConfigured = thrown else {
            Issue.record("Expected APIError.surveyServiceNotConfigured but got \(String(describing: thrown))")
            return
        }
    }

    @Test func `Submit additional questions nil api service throws`() async {
        let thrown = await #expect(throws: APIError.self) {
            _ = try await self.surveyService.submitAdditionalQuestions(
                responseID: "some-id",
                additionalResponses: []
            )
        }
        guard case .surveyServiceNotConfigured = thrown else {
            Issue.record("Expected APIError.surveyServiceNotConfigured but got \(String(describing: thrown))")
            return
        }
    }

    // MARK: - visibleSurveys re-filter on state changes

    @Test func `Mark survey completed updates visible surveys`() async {
        let service = await buildServiceWithLoadedSurveys()
        let initialVisible = service.visibleSurveys.count

        #expect(initialVisible > 0)

        // Marking a survey completed should trigger re-filter of visibleSurveys
        let survey = service.allSurveys.first!
        service.markSurveyCompleted(survey)

        // visibleSurveys should be refreshed (count stays same since isActive doesn't depend on completion)
        #expect(service.visibleSurveys.count == initialVisible)
    }

    @Test func `Mark survey for later updates visible surveys`() async {
        let service = await buildServiceWithLoadedSurveys()
        let initialVisible = service.visibleSurveys.count

        #expect(initialVisible > 0)

        let survey = service.allSurveys.first!
        service.markSurveyForLater(survey)

        // visibleSurveys should be refreshed
        #expect(service.visibleSurveys.count == initialVisible)
    }

    // MARK: - Helpers

    private func setAppLaunchCount(_ count: Int) {
        for _ in 0..<count {
            testUserDataStore.incrementAppLaunchCount()
        }
    }

    private func makeSurvey(id: Int, questions: [SurveyQuestion] = []) -> Survey {
        Survey(
            id: id,
            name: "Survey \(id)",
            createdAt: Date(),
            updatedAt: Date(),
            showOnMap: true,
            showOnStops: true,
            startDate: nil,
            endDate: nil,
            visibleStopsList: nil,
            visibleRoutesList: nil,
            allowsMultipleResponses: false,
            alwaysVisible: false,
            study: Study(id: 1, name: "Study", description: nil),
            questions: questions
        )
    }

    private func makeQuestions(count: Int = 3) -> [SurveyQuestion] {
        (0..<count).map { index in
            SurveyQuestion(
                id: index + 1,
                position: index,
                required: false,
                content: QuestionContent(labelText: "Question \(index + 1)", type: .text)
            )
        }
    }

    @Test func `Survey IDs are independent across sidecars`() async throws {
        let first = await buildServiceWithLoadedSurveys(at: try #require(URL(string: "https://survey.example/primary")))
        let second = await buildServiceWithLoadedSurveys(at: try #require(URL(string: "https://survey.example/alternate")))
        let firstSurvey = try #require(first.findSurveyForMap())
        #expect(second.findSurveyForMap()?.id == firstSurvey.id)

        first.markSurveyForLater(firstSurvey)
        #expect(first.findSurveyForMap()?.id == 2)
        #expect(second.findSurveyForMap()?.id == firstSurvey.id)

        first.markSurveyCompleted(firstSurvey)
        let reopened = await buildServiceWithLoadedSurveys(at: try #require(URL(string: "https://survey.example/primary/")))
        #expect(reopened.findSurveyForMap()?.id == 2)
        #expect(second.findSurveyForMap()?.id == firstSurvey.id)
    }

    @Test func `A production sidecar respects a legacy survey completion`() async throws {
        let userID = testUserDataStore.surveyUserIdentifier
        testUserDataStore.markSurveyCompleted(surveyId: 1, userIdentifier: userID)
        let url = try #require(URL(string: "https://sidecar.onebusaway.org"))

        let service = await buildServiceWithLoadedSurveys(at: url)
        #expect(service.findSurveyForMap()?.id == 2)
    }

    @Test func `A production sidecar respects a legacy deferral until a scoped write`() async throws {
        let userID = testUserDataStore.surveyUserIdentifier
        testUserDataStore.markSurveyForLater(surveyId: 1, userIdentifier: userID)
        let url = try #require(URL(string: "https://sidecar.onebusaway.org"))
        let service = await buildServiceWithLoadedSurveys(at: url)
        #expect(service.findSurveyForMap()?.id == 2)

        let deferred = try #require(service.allSurveys.first)
        service.markSurveyCompleted(deferred)
        setAppLaunchCount(3)

        #expect(testUserDataStore.isSurveyMarkedForLater(surveyId: 1, userIdentifier: userID))
        #expect(!testUserDataStore.isSurveyCompleted(surveyId: 1, userIdentifier: userID))
        #expect(testUserDataStore.isSurveyCompleted(surveyId: 1, userIdentifier: service.surveyStateUserIdentifier))
        #expect(service.findSurveyForMap()?.id == 2)
    }

    private func buildServiceWithLoadedSurveys(at sidecarURL: URL? = nil) async -> SurveyService {
        let surveys = [
            makeSurvey(id: 1, questions: makeQuestions()),
            makeSurvey(id: 2, questions: makeQuestions()),
        ]

        let mockLoader = MockDataLoader(testName: name)
        let studyResponse = StudyResponse(
            surveys: surveys,
            region: SurveyRegion(id: 1, name: "Test")
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try! encoder.encode(studyResponse)  // swiftlint:disable:this force_try

        let userID = testUserDataStore.surveyUserIdentifier
        mockLoader.mock(data: data) { request in
            guard let url = request.url, url.path.hasSuffix("/api/v1/regions/1/surveys.json") else { return false }
            let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return queryItems.contains(URLQueryItem(name: "user_id", value: userID))
        }

        let config = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: pugetSoundRegionIdentifier,
            surveyBaseURL: sidecarURL ?? surveyBaseURL
        )
        let apiService = RESTAPIService(config, dataLoader: mockLoader)
        let service = SurveyService(apiService: apiService, userDataStore: testUserDataStore)
        await service.fetchSurveys()
        return service
    }
}
