//
//  SurveyService.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// Consolidated service for survey fetching, prioritization, state management, and submission.
@MainActor
public final class SurveyService: ObservableObject {

    // MARK: - Published State

    /// All surveys fetched from the backend.
    @Published public private(set) var allSurveys: [Survey] = []

    /// Surveys currently active based on date constraints.
    @Published public private(set) var visibleSurveys: [Survey] = []

    /// Whether surveys are currently being loaded.
    @Published public private(set) var isLoading: Bool = false

    /// Last error that occurred during survey operations.
    @Published public private(set) var lastError: Error?

    // MARK: - Dependencies

    private let apiService: RESTAPIService?
    private let userDataStore: UserDataStore

    /// Context used to build external-survey URLs. Held weakly: the owning
    /// application is the long-lived object and must not be retained here
    /// (see spec §5). Read only on the main actor.
    public weak var application: SurveyURLApplicationContext?

    // MARK: - Constants

    private let surveyLaunchInterval = 3
    private let fetchCooldown: TimeInterval = 300 // 5 minutes

    // MARK: - Fetch Staleness

    private var lastFetchDate: Date?

    // MARK: - Initialization

    public init(apiService: RESTAPIService?, userDataStore: UserDataStore, application: SurveyURLApplicationContext? = nil) {
        self.apiService = apiService
        self.userDataStore = userDataStore
        self.application = application
    }

    // MARK: - External Surveys

    /// Builds external-survey URLs. Lazily created so it is not constructed until
    /// first use (deferring the read of `application`); `public` so it can be
    /// replaced with a mock in tests. The builder degrades gracefully when
    /// `application` is nil, omitting only the context-dependent embedded fields,
    /// so it is always available rather than itself being optional.
    public lazy var externalSurveyURLBuilder: ExternalSurveyURLBuilderProtocol = {
        ExternalSurveyURLBuilder(
            userStore: userDataStore,
            userID: userDataStore.surveyUserIdentifier,
            application: application
        )
    }()

    /// Destination URL for an external survey, or `nil` if it cannot be built.
    public func externalSurveyURL(for survey: Survey, stop: Stop?) -> URL? {
        externalSurveyURLBuilder.buildURL(for: survey, stop: stop)
    }

    // MARK: - Fetching

    /// Fetches surveys from the API for the current user.
    /// - Parameter force: If `true`, bypasses the staleness cooldown and fetches regardless.
    public func fetchSurveys(force: Bool = false) async {
        guard !isLoading else {
            Logger.info("fetchSurveys skipped: already loading")
            return
        }

        if !force,
           !allSurveys.isEmpty,
           let lastFetch = lastFetchDate,
           abs(lastFetch.timeIntervalSinceNow) < fetchCooldown {
            Logger.info("fetchSurveys skipped: cooldown not elapsed")
            return
        }

        guard let apiService = apiService else {
            Logger.error("fetchSurveys called but apiService is nil")
            lastError = APIError.surveyServiceNotConfigured
            return
        }

        isLoading = true
        lastError = nil
        defer { isLoading = false }

        do {
            let userID = userDataStore.surveyUserIdentifier
            let response = try await apiService.getSurveys(userID: userID)

            allSurveys = response.surveys
            updateVisibleSurveys()
            lastFetchDate = Date()
        } catch {
            Logger.error("Failed to fetch surveys: \(error)")
            lastError = error
            if allSurveys.isEmpty {
                visibleSurveys = []
            }
        }
    }

    // MARK: - Survey Finding

    /// Finds the appropriate survey to show for a specific stop.
    public func findSurveyForStop(stopID: String, routeIDs: [String]) -> Survey? {
        return findSurvey(isVisibleOnStop: true, stopID: stopID, routeIDs: routeIDs)
    }

    /// Finds the appropriate survey to show on the map.
    public func findSurveyForMap() -> Survey? {
        return findSurvey(isVisibleOnStop: false, stopID: nil, routeIDs: [])
    }

    // MARK: - Survey Gating

    /// Determines whether a survey should be shown based on launch count and reminder date.
    /// When `alwaysShowSurveysOnStops` is set, bypasses launch count and reminder checks
    /// but still respects the global `isSurveyEnabled` toggle.
    public func shouldShowSurvey() -> Bool {
        guard userDataStore.isSurveyEnabled else { return false }
        if userDataStore.alwaysShowSurveysOnStops { return true }

        let launchCount = userDataStore.appLaunchCount
        guard launchCount > 0 && launchCount % surveyLaunchInterval == 0 else {
            return false
        }

        if let reminderDate = userDataStore.nextSurveyReminderDate, reminderDate > Date.now {
            return false
        }

        return true
    }

