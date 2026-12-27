//
//  SurveyViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import CoreLocation
import Foundation
import Observation
import OBAKitCore

/// Shared ViewModel for `SurveyViewController`.
///
/// Owns survey answer state, validation, and the two-stage submission flow
/// (hero question first, additional questions second). The VC keeps only
/// alert presentation; `SurveyView` lays out the form and shows the answers
/// held here.
@MainActor
@Observable
final class SurveyViewModel {

    enum SubmissionError: Error {
        /// User-recoverable: a required answer is missing.
        case validationFailed
        /// Programmer/data error: the survey itself has no answerable hero
        /// question on the fresh path. Distinct from `.validationFailed` so
        /// the VC can route to a "survey unavailable" alert + log line rather
        /// than blaming the user.
        case malformedSurveyData
        /// Anything thrown during the hero/additional submit (encoding,
        /// `APIError.surveyServiceNotConfigured`, decoding, network, …).
        /// Named `submissionFailed` rather than `network` because not every
        /// underlying failure is a transport issue.
        case submissionFailed(Error)
    }

    // MARK: - Public Inputs (SurveyView reads for layout)

    let survey: Survey

    /// The set of questions the form should render. When a hero response is already
    /// submitted (retry path), the hero question is skipped.
    var questionsToShow: [SurveyQuestion] {
        heroResponseID != nil ? survey.remainingQuestions : survey.questions
    }

    // MARK: - Outputs

    /// Emits the outcome of each `submit()` call.
    var submissionResult: AnyPublisher<Result<Void, SubmissionError>, Never> {
        submissionResultSubject.eraseToAnyPublisher()
    }
    private let submissionResultSubject = PassthroughSubject<Result<Void, SubmissionError>, Never>()

    /// `true` while a submit is in flight. `SurveyView` disables the submit button and
    /// retitles it from this; `submit()` also guards on it, so a second tap on a slow
    /// network is visibly unavailable rather than silently dropped.
    private(set) var isSubmitting: Bool = false {
        didSet { isSubmittingSubject.send(isSubmitting) }
    }

    /// Emits `isSubmitting` each time it changes, for `SurveyViewController`, which
    /// blocks dismissal while a submit is in flight.
    var isSubmittingChanges: AnyPublisher<Bool, Never> {
        isSubmittingSubject.eraseToAnyPublisher()
    }
    private let isSubmittingSubject = PassthroughSubject<Bool, Never>()

    // MARK: - Private State

    private let surveyService: SurveyService
    private let stop: Stop?
    private let stopID: String?
    private let stopLocation: CLLocationCoordinate2D?

    // Ignored because `@Observable` can't track a lazy property.
    @ObservationIgnored
    private lazy var externalSurveyLauncher = ExternalSurveyLauncher(surveyService: surveyService)

    private(set) var heroResponseID: String?
    private var responses: [SurveyQuestionResponse] = []
    private var checkboxSelections: [Int: Set<String>] = [:]
    /// Text questions' text as typed, blank included: blank text isn't an
    /// answer, so `responses` can't give the field back what the rider typed.
    private var typedText: [Int: String] = [:]

    // MARK: - Init

    init(
        survey: Survey,
        surveyService: SurveyService,
        stop: Stop? = nil,
        stopID: String? = nil,
        stopLocation: CLLocationCoordinate2D? = nil,
        heroResponseID: String? = nil
    ) {
        self.survey = survey
        self.surveyService = surveyService
        self.stop = stop
        self.stopID = stopID
        self.stopLocation = stopLocation
        self.heroResponseID = heroResponseID
    }

    /// Whether edits to `question` must be blocked — either while any submission
    /// is in flight, or for the hero question once it has already been submitted
    /// on a previous partial attempt.
    func isQuestionLocked(_ question: SurveyQuestion) -> Bool {
        isSubmitting || (heroResponseID != nil && question.id == survey.heroQuestion?.id)
    }

    // MARK: - Intent

    /// Replaces any prior response for `question` with the given answer, and for a
    /// text question keeps the text as typed for its field.
    /// A blank or whitespace-only answer counts as no answer, so a required question
    /// the rider emptied fails validation instead of submitting nothing.
    /// Checkbox questions go through `toggleCheckbox`, which keeps their selections.
    func updateAnswer(for question: SurveyQuestion, answer: String) {
        guard !isQuestionLocked(question) else { return }
        if question.content.type == .text {
            typedText[question.id] = answer
        }
        responses.removeAll { $0.questionId == question.id }
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        responses.append(SurveyService.createQuestionResponse(question: question, answer: answer))
    }

