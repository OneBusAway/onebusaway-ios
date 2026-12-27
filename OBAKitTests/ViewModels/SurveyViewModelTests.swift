//
//  SurveyViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import Combine
import CoreLocation
import Observation
import os
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_try

/// Tests for `SurveyViewModel`. Covers answer state (`updateAnswer`,
/// `toggleCheckbox`, and what the form's rows read back), validation, `cancel()`
/// reschedule, the submission-result publisher contract, and `isSubmitting`.
///
/// `SurveyService` is `final`, so most tests use a real
/// `SurveyService(apiService: nil)`: any path that reaches the network fails
/// with `.submissionFailed`, which shows validation *passed*. The submit tests
/// use `buildLiveSurveyService`, whose mock answers the hero and follow-up calls.
@Suite(.serialized)
final class SurveyViewModelTests: OBATestCase {

    private var surveyService: SurveyService!
    private var dataStore: UserDefaultsStore!
    private var cancellables: Set<AnyCancellable>!

    override init() async throws {
        try await super.init()

        dataStore = UserDefaultsStore(userDefaults: userDefaults)
        surveyService = SurveyService(apiService: nil, userDataStore: dataStore)
        cancellables = []
    }

    // MARK: - Fixtures

    private static func makeQuestion(
        id: Int,
        position: Int = 1,
        required: Bool = true,
        type: QuestionType = .text,
        options: [String]? = nil,
        url: String? = nil
    ) -> SurveyQuestion {
        SurveyQuestion(
            id: id,
            position: position,
            required: required,
            content: QuestionContent(labelText: "q\(id)", type: type, options: options, url: url)
        )
    }

    private static func makeSurvey(questions: [SurveyQuestion]) -> Survey {
        Survey(
            id: 42,
            name: "Test Survey",
            createdAt: Date(),
            updatedAt: Date(),
            showOnMap: false,
            showOnStops: true,
            startDate: nil,
            endDate: nil,
            visibleStopsList: nil,
            visibleRoutesList: nil,
            allowsMultipleResponses: false,
            alwaysVisible: false,
            study: Study(id: 1, name: "Study", description: "desc"),
            questions: questions
        )
    }

    @MainActor
    private func makeViewModel(
        questions: [SurveyQuestion],
        heroResponseID: String? = nil,
        stop: Stop? = nil,
        stopID: String? = nil,
        stopLocation: CLLocationCoordinate2D? = nil
    ) -> SurveyViewModel {
        SurveyViewModel(
            survey: Self.makeSurvey(questions: questions),
            surveyService: surveyService,
            stop: stop,
            stopID: stopID,
            stopLocation: stopLocation,
            heroResponseID: heroResponseID
        )
    }

    // MARK: - Initial State

    /// A fresh VM exposes the survey it was constructed with, retains `heroResponseID`,
    /// and shows every question when no hero has been submitted.
    @Test @MainActor
    func `Init preserves survey and hero response ID`() {
        let q1 = Self.makeQuestion(id: 1, position: 1)
        let q2 = Self.makeQuestion(id: 2, position: 2)
        let vm = makeViewModel(questions: [q1, q2], heroResponseID: "hero-42")

        #expect(vm.survey.id == 42)
        #expect(vm.survey.name == "Test Survey")
        #expect(vm.heroResponseID == "hero-42")
        #expect(vm.questionsToShow.map(\.id) == [2])
    }

    // MARK: - questionsToShow

    /// Without a hero response, every question is shown. With one preset, the hero is skipped.
    @Test @MainActor
    func `Questions to show respects hero response ID`() {
        let hero = Self.makeQuestion(id: 1, position: 1)
        let follow = Self.makeQuestion(id: 2, position: 2)

        let vmFresh = makeViewModel(questions: [hero, follow])
        #expect(vmFresh.questionsToShow.map(\.id) == [1, 2])

        let vmRetry = makeViewModel(questions: [hero, follow], heroResponseID: "abc")
        #expect(vmRetry.questionsToShow.map(\.id) == [2])
    }

    // MARK: - updateAnswer