    /// Sets the next reminder date for showing surveys (3 days from now).
    public func setNextReminderDate() {
        let nextDate = Calendar.current.date(byAdding: .day, value: 3, to: Date()) ?? Date().addingTimeInterval(86400 * 3)
        userDataStore.nextSurveyReminderDate = nextDate
    }

    // MARK: - State Management

    /// Survey IDs are assigned by each sidecar instance. Two deployments can
    /// return the same number for different surveys, even in the same region.
    /// Scope local completion and deferral to the endpoint, while continuing
    /// to send the original rider identifier in survey API requests.
    var surveyStateUserIdentifier: String {
        let userIdentifier = userDataStore.surveyUserIdentifier
        guard let baseURL = apiService?.configuration.surveyBaseURL,
              var endpoint = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) else {
            return userIdentifier
        }
        endpoint.scheme = endpoint.scheme?.lowercased()
        endpoint.host = endpoint.host?.lowercased()
        endpoint.user = nil
        endpoint.password = nil
        endpoint.query = nil
        endpoint.fragment = nil
        if (endpoint.scheme == "https" && endpoint.port == 443) || (endpoint.scheme == "http" && endpoint.port == 80) {
            endpoint.port = nil
        }
        if endpoint.percentEncodedPath.hasSuffix("/") {
            endpoint.percentEncodedPath.removeLast()
        }
        guard let namespace = endpoint.string else { return userIdentifier }
        return "\(namespace.utf8.count):\(namespace)\(userIdentifier)"
    }

    /// Marks a survey as completed.
    public func markSurveyCompleted(_ survey: Survey) {
        let userID = surveyStateUserIdentifier
        userDataStore.markSurveyCompleted(surveyId: survey.id, userIdentifier: userID)
        updateVisibleSurveys()
    }

    /// Marks a survey to be shown later.
    public func markSurveyForLater(_ survey: Survey) {
        let userID = surveyStateUserIdentifier
        userDataStore.markSurveyForLater(surveyId: survey.id, userIdentifier: userID)
        updateVisibleSurveys()
    }

    /// The launcher card's "Not now": shows `survey` again later, and holds off
    /// every survey until the next reminder date. Both maps' cards use it.
    public func postpone(_ survey: Survey) {
        markSurveyForLater(survey)
        setNextReminderDate()
    }

    /// Dismisses a survey (same as completing it for display purposes).
    public func dismissSurvey(_ survey: Survey) {
        markSurveyCompleted(survey)
    }

    // MARK: - Submission

    /// Submits a hero question response.
    /// - Returns: Submission response whose `id` is used to submit additional questions.
    public func submitHeroQuestion(
        survey: Survey,
        heroQuestionResponse: SurveyQuestionResponse,
        stopID: String? = nil,
        stopLocation: CLLocationCoordinate2D? = nil
    ) async throws -> SurveySubmissionResponse {
        guard let apiService = apiService else {
            throw APIError.surveyServiceNotConfigured
        }

        let userID = userDataStore.surveyUserIdentifier

        let submission = SurveySubmission(
            userIdentifier: userID,
            surveyId: survey.id,
            stopIdentifier: stopID,
            stopLongitude: stopLocation?.longitude,
            stopLatitude: stopLocation?.latitude,
            responses: [heroQuestionResponse]
        )

        return try await apiService.submitSurveyResponse(submission)
    }

    /// Submits additional questions for an existing survey response.
    /// - Returns: Updated submission response.
    public func submitAdditionalQuestions(
        responseID: String,
        additionalResponses: [SurveyQuestionResponse]
    ) async throws -> SurveySubmissionResponse {
        guard let apiService = apiService else {
            throw APIError.surveyServiceNotConfigured
        }

        return try await apiService.updateSurveyResponse(
            responseID: responseID,
            additionalResponses: additionalResponses
        )
    }

    // MARK: - Helpers

    /// Creates a question response for a given question and answer.
    public static func createQuestionResponse(question: SurveyQuestion, answer: String) -> SurveyQuestionResponse {
        return SurveyQuestionResponse(
            questionId: question.id,
            questionType: question.content.typeString,
            questionLabel: question.content.displayText,
            answer: answer
        )
    }

    /// Formats multiple checkbox selections into a JSON array string.
    /// - Throws: If encoding fails.
    public static func formatCheckboxAnswer(_ selections: [String]) throws -> String {
        let jsonData = try JSONEncoder().encode(selections)
        guard let result = String(data: jsonData, encoding: .utf8) else {
            throw EncodingError.invalidValue(selections, .init(
                codingPath: [],
                debugDescription: "Failed to encode checkbox selections as UTF-8 string"
            ))
        }
        return result
    }

    // MARK: - Private: Visibility Filtering

    private func updateVisibleSurveys() {
        visibleSurveys = allSurveys.filter { $0.isActive }
    }

    // MARK: - Private: Survey Finding
    //
    // Priority order (highest to lowest):
    // 1. Always-visible, single-response, not yet completed → return immediately
    // 2. One-time survey (not completed, or deferred via "show later") → first match wins
    // 3. Always-visible, multi-response → first match wins (lowest priority)

    private enum SurveyPriorityResult {
        case returnImmediately(Survey)
        case setAlwaysVisible(Int)
        case setOneTime(Int)
        case `continue`
    }

    private func findSurvey(isVisibleOnStop: Bool, stopID: String?, routeIDs: [String]) -> Survey? {
        let surveys = visibleSurveys
        guard !surveys.isEmpty else { return nil }

        let userID = surveyStateUserIdentifier
        var alwaysVisibleIndex: Int?
        var oneTimeSurveyIndex: Int?

        for (index, survey) in surveys.enumerated() {
            guard !survey.questions.isEmpty else { continue }
            guard checkSurveyVisibility(survey: survey, isVisibleOnStop: isVisibleOnStop, stopID: stopID, routeIDs: routeIDs) else { continue }

            let priorityResult = applySurveyPriorityLogic(survey: survey, userID: userID, index: index)

            switch priorityResult {
            case .returnImmediately(let survey):
                return survey
            case .setAlwaysVisible(let idx) where alwaysVisibleIndex == nil:
                alwaysVisibleIndex = idx
            case .setOneTime(let idx) where oneTimeSurveyIndex == nil:
                oneTimeSurveyIndex = idx
            default:
                continue
            }
        }

        if let idx = oneTimeSurveyIndex {
            return surveys[idx]
        } else if let idx = alwaysVisibleIndex {
            return surveys[idx]
        }

        return nil
    }

    private func checkSurveyVisibility(survey: Survey, isVisibleOnStop: Bool, stopID: String?, routeIDs: [String]) -> Bool {
        if isVisibleOnStop {
            return checkStopVisibility(survey: survey, stopID: stopID, routeIDs: routeIDs)
        } else {
            return survey.shouldShowOnMap
        }
    }

    private func checkStopVisibility(survey: Survey, stopID: String?, routeIDs: [String]) -> Bool {
        guard survey.showOnStops, survey.isActive else { return false }
        guard let stopID = stopID else { return true }

        let hasStopTargeting = !(survey.visibleStopsList?.isEmpty ?? true)
        let hasRouteTargeting = !(survey.visibleRoutesList?.isEmpty ?? true)

        // No stop or route targeting at all → show on every (active) stop.
        if !hasStopTargeting && !hasRouteTargeting {
            return true
        }

        // Each present dimension contributes to an OR; an absent (nil/empty)
        // dimension contributes nothing rather than matching everything, so a
        // stop-scoped survey doesn't leak onto unlisted stops via nil routes.
        if hasStopTargeting, survey.shouldShowOnStop(stopID) {
            return true
        }

        if hasRouteTargeting {
            return routeIDs.contains { survey.shouldShowOnRoute($0) }
        }

        return false
    }

    /// Older installations stored state under the bare rider ID. Fall back
    /// per survey until this sidecar has its own completion or deferral.
    private func surveyStateReadIdentifier(surveyID: Int, scopedUserID: String) -> String {
        if userDataStore.isSurveyCompleted(surveyId: surveyID, userIdentifier: scopedUserID)
            || userDataStore.isSurveyMarkedForLater(surveyId: surveyID, userIdentifier: scopedUserID) {
            return scopedUserID
        }
        return userDataStore.surveyUserIdentifier
    }

    private func applySurveyPriorityLogic(survey: Survey, userID: String, index: Int) -> SurveyPriorityResult {
        let stateUserID = surveyStateReadIdentifier(surveyID: survey.id, scopedUserID: userID)
        let isSurveyCompleted = userDataStore.isSurveyCompleted(surveyId: survey.id, userIdentifier: stateUserID)

        if survey.alwaysVisible {
            if survey.allowsMultipleResponses {
                return .setAlwaysVisible(index)
            } else {
                return isSurveyCompleted ? .continue : .returnImmediately(survey)
            }
        } else {
            // A survey deferred via "show later" stays hidden until it is due to
            // reappear (regardless of completion state); this is self-contained
            // and does not rely on the global reminder gate. Otherwise show it
            // unless it has already been completed.
            if userDataStore.isSurveyMarkedForLater(surveyId: survey.id, userIdentifier: stateUserID) {
                return userDataStore.shouldShowSurveyLater(surveyId: survey.id, userIdentifier: stateUserID)
                    ? .setOneTime(index) : .continue
            }
            return isSurveyCompleted ? .continue : .setOneTime(index)
        }
    }
}