    /// Updates checkbox selection state and stores the JSON-encoded array as the answer.
    ///
    /// `formatCheckboxAnswer` only encodes a `[String]` via `JSONEncoder`, which cannot
    /// realistically fail. The `try!` is a "we'd rather crash than silently desync" choice:
    /// if encoding ever did fail, a `try?` would leave the UI showing a checked row whose
    /// answer never landed in `responses`, and the user would submit a half-empty survey
    /// without knowing.
    func toggleCheckbox(option: String, selected: Bool, for question: SurveyQuestion) {
        guard !isQuestionLocked(question) else { return }
        if selected {
            checkboxSelections[question.id, default: []].insert(option)
        } else {
            checkboxSelections[question.id, default: []].remove(option)
        }

        // In declared-option order, so identical selections always encode the same
        // JSON (#1169), and the same JSON the stop page's `SurveyCard` sends.
        let options = question.content.options ?? []
        let selections = checkboxSelections[question.id, default: []].sorted {
            (options.firstIndex(of: $0) ?? .max, $0) < (options.firstIndex(of: $1) ?? .max, $1)
        }
        // swiftlint:disable:next force_try
        let jsonAnswer = try! SurveyService.formatCheckboxAnswer(selections)
        updateAnswer(for: question, answer: jsonAnswer)
    }

    /// The text typed for a text question, blank or not.
    func text(for question: SurveyQuestion) -> String {
        typedText[question.id] ?? ""
    }

    /// Whether `option` is checked for a checkbox question.
    func isChecked(_ option: String, for question: SurveyQuestion) -> Bool {
        checkboxSelections[question.id]?.contains(option) == true
    }

    /// The currently stored answer string for `question`, if any. A radio
    /// question's rows show it as their selection; tests read it to assert
    /// encoding (e.g. checkbox JSON order) without a submit round-trip.
    func storedAnswer(for question: SurveyQuestion) -> String? {
        responses.first { $0.questionId == question.id }?.answer
    }

    /// User cancelled — reschedule the survey for later.
    func cancel() {
        surveyService.postpone(survey)
    }

    /// Builds the external-survey URL and attempts to open it. The launcher marks the
    /// survey completed only when the system actually opens the URL.
    func launchExternalSurvey(onSuccess: @escaping () -> Void, onFailure: @escaping () -> Void) {
        externalSurveyLauncher.launch(
            survey: survey,
            stop: stop,
            onSuccess: onSuccess,
            onFailure: onFailure
        )
    }

    /// Validates required answers and runs the two-stage submission. Emits the outcome
    /// on `submissionResult`.
    func submit() async {
        guard !isSubmitting else { return }

        guard validateResponses() else {
            submissionResultSubject.send(.failure(.validationFailed))
            return
        }

        let validatedResponses = responses
        isSubmitting = true
        defer { isSubmitting = false }

        do {
            if let heroResponseID = heroResponseID {
                let additional = validatedResponses.filter { $0.questionId != survey.heroQuestion?.id }
                _ = try await surveyService.submitAdditionalQuestions(
                    responseID: heroResponseID,
                    additionalResponses: additional
                )
            } else {
                guard let heroQuestion = survey.heroQuestion else {
                    submissionResultSubject.send(.failure(.malformedSurveyData))
                    return
                }

                // Match `SurveyCardState.pendingAnswer`: an unanswered (or whitespace-only)
                // optional opening `.text` question submits an empty string instead of
                // tripping `.malformedSurveyData` after validation already passed.
                let heroResponse: SurveyQuestionResponse
                if heroQuestion.content.type == .label {
                    guard survey.remainingQuestions.contains(where: { $0.content.type != .label }) else {
                        submissionResultSubject.send(.failure(.malformedSurveyData))
                        return
                    }
                    // An opening statement has no input. The stop card sends the
                    // same empty answer to create the survey response.
                    heroResponse = SurveyService.createQuestionResponse(question: heroQuestion, answer: "")
                } else if let explicitResponse = validatedResponses.first(where: { $0.questionId == heroQuestion.id }) {
                    heroResponse = explicitResponse
                } else if heroQuestion.content.type == .text && !heroQuestion.required {
                    heroResponse = SurveyService.createQuestionResponse(question: heroQuestion, answer: "")
                } else {
                    submissionResultSubject.send(.failure(.malformedSurveyData))
                    return
                }

                let submissionResponse = try await surveyService.submitHeroQuestion(
                    survey: survey,
                    heroQuestionResponse: heroResponse,
                    stopID: stopID,
                    stopLocation: stopLocation
                )

                // Save so a retry skips the hero submit.
                self.heroResponseID = submissionResponse.id

                let remainingResponses = validatedResponses.filter { $0.questionId != heroQuestion.id }
                if !remainingResponses.isEmpty {
                    _ = try await surveyService.submitAdditionalQuestions(
                        responseID: submissionResponse.id,
                        additionalResponses: remainingResponses
                    )
                }
            }

            surveyService.markSurveyCompleted(survey)
            submissionResultSubject.send(.success(()))
        } catch {
            Logger.error("Survey \(survey.id) submission failed: \(error)")
            submissionResultSubject.send(.failure(.submissionFailed(error)))
        }
    }

    // MARK: - Validation

    private func validateResponses() -> Bool {
        let answeredQuestionIDs = Set(responses.map { $0.questionId })
        return questionsToShow
            // External-survey questions are answered out-of-app (tapping "Open
            // Survey" launches the URL and dismisses this form), and informational
            // `.label` rows render plain text with no input control; exclude both
            // from required checks so they cannot block submission indefinitely.
            .filter { $0.required && $0.content.type != .externalSurvey && $0.content.type != .label }
            .allSatisfy { answeredQuestionIDs.contains($0.id) }
    }
}