    /// Submitting answers for distinct questions accumulates them; validation passes when all
    /// required questions are covered.
    @Test @MainActor
    func `Update answer accumulates answers across questions`() async {
        let q1 = Self.makeQuestion(id: 1, position: 1, type: .text)
        let q2 = Self.makeQuestion(id: 2, position: 2, type: .text)
        let vm = makeViewModel(questions: [q1, q2])

        vm.updateAnswer(for: q1, answer: "one")
        vm.updateAnswer(for: q2, answer: "two")

        // Validation should pass — both required questions answered. Network attempt throws.
        let result = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(result), "expected validation to pass; got \(result)")
    }

    /// A second answer for the same question replaces the first.
    @Test @MainActor
    func `Update answer replaces prior answer for same question`() async {
        let q = Self.makeQuestion(id: 7, type: .text)
        let vm = makeViewModel(questions: [q])

        vm.updateAnswer(for: q, answer: "first")
        vm.updateAnswer(for: q, answer: "second")

        // Validation passes (only required question is answered), so submit reaches the network.
        let result = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(result), "expected validation to pass; got \(result)")
    }

    // MARK: - toggleCheckbox

    /// Toggling on accumulates selections; toggling off removes them. The resulting answer
    /// is JSON-encoded by `SurveyService.formatCheckboxAnswer`.
    @Test @MainActor
    func `Toggle checkbox accumulates and removes`() async {
        let q = Self.makeQuestion(id: 9, type: .checkbox, options: ["a", "b", "c"])
        let vm = makeViewModel(questions: [q])

        vm.toggleCheckbox(option: "a", selected: true, for: q)
        vm.toggleCheckbox(option: "b", selected: true, for: q)
        vm.toggleCheckbox(option: "a", selected: false, for: q)

        // Validation should pass — selection still stored after deselecting "a".
        let result = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(result), "expected validation to pass; got \(result)")
    }

    @Test @MainActor
    func `Clearing every required checkbox option blocks submission until a new pick`() async {
        let q = Self.makeQuestion(id: 9, type: .checkbox, options: ["a", "b"])
        let vm = makeViewModel(questions: [q])

        vm.toggleCheckbox(option: "a", selected: true, for: q)
        vm.toggleCheckbox(option: "a", selected: false, for: q)

        #expect(vm.storedAnswer(for: q) == nil)
        let result = await firstSubmissionResult(vm: vm)
        guard case .failure(.validationFailed) = result else {
            Issue.record("Expected validation to fail for a cleared required checkbox; got \(result)")
            return
        }

        vm.toggleCheckbox(option: "b", selected: true, for: q)
        let retry = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(retry), "expected validation to pass after choosing an option; got \(retry)")
    }

    @Test @MainActor
    func `Clearing every optional checkbox option still sends an empty selection`() async {
        let q = Self.makeQuestion(id: 9, required: false, type: .checkbox, options: ["a", "b"])
        let vm = makeViewModel(questions: [q])

        vm.toggleCheckbox(option: "a", selected: true, for: q)
        vm.toggleCheckbox(option: "a", selected: false, for: q)

        #expect(vm.storedAnswer(for: q) == "[]")
        let result = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(result), "expected validation to pass for optional checkbox; got \(result)")
    }

    /// Toggling a checkbox on a question that was never touched succeeds — the
    /// `default: []` subscript handles a missing entry without crashing.
    @Test @MainActor
    func `Toggle checkbox does not crash on first toggle`() {
        let q = Self.makeQuestion(id: 9, type: .checkbox, options: ["x"])
        let vm = makeViewModel(questions: [q])

        // Toggling off without any prior on works (no precondition on existence).
        vm.toggleCheckbox(option: "x", selected: false, for: q)
        // No assertions — purely a "doesn't crash" check.
        _ = vm
    }

    /// Checkbox answers must encode in declared-option order so logically identical
    /// selections produce a stable JSON payload (#1169).
    @Test @MainActor
    func `Toggle checkbox encodes selections in declared option order`() throws {
        let q = Self.makeQuestion(id: 9, type: .checkbox, options: ["a", "b", "c"])
        let vm = makeViewModel(questions: [q])

        // Select out of order — unsorted, the JSON order follows Set iteration and
        // is not stable across runs / platforms.
        vm.toggleCheckbox(option: "c", selected: true, for: q)
        vm.toggleCheckbox(option: "a", selected: true, for: q)
        vm.toggleCheckbox(option: "b", selected: true, for: q)

        let expected = try SurveyService.formatCheckboxAnswer(["a", "b", "c"])
        #expect(vm.storedAnswer(for: q) == expected)
    }

    /// Options declared out of alphabetical order keep their declared order, which is
    /// how the stop page's `SurveyCard` encodes the same question.
    @Test @MainActor
    func `Toggle checkbox follows declared order, not alphabetical`() throws {
        let q = Self.makeQuestion(id: 9, type: .checkbox, options: ["c", "a", "b"])
        let vm = makeViewModel(questions: [q])

        vm.toggleCheckbox(option: "a", selected: true, for: q)
        vm.toggleCheckbox(option: "b", selected: true, for: q)
        vm.toggleCheckbox(option: "c", selected: true, for: q)

        let expected = try SurveyService.formatCheckboxAnswer(["c", "a", "b"])
        #expect(vm.storedAnswer(for: q) == expected)
    }

    // MARK: - submit validation

    /// `submit()` with no responses on a survey with required questions emits `.validationFailed`.
    @Test @MainActor
    func `Submit validation failed when required answers missing`() async {
        let q = Self.makeQuestion(id: 1, required: true, type: .text)
        let vm = makeViewModel(questions: [q])

        let result = await firstSubmissionResult(vm: vm)
        switch result {
        case .failure(.validationFailed): break
        default: Issue.record("Expected .validationFailed; got \(result)")
        }
    }

    /// Non-required follow-up questions can be left unanswered without blocking submission,
    /// as long as the hero question has an answer.
    @Test @MainActor
    func `Submit non required questions do not block validation`() async {
        let hero = Self.makeQuestion(id: 1, position: 1, required: true, type: .text)
        let optional = Self.makeQuestion(id: 2, position: 2, required: false, type: .text)
        let vm = makeViewModel(questions: [hero, optional])

        // Answer only the hero — the optional follow-up is left blank.
        vm.updateAnswer(for: hero, answer: "answered")

        let result = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(result), "expected validation to pass; got \(result)")
    }

    /// A survey whose hero question can't be answered (e.g. label-only) cannot be
    /// submitted on the fresh path — the hero-answer lookup fails. Because the
    /// hero question exists (a label *is* a question at position 1) but has no
    /// captured answer, the VM surfaces `.malformedSurveyData`.
    @Test @MainActor
    func `Submit label only survey emits malformed survey data`() async {
        let label = Self.makeQuestion(id: 1, position: 1, required: false, type: .label)
        let vm = makeViewModel(questions: [label])

        let result = await firstSubmissionResult(vm: vm)
        switch result {
        case .failure(.malformedSurveyData): break
        default: Issue.record("Expected .malformedSurveyData for label-only survey; got \(result)")
        }
    }

    /// On the retry path (`heroResponseID` preset), only the remaining questions are validated.
    @Test @MainActor
    func `Submit retry path validates remaining only`() async {
        let hero = Self.makeQuestion(id: 1, position: 1, required: true)
        let follow = Self.makeQuestion(id: 2, position: 2, required: false)
        let vm = makeViewModel(questions: [hero, follow], heroResponseID: "hero-id")

        // No answers — but the only remaining question (id=2) is optional. Validation passes.
        let result = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(result), "expected validation to pass; got \(result)")
    }

    /// Validation failure does NOT mark the survey completed or set a reminder.
    @Test @MainActor
    func `Submit validation failure does not mark survey completed`() async {
        let q = Self.makeQuestion(id: 1, required: true, type: .text)
        let vm = makeViewModel(questions: [q])

        _ = await firstSubmissionResult(vm: vm)

        // Reminder date remains nil (cancel was never called and submit didn't reach completion).
        #expect(self.dataStore.nextSurveyReminderDate == nil)
        // Survey is not in the completed set.
        #expect(!self.dataStore.isSurveyCompleted(surveyId: vm.survey.id, userIdentifier: self.dataStore.surveyUserIdentifier))
    }

    /// Network failure does NOT mark the survey completed either — only a successful
    /// `submit()` should flip that bit.
    @Test @MainActor
    func `Submit network failure does not mark survey completed`() async {
        let q = Self.makeQuestion(id: 1, required: true, type: .text)
        let vm = makeViewModel(questions: [q])
        vm.updateAnswer(for: q, answer: "yes")

        let result = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(result))

        #expect(!self.dataStore.isSurveyCompleted(surveyId: vm.survey.id, userIdentifier: self.dataStore.surveyUserIdentifier))
    }

    /// On the fresh path, if the survey has no hero question at all, submission
    /// surfaces `.malformedSurveyData` (an invariant violation, not user error).
    @Test @MainActor
    func `Submit fresh path emits malformed survey data when no hero question`() async {
        // No question has position == 1, so `survey.heroQuestion` is nil.
        let q = Self.makeQuestion(id: 1, position: 2, required: false, type: .text)
        let vm = makeViewModel(questions: [q])

        // No required questions, so initial validation passes, but then the
        // hero lookup fails and the VM falls through to .malformedSurveyData.
        let result = await firstSubmissionResult(vm: vm)
        switch result {
        case .failure(.malformedSurveyData): break
        default: Issue.record("Expected .malformedSurveyData when hero is missing; got \(result)")
        }
    }

    // MARK: - Blank answers

    @Test @MainActor
    func `A cleared or whitespace text answer counts as unanswered`() async {
        let question = SurveysTestHelpers.makeSurveyQuestion(id: 1, required: true, type: .text)
        let vm = SurveyViewModel(survey: SurveysTestHelpers.makeSurvey(questions: [question]), surveyService: surveyService)

        vm.updateAnswer(for: question, answer: "Typed then deleted")
        vm.updateAnswer(for: question, answer: "")
        #expect(vm.storedAnswer(for: question) == nil)

        vm.updateAnswer(for: question, answer: "  \n ")
        #expect(vm.storedAnswer(for: question) == nil)
    }

    // MARK: - Form state

    /// The form's rows read their state from the view model, so it keeps each text
    /// question's typed text, blank or not, and which boxes are checked.
    @Test @MainActor
    func `Typed text is kept per question even when blank, and checked boxes are reported`() {
        let textQuestion = Self.makeQuestion(id: 1, position: 1, type: .text)
        let otherText = Self.makeQuestion(id: 3, position: 3, type: .text)
        let boxes = Self.makeQuestion(id: 2, position: 2, type: .checkbox, options: ["A", "B"])
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [textQuestion, boxes, otherText]), surveyService: surveyService)
        #expect(vm.text(for: textQuestion).isEmpty)
        #expect(!vm.isChecked("A", for: boxes))

        vm.updateAnswer(for: textQuestion, answer: "  ")
        #expect(vm.text(for: textQuestion) == "  ")
        #expect(vm.storedAnswer(for: textQuestion) == nil)

        vm.updateAnswer(for: textQuestion, answer: "Yes")
        #expect(vm.text(for: textQuestion) == "Yes")
        #expect(vm.storedAnswer(for: textQuestion) == "Yes")
        #expect(vm.text(for: otherText).isEmpty)

        vm.toggleCheckbox(option: "B", selected: true, for: boxes)
        #expect(vm.isChecked("B", for: boxes))
        #expect(!vm.isChecked("A", for: boxes))

        vm.toggleCheckbox(option: "B", selected: false, for: boxes)
        #expect(!vm.isChecked("B", for: boxes))
    }

    /// The rows keep no state of their own, so they redraw only if answer
    /// changes reach observers.
    @Test @MainActor
    func `Answer changes reach observers of the form state`() {
        let textQuestion = Self.makeQuestion(id: 1, position: 1, type: .text)
        let boxes = Self.makeQuestion(id: 2, position: 2, type: .checkbox, options: ["A", "B"])
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [textQuestion, boxes]), surveyService: surveyService)

        func changes(after change: () -> Void, reading read: @escaping () -> Void) -> Int {
            let count = OSAllocatedUnfairLock(initialState: 0)
            withObservationTracking(read) {
                count.withLock { $0 += 1 }
            }
            change()
            return count.withLock { $0 }
        }

        #expect(changes(after: { vm.updateAnswer(for: textQuestion, answer: "Yes") }, reading: { _ = vm.text(for: textQuestion) }) == 1)
        #expect(changes(after: { vm.toggleCheckbox(option: "A", selected: true, for: boxes) }, reading: { _ = vm.isChecked("A", for: boxes) }) == 1)
    }

    // MARK: - submissionResult publisher

    /// `submissionResult` emits one event per `submit()` invocation. Two submits → two events.
    @Test @MainActor
    func `Submission result emits on every submit`() async {
        let q = Self.makeQuestion(id: 1, required: true, type: .text)
        let vm = makeViewModel(questions: [q])

        var received: [Result<Void, SurveyViewModel.SubmissionError>] = []
        vm.submissionResult.sink { received.append($0) }.store(in: &cancellables)

        await vm.submit() // validationFailed
        await vm.submit() // validationFailed again

        #expect(received.count == 2)
        for r in received {
            if case .failure(.validationFailed) = r { continue }
            Issue.record("Expected all results to be .validationFailed; got \(r)")
        }
    }

    // MARK: - cancel

    /// `cancel()` calls `markSurveyForLater` and sets the reminder date.
    @Test @MainActor
    func `Cancel marks for later and sets reminder`() {
        let q = Self.makeQuestion(id: 1)
        let vm = makeViewModel(questions: [q])

        #expect(self.dataStore.nextSurveyReminderDate == nil)

        vm.cancel()

        // markSurveyForLater + setNextReminderDate ran.
        #expect(self.dataStore.nextSurveyReminderDate != nil)
        // NOT marked completed.
        let userID = dataStore.surveyUserIdentifier
        #expect(!self.dataStore.isSurveyCompleted(surveyId: vm.survey.id, userIdentifier: userID))
    }

    /// The reminder date set by `cancel()` is roughly 3 days in the future (matches
    /// `SurveyService.setNextReminderDate()`'s contract).
    @Test @MainActor
    func `Cancel reminders date is about three days out`() {
        let vm = makeViewModel(questions: [Self.makeQuestion(id: 1)])

        let before = Date()
        vm.cancel()
        let after = Date()

        guard let reminder = dataStore.nextSurveyReminderDate else {
            Issue.record("nextSurveyReminderDate not set")
            return
        }

        let lowerBound = before.addingTimeInterval(3 * 86400 - 60)
        let upperBound = after.addingTimeInterval(3 * 86400 + 60)
        #expect(reminder >= lowerBound)
        #expect(reminder <= upperBound)
    }

    // MARK: - Helpers

    /// Awaits the first emission from `submissionResult` while `vm.submit()` runs.
    @MainActor
    private func firstSubmissionResult(vm: SurveyViewModel) async -> Result<Void, SurveyViewModel.SubmissionError> {
        await withCheckedContinuation { continuation in
            var fired = false
            vm.submissionResult
                .sink { result in
                    guard !fired else { return }
                    fired = true
                    continuation.resume(returning: result)
                }
                .store(in: &cancellables)

            Task { await vm.submit() }
        }
    }

    private func isNetworkFailure(_ result: Result<Void, SurveyViewModel.SubmissionError>) -> Bool {
        if case .failure(.submissionFailed) = result { return true }
        return false
    }

    // MARK: - External Survey Validation

    /// A required `.externalSurvey` question is answered out-of-app (via the
    /// "Open Survey" button) so it can never be satisfied in-form. Validation
    /// must skip required external-survey questions, otherwise `submit()`
    /// could never proceed for a hero-external-survey configuration.
    @Test @MainActor
    func `Validation required external survey question is excluded`() async {
        let hero = Self.makeQuestion(id: 1, position: 1, required: true, type: .text)
        let external = Self.makeQuestion(id: 2, position: 2, required: true, type: .externalSurvey)
        let vm = makeViewModel(questions: [hero, external])

        // Answer only the hero — the required external question is left
        // unanswered, which would normally block validation but should be
        // excluded by type.
        vm.updateAnswer(for: hero, answer: "yes")

        let result = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(result), "expected validation to pass with required external survey question unanswered; got \(result)")
    }

    /// Excluding external-survey questions must not bypass *other* unanswered
    /// required questions — validation should still fail if a required text
    /// question is missing.
    @Test @MainActor
    func `Validation external survey exclusion does not bypass other required`() async {
        let hero = Self.makeQuestion(id: 1, position: 1, required: true, type: .text)
        let followUp = Self.makeQuestion(id: 2, position: 2, required: true, type: .text)
        let external = Self.makeQuestion(id: 3, position: 3, required: true, type: .externalSurvey)
        let vm = makeViewModel(questions: [hero, followUp, external])

        // Hero answered; required follow-up text NOT answered; external skipped.
        vm.updateAnswer(for: hero, answer: "yes")

        let result = await firstSubmissionResult(vm: vm)
        switch result {
        case .failure(.validationFailed): break
        default: Issue.record("Expected .validationFailed when a non-external required is unanswered; got \(result)")
        }
    }

    // MARK: - launchExternalSurvey

    /// When the survey has no openable URL, the launcher's failure path runs:
    /// `onFailure` fires, `onSuccess` does not, and the survey is NOT marked
    /// completed. Exercises the integration with the real `ExternalSurveyLauncher`
    /// owned by the VM.
    @Test @MainActor
    func `Launch external survey no URL calls failure and does not mark completed`() {
        // No `url:` on the question → `externalSurveyURL(for:stop:)` returns nil.
        let external = Self.makeQuestion(id: 1, position: 1, required: true, type: .externalSurvey)
        let vm = makeViewModel(questions: [external])

        var successCount = 0
        var failureCount = 0
        vm.launchExternalSurvey(
            onSuccess: { successCount += 1 },
            onFailure: { failureCount += 1 }
        )

        #expect(failureCount == 1)
        #expect(successCount == 0)
        #expect(!self.dataStore.isSurveyCompleted(surveyId: vm.survey.id, userIdentifier: self.dataStore.surveyUserIdentifier))
    }

    // MARK: - Two-Stage Submit (happy path, retry, re-entrancy)

    /// Counter wrapper passed into MockDataLoader matcher closures so the test
    /// can verify how many times each leg of the two-stage submit fired.
    ///
    /// `MockDataLoader` calls matchers on the request thread (off the main
    /// actor). The two legs run strictly sequentially today (POST → PUT) so
    /// there's no concurrent write in practice; `nonisolated(unsafe)` keeps
    /// Swift 6 from complaining while accurately marking the field as
    /// unsynchronized — if a future test exercises legitimate concurrent
    /// submits this needs a real atomic.
    private final class HitCounter: @unchecked Sendable {
        nonisolated(unsafe) var posts = 0   // hero submit (POST /api/v1/survey_responses/)
        nonisolated(unsafe) var puts  = 0   // additional questions (PUT /api/v1/survey_responses/{id})
        nonisolated(unsafe) var lastPutBody: Data?
    }

    /// Builds a real `SurveyService` whose `apiService` returns the canned
    /// submission response for every call. The provided counter is incremented
    /// per call so the test can verify which legs fired. `wrapLoader` can put
    /// another loader, such as a `GatedDataLoader`, in front of the mock.
    @MainActor
    private func buildLiveSurveyService(counter: HitCounter, wrapLoader: (MockDataLoader) -> URLDataLoader = { $0 }) -> SurveyService {
        let mockLoader = MockDataLoader(testName: name)
        let data = try! Data(contentsOf: Bundle(for: SurveyViewModelTests.self)
            .url(forResource: "survey_submission_response", withExtension: "json")!)

        // POST hero: exact-path match (no trailing response id).
        mockLoader.mock(data: data) { request in
            guard request.httpMethod == "POST" else { return false }
            guard let path = request.url?.path else { return false }
            // Hero submits hit `/api/v1/survey_responses/` (or without trailing slash).
            let endsAtRoot = path.hasSuffix("/api/v1/survey_responses/") || path.hasSuffix("/api/v1/survey_responses")
            if endsAtRoot { counter.posts += 1; return true }
            return false
        }
        // PUT additional questions: path contains a response id segment.
        mockLoader.mock(data: data) { request in
            guard request.httpMethod == "PUT" else { return false }
            guard request.url?.path.contains("/api/v1/survey_responses/") ?? false else { return false }
            counter.puts += 1
            counter.lastPutBody = request.httpBody ?? request.httpBodyStream.flatMap { stream in
                stream.open()
                defer { stream.close() }
                var buffer = Data()
                let bufSize = 1024
                let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
                defer { bytes.deallocate() }
                while stream.hasBytesAvailable {
                    let read = stream.read(bytes, maxLength: bufSize)
                    if read <= 0 { break }
                    buffer.append(bytes, count: read)
                }
                return buffer
            }
            return true
        }

        let config = APIServiceConfiguration(
            baseURL: URL(string: "https://api.pugetsound.onebusaway.org/")!,
            apiKey: "org.onebusaway.iphone.test",
            uuid: "test-uuid",
            appVersion: "2018.12.31",
            regionIdentifier: 1,
            surveyBaseURL: URL(string: "https://onebusaway.co")!
        )
        let apiService = RESTAPIService(config, dataLoader: wrapLoader(mockLoader))
        return SurveyService(apiService: apiService, userDataStore: dataStore)
    }

    /// Fresh path with hero only: one POST, zero PUTs, success, survey marked completed,
    /// and `heroResponseID` populated from the canned submission ID.
    @Test @MainActor
    func `Submit fresh path hero only succeeds and marks completed`() async {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)
        let hero = Self.makeQuestion(id: 1, position: 1, type: .text)
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero]), surveyService: liveService)
        vm.updateAnswer(for: hero, answer: "yes")

        let result = await firstSubmissionResult(vm: vm)

        guard case .success = result else {
            Issue.record("Expected .success; got \(result)"); return
        }
        #expect(counter.posts == 1)
        #expect(counter.puts == 0)
        #expect(vm.heroResponseID == "808d3a515daa39f4c15a")
        let userID = dataStore.surveyUserIdentifier
        #expect(self.dataStore.isSurveyCompleted(surveyId: vm.survey.id, userIdentifier: userID))
    }

    /// Fresh path with hero + follow-up: hero POST first, then a single PUT for the
    /// remaining responses. Both legs fire; survey is marked completed.
    @Test @MainActor
    func `Submit fresh path hero plus followup runs both legs`() async {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)
        let hero = Self.makeQuestion(id: 1, position: 1, type: .text)
        let follow = Self.makeQuestion(id: 2, position: 2, type: .text)
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, follow]), surveyService: liveService)
        vm.updateAnswer(for: hero, answer: "yes")
        vm.updateAnswer(for: follow, answer: "additional")

        let result = await firstSubmissionResult(vm: vm)

        guard case .success = result else {
            Issue.record("Expected .success; got \(result)"); return
        }
        #expect(counter.posts == 1)
        #expect(counter.puts == 1)
        #expect(vm.heroResponseID == "808d3a515daa39f4c15a")
        let userID = dataStore.surveyUserIdentifier
        #expect(self.dataStore.isSurveyCompleted(surveyId: vm.survey.id, userIdentifier: userID))
    }

    /// Retry path (`heroResponseID` preset): the hero POST is skipped entirely;
    /// only the PUT fires; survey is marked completed.
    @Test @MainActor
    func `Submit retry path skips hero submit`() async {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)
        let hero = Self.makeQuestion(id: 1, position: 1, type: .text)
        let follow = Self.makeQuestion(id: 2, position: 2, type: .text)
        let vm = SurveyViewModel(
            survey: Self.makeSurvey(questions: [hero, follow]),
            surveyService: liveService,
            heroResponseID: "preset-hero"
        )
        vm.updateAnswer(for: follow, answer: "answered")

        let result = await firstSubmissionResult(vm: vm)

        guard case .success = result else {
            Issue.record("Expected .success; got \(result)"); return
        }
        #expect(counter.posts == 0)
        #expect(counter.puts == 1)
        // heroResponseID is unchanged — we didn't re-submit the hero.
        #expect(vm.heroResponseID == "preset-hero")
    }

    /// Fresh path with hero only and no follow-up: the `remainingResponses.isEmpty`
    /// branch is taken, so zero PUTs fire and submission still succeeds.
    @Test @MainActor
    func `Submit fresh path remaining responses empty skips additional leg`() async {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)
        let hero = Self.makeQuestion(id: 1, position: 1, required: false, type: .text)
        let label = Self.makeQuestion(id: 2, position: 2, required: false, type: .label)
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, label]), surveyService: liveService)
        vm.updateAnswer(for: hero, answer: "yes")
        // The label is not answerable, so `responses` only contains the hero — the
        // `remainingResponses.isEmpty` branch fires.

        let result = await firstSubmissionResult(vm: vm)

        guard case .success = result else {
            Issue.record("Expected .success; got \(result)"); return
        }
        #expect(counter.posts == 1)
        #expect(counter.puts == 0)
    }

    /// Retry path after a partial network failure: the fresh submit succeeded the hero POST
    /// (so `heroResponseID` is set and the hero answer is still in `responses`) but the
    /// additional-questions PUT failed. When the user retries, the PUT body must not
    /// include the hero answer — otherwise the hero is duplicated server-side.
    @Test @MainActor
    func `Submit retry path filters hero from additional responses`() async throws {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)
        let hero = Self.makeQuestion(id: 1, position: 1, type: .text)
        let follow = Self.makeQuestion(id: 2, position: 2, type: .text)
        let vm = SurveyViewModel(
            survey: Self.makeSurvey(questions: [hero, follow]),
            surveyService: liveService,
            heroResponseID: "preset-hero"
        )
        // Simulate the residue of a failed fresh submit: both answers still in `responses`.
        vm.updateAnswer(for: hero, answer: "yes")
        vm.updateAnswer(for: follow, answer: "answered")

        let result = await firstSubmissionResult(vm: vm)

        guard case .success = result else {
            Issue.record("Expected .success; got \(result)"); return
        }
        #expect(counter.posts == 0)
        #expect(counter.puts == 1)

        // PUT body is `{"responses": "<stringified JSON array>"}`. Decode both layers.
        let body = try #require(counter.lastPutBody)
        let outer = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let inner = try #require(outer["responses"] as? String)
        let innerData = try #require(inner.data(using: .utf8))
        let responses = try #require(try JSONSerialization.jsonObject(with: innerData) as? [[String: Any]])
        let questionIDs = responses.compactMap { $0["question_id"] as? Int }
        #expect(!questionIDs.contains(hero.id))
        #expect(questionIDs == [follow.id])
    }

    /// Fresh path with hero + follow-up: the PUT for additional questions must
    /// exclude the hero answer — wire-level parity with the retry-path filter
    /// test (#1169).
    @Test @MainActor
    func `Submit fresh path filters hero from additional responses`() async throws {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)
        let hero = Self.makeQuestion(id: 1, position: 1, type: .text)
        let follow = Self.makeQuestion(id: 2, position: 2, type: .text)
        let vm = SurveyViewModel(
            survey: Self.makeSurvey(questions: [hero, follow]),
            surveyService: liveService
        )
        vm.updateAnswer(for: hero, answer: "yes")
        vm.updateAnswer(for: follow, answer: "additional")

        let result = await firstSubmissionResult(vm: vm)

        guard case .success = result else {
            Issue.record("Expected .success; got \(result)"); return
        }
        #expect(counter.posts == 1)
        #expect(counter.puts == 1)

        let body = try #require(counter.lastPutBody)
        let outer = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let inner = try #require(outer["responses"] as? String)
        let innerData = try #require(inner.data(using: .utf8))
        let responses = try #require(try JSONSerialization.jsonObject(with: innerData) as? [[String: Any]])
        let questionIDs = responses.compactMap { $0["question_id"] as? Int }
        #expect(!questionIDs.contains(hero.id))
        #expect(questionIDs == [follow.id])
    }

    /// `isSubmitting` is false before a submit, true while it's in flight, and
    /// false once it succeeds. The hero POST is held at a gate so the in-flight
    /// state can be read.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Is submitting holds while a submit is in flight`() async throws {
        let counter = HitCounter()
        var heroGate: GatedDataLoader?
        let liveService = buildLiveSurveyService(counter: counter) { loader in
            let gate = GatedDataLoader(loader, gating: { $0.httpMethod == "POST" })
            heroGate = gate
            return gate
        }
        let gate = try #require(heroGate)
        defer { gate.releaseRequest() }
        let hero = Self.makeQuestion(id: 1, position: 1, type: .text)
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero]), surveyService: liveService)
        vm.updateAnswer(for: hero, answer: "yes")
        #expect(!vm.isSubmitting)

        let submit = Task { await vm.submit() }
        await gate.waitForRequest()
        #expect(vm.isSubmitting)

        gate.releaseRequest()
        await submit.value

        #expect(!vm.isSubmitting)
        #expect(counter.posts == 1)
    }

    /// Concurrent `submit()` calls: the in-flight guard prevents the second from
    /// firing a second hero POST.
    @Test @MainActor
    func `Submit in flight guard blocks concurrent submit`() async {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)
        let hero = Self.makeQuestion(id: 1, position: 1, type: .text)
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero]), surveyService: liveService)
        vm.updateAnswer(for: hero, answer: "yes")

        // Kick off two submits concurrently.
        async let a: Void = vm.submit()
        async let b: Void = vm.submit()
        _ = await (a, b)

        // Only one of the two reached the network leg.
        #expect(counter.posts == 1)
    }

    // MARK: - Partial Retry & Mid-Submission Lock

    @Test @MainActor
    func `Retry after partial submit locks hero question and retries additional answers cleanly`() async throws {
        let counter = HitCounter()
        let shouldFailPut = OSAllocatedUnfairLock(initialState: true)
        let cannedData = try Data(contentsOf: Bundle(for: SurveyViewModelTests.self)
            .url(forResource: "survey_submission_response", withExtension: "json")!)

        let mockLoader = MockDataLoader(testName: name)
        mockLoader.mock(data: cannedData) { request in
            guard request.httpMethod == "POST",
                  let path = request.url?.path,
                  path.hasSuffix("/api/v1/survey_responses/") || path.hasSuffix("/api/v1/survey_responses")
            else { return false }
            counter.posts += 1
            return true
        }
        mockLoader.mock(data: Data(), statusCode: 500) { request in
            guard request.httpMethod == "PUT",
                  request.url?.path.contains("/api/v1/survey_responses/") ?? false,
                  shouldFailPut.withLock({ $0 })
            else { return false }
            counter.puts += 1
            return true
        }
        mockLoader.mock(data: cannedData) { request in
            guard request.httpMethod == "PUT",
                  request.url?.path.contains("/api/v1/survey_responses/") ?? false,
                  shouldFailPut.withLock({ !$0 })
            else { return false }
            counter.puts += 1
            counter.lastPutBody = request.httpBody ?? request.httpBodyStream.flatMap { stream in
                stream.open()
                defer { stream.close() }
                var buffer = Data()
                let bufSize = 1024
                let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
                defer { bytes.deallocate() }
                while stream.hasBytesAvailable {
                    let read = stream.read(bytes, maxLength: bufSize)
                    if read <= 0 { break }
                    buffer.append(bytes, count: read)
                }
                return buffer
            }
            return true
        }

        let config = APIServiceConfiguration(
            baseURL: URL(string: "https://api.pugetsound.onebusaway.org/")!,
            apiKey: "org.onebusaway.iphone.test",
            uuid: "test-uuid",
            appVersion: "2018.12.31",
            regionIdentifier: 1,
            surveyBaseURL: URL(string: "https://onebusaway.co")!
        )
        let service = SurveyService(apiService: RESTAPIService(config, dataLoader: mockLoader), userDataStore: dataStore)

        let hero = Self.makeQuestion(id: 1, position: 1, required: true, type: .text)
        let follow = Self.makeQuestion(id: 2, position: 2, required: true, type: .text)
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, follow]), surveyService: service)
        vm.updateAnswer(for: hero, answer: "A")
        vm.updateAnswer(for: follow, answer: "B")

        let firstResult = await firstSubmissionResult(vm: vm)
        #expect(self.isNetworkFailure(firstResult))
        #expect(vm.heroResponseID == "808d3a515daa39f4c15a")
        #expect(vm.isQuestionLocked(hero))
        #expect(!vm.isQuestionLocked(follow))

        // Attempt to edit the already-submitted hero answer and update follow-up for retry.
        vm.updateAnswer(for: hero, answer: "C")
        vm.updateAnswer(for: follow, answer: "B-updated")
        #expect(vm.text(for: hero) == "A")
        #expect(vm.storedAnswer(for: hero) == "A")

        shouldFailPut.withLock { $0 = false }
        let retryResult = await firstSubmissionResult(vm: vm)
        guard case .success = retryResult else {
            Issue.record("Expected retry .success; got \(retryResult)")
            return
        }

        #expect(counter.posts == 1)
        #expect(counter.puts == 2)
        let body = try #require(counter.lastPutBody)
        let outer = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let inner = try #require(outer["responses"] as? String)
        let responses = try #require(try JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [[String: Any]])
        #expect(responses.count == 1)
        #expect(responses.first?["question_id"] as? Int == follow.id)
        #expect(responses.first?["answer"] as? String == "B-updated")
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Edits while submit is in flight are blocked and cannot bypass required follow-up answers`() async throws {
        let counter = HitCounter()
        var heroGate: GatedDataLoader?
        let liveService = buildLiveSurveyService(counter: counter) { loader in
            let gate = GatedDataLoader(loader, gating: { $0.httpMethod == "POST" })
            heroGate = gate
            return gate
        }
        let gate = try #require(heroGate)
        defer { gate.releaseRequest() }

        let hero = Self.makeQuestion(id: 1, position: 1, required: true, type: .text)
        let followText = Self.makeQuestion(id: 2, position: 2, required: true, type: .text)
        let followBox = Self.makeQuestion(id: 3, position: 3, required: true, type: .checkbox, options: ["Bus", "Rail"])
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, followText, followBox]), surveyService: liveService)
        vm.updateAnswer(for: hero, answer: "yes")
        vm.updateAnswer(for: followText, answer: "needed")
        vm.toggleCheckbox(option: "Bus", selected: true, for: followBox)

        let submit = Task { await vm.submit() }
        await gate.waitForRequest()
        #expect(vm.isSubmitting)
        #expect(vm.isQuestionLocked(hero))
        #expect(vm.isQuestionLocked(followText))
        #expect(vm.isQuestionLocked(followBox))

        // Attempt to clear required text and toggle checkbox during in-flight hero POST.
        vm.updateAnswer(for: followText, answer: "")
        vm.toggleCheckbox(option: "Bus", selected: false, for: followBox)
        #expect(vm.text(for: followText) == "needed")
        #expect(vm.isChecked("Bus", for: followBox))

        gate.releaseRequest()
        await submit.value

        #expect(counter.posts == 1)
        #expect(counter.puts == 1)
        let body = try #require(counter.lastPutBody)
        let outer = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let inner = try #require(outer["responses"] as? String)
        let responses = try #require(try JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [[String: Any]])
        let questionIDs = Set(responses.compactMap { $0["question_id"] as? Int })
        #expect(questionIDs == [followText.id, followBox.id])
    }

    // MARK: - Optional Opening Text Hero Question

    private func decodeSubmittedResponses(from body: Data) throws -> [[String: Any]] {
        let outer = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let inner = try #require(outer["responses"] as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [[String: Any]])
    }

    private func submitOptionalTextHero(
        initialHeroInput: String?
    ) async throws -> (
        result: Result<Void, SurveyViewModel.SubmissionError>,
        counter: HitCounter,
        postBody: Data,
        putBody: Data,
        heroID: Int,
        followID: Int
    ) {
        let counter = HitCounter()
        var recorder: PostBodyRecorder?
        let liveService = buildLiveSurveyService(counter: counter) { loader in
            let wrapped = PostBodyRecorder(loader)
            recorder = wrapped
            return wrapped
        }
        let bodyRecorder = try #require(recorder)

        let hero = Self.makeQuestion(id: 1, position: 1, required: false, type: .text)
        let follow = Self.makeQuestion(id: 2, position: 2, required: true, type: .radio, options: ["Yes", "No"])
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, follow]), surveyService: liveService)
        if let initialHeroInput {
            vm.updateAnswer(for: hero, answer: initialHeroInput)
        }
        vm.updateAnswer(for: follow, answer: "Yes")

        let result = await firstSubmissionResult(vm: vm)
        let postBody = try #require(bodyRecorder.postBodies.first)
        let putBody = try #require(counter.lastPutBody)
        return (result, counter, postBody, putBody, hero.id, follow.id)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Submit optional opening text hero left blank sends empty answer and succeeds`() async throws {
        let outcome = try await submitOptionalTextHero(initialHeroInput: nil)
        guard case .success = outcome.result else {
            Issue.record("Expected .success for optional text hero + answered follow-up; got \(outcome.result)")
            return
        }

        #expect(outcome.counter.posts == 1)
        #expect(outcome.counter.puts == 1)

        let postResponses = try decodeSubmittedResponses(from: outcome.postBody)
        #expect(postResponses.count == 1)
        #expect(postResponses.first?["question_id"] as? Int == outcome.heroID)
        #expect(postResponses.first?["answer"] as? String == "")

        let putResponses = try decodeSubmittedResponses(from: outcome.putBody)
        #expect(putResponses.count == 1)
        #expect(putResponses.first?["question_id"] as? Int == outcome.followID)
        #expect(putResponses.first?["answer"] as? String == "Yes")
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Submit optional opening text hero with whitespace sends empty answer`() async throws {
        let outcome = try await submitOptionalTextHero(initialHeroInput: "  \n  ")
        guard case .success = outcome.result else {
            Issue.record("Expected .success for whitespace optional text hero; got \(outcome.result)")
            return
        }

        let postResponses = try decodeSubmittedResponses(from: outcome.postBody)
        #expect(postResponses.first?["question_id"] as? Int == outcome.heroID)
        #expect(postResponses.first?["answer"] as? String == "")
    }

    @Test @MainActor
    func `Submit required opening text hero left blank still fails validation`() async {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)
        let hero = Self.makeQuestion(id: 1, position: 1, required: true, type: .text)
        let follow = Self.makeQuestion(id: 2, position: 2, required: true, type: .radio, options: ["Yes", "No"])
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, follow]), surveyService: liveService)
        vm.updateAnswer(for: follow, answer: "Yes")

        let result = await firstSubmissionResult(vm: vm)
        switch result {
        case .failure(.validationFailed): break
        default: Issue.record("Expected .validationFailed for blank required hero; got \(result)")
        }
        #expect(counter.posts == 0)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Required informational label question does not block valid survey submission`() async throws {
        let counter = HitCounter()
        var recorder: PostBodyRecorder?
        let liveService = buildLiveSurveyService(counter: counter) { loader in
            let wrapped = PostBodyRecorder(loader)
            recorder = wrapped
            return wrapped
        }
        let bodyRecorder = try #require(recorder)

        let hero = Self.makeQuestion(id: 1, position: 1, required: true, type: .text)
        let label = Self.makeQuestion(id: 2, position: 2, required: true, type: .label)
        let radio = Self.makeQuestion(id: 3, position: 3, required: true, type: .radio, options: ["Yes", "No"])

        let twoQuestionVM = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, label]), surveyService: liveService)
        twoQuestionVM.updateAnswer(for: hero, answer: "Great service")
        let twoResult = await firstSubmissionResult(vm: twoQuestionVM)
        guard case .success = twoResult else {
            Issue.record("Expected .success when only remaining question is a required label; got \(twoResult)")
            return
        }
        #expect(counter.posts == 1)
        #expect(counter.puts == 0)

        let threeQuestionVM = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, label, radio]), surveyService: liveService)
        threeQuestionVM.updateAnswer(for: hero, answer: "Great service")
        let missingRadio = await firstSubmissionResult(vm: threeQuestionVM)
        switch missingRadio {
        case .failure(.validationFailed): break
        default: Issue.record("Expected .validationFailed when required radio is missing; got \(missingRadio)")
        }
        #expect(counter.posts == 1)

        threeQuestionVM.updateAnswer(for: radio, answer: "Yes")
        let validResult = await firstSubmissionResult(vm: threeQuestionVM)
        guard case .success = validResult else {
            Issue.record("Expected .success once interactive required questions are answered; got \(validResult)")
            return
        }
        #expect(counter.posts == 2)
        #expect(counter.puts == 1)

        let latestPostResponses = try decodeSubmittedResponses(from: try #require(bodyRecorder.postBodies.last))
        #expect(latestPostResponses.map { $0["question_id"] as? Int } == [hero.id])

        let putResponses = try decodeSubmittedResponses(from: try #require(counter.lastPutBody))
        #expect(putResponses.map { $0["question_id"] as? Int } == [radio.id])
        #expect(putResponses.first?["answer"] as? String == "Yes")
    }

    // MARK: - Optional Opening Checkbox Hero Question

    @Test @MainActor
    func reviewUntouchedOptionalCheckboxHero() async throws {
        let counter = HitCounter()
        var recorder: PostBodyRecorder?
        let liveService = buildLiveSurveyService(counter: counter) { loader in
            let wrapped = PostBodyRecorder(loader)
            recorder = wrapped
            return wrapped
        }
        let bodyRecorder = try #require(recorder)

        let hero = Self.makeQuestion(id: 1, position: 1, required: false, type: .checkbox, options: ["Bus", "Rail"])
        let follow = Self.makeQuestion(id: 2, position: 2, required: true, type: .radio, options: ["Yes", "No"])
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, follow]), surveyService: liveService)

        vm.updateAnswer(for: follow, answer: "Yes")
        let result = await firstSubmissionResult(vm: vm)
        guard case .success = result else {
            Issue.record("Expected .success for untouched optional checkbox hero; got \(result)")
            return
        }

        #expect(counter.posts == 1)
        #expect(counter.puts == 1)

        let postResponses = try decodeSubmittedResponses(from: try #require(bodyRecorder.postBodies.last))
        #expect(postResponses.map { $0["question_id"] as? Int } == [hero.id])
        #expect(postResponses.first?["answer"] as? String == (try SurveyService.formatCheckboxAnswer([])))

        let putResponses = try decodeSubmittedResponses(from: try #require(counter.lastPutBody))
        #expect(putResponses.map { $0["question_id"] as? Int } == [follow.id])
        #expect(putResponses.first?["answer"] as? String == "Yes")
    }

    @Test @MainActor
    func `Submit single-question optional checkbox hero left untouched sends empty selections`() async throws {
        let counter = HitCounter()
        var recorder: PostBodyRecorder?
        let liveService = buildLiveSurveyService(counter: counter) { loader in
            let wrapped = PostBodyRecorder(loader)
            recorder = wrapped
            return wrapped
        }
        let bodyRecorder = try #require(recorder)

        let hero = Self.makeQuestion(id: 1, position: 1, required: false, type: .checkbox, options: ["Bus", "Rail"])
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero]), surveyService: liveService)

        let result = await firstSubmissionResult(vm: vm)
        guard case .success = result else {
            Issue.record("Expected .success for single untouched optional checkbox question; got \(result)")
            return
        }

        #expect(counter.posts == 1)
        #expect(counter.puts == 0)

        let postResponses = try decodeSubmittedResponses(from: try #require(bodyRecorder.postBodies.last))
        #expect(postResponses.map { $0["question_id"] as? Int } == [hero.id])
        #expect(postResponses.first?["answer"] as? String == (try SurveyService.formatCheckboxAnswer([])))
    }

    @Test @MainActor
    func `Submit required opening checkbox hero left untouched fails validation`() async throws {
        let counter = HitCounter()
        let liveService = buildLiveSurveyService(counter: counter)

        let hero = Self.makeQuestion(id: 1, position: 1, required: true, type: .checkbox, options: ["Bus", "Rail"])
        let follow = Self.makeQuestion(id: 2, position: 2, required: true, type: .radio, options: ["Yes", "No"])
        let vm = SurveyViewModel(survey: Self.makeSurvey(questions: [hero, follow]), surveyService: liveService)

        vm.updateAnswer(for: follow, answer: "Yes")
        let result = await firstSubmissionResult(vm: vm)
        guard case .failure(.validationFailed) = result else {
            Issue.record("Expected .failure(.validationFailed) when required checkbox hero is untouched; got \(result)")
            return
        }

        #expect(counter.posts == 0)
        #expect(counter.puts == 0)
    }
}

private nonisolated final class PostBodyRecorder: NSObject, URLDataLoader, @unchecked Sendable {
    private let wrapped: URLDataLoader
    private let storage = OSAllocatedUnfairLock<[Data]>(initialState: [])

    var postBodies: [Data] {
        storage.withLock { $0 }
    }

    init(_ wrapped: URLDataLoader) {
        self.wrapped = wrapped
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if request.httpMethod == "POST", let body = request.httpBody ?? Self.readStream(request.httpBodyStream) {
            storage.withLock { $0.append(body) }
        }
        return try await wrapped.data(for: request)
    }

    private static func readStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
