//
//  SurveyStateStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Repository protocol for tracking rider survey completion, deferral, and reminder state.
@objc(OBASurveyStateStoreProtocol)
public protocol SurveyStateStoreProtocol: NSObjectProtocol {

    /// Stores information about completed surveys to avoid showing them again
    /// - Parameter surveyId: The ID of the survey that was completed
    /// - Parameter userIdentifier: The user's UUID
    func markSurveyCompleted(surveyId: Int, userIdentifier: String)

    /// Checks if a survey has been completed by the user
    /// - Parameter surveyId: The ID of the survey to check
    /// - Parameter userIdentifier: The user's UUID
    /// - Returns: True if the survey has been completed
    func isSurveyCompleted(surveyId: Int, userIdentifier: String) -> Bool

    /// Stores information about surveys the user chose to answer later
    /// - Parameter surveyId: The ID of the survey to show later
    /// - Parameter userIdentifier: The user's UUID
    func markSurveyForLater(surveyId: Int, userIdentifier: String)

    /// Checks whether a survey has been deferred via "show later".
    /// - Parameter surveyId: The ID of the survey to check
    /// - Parameter userIdentifier: The user's UUID
    /// - Returns: True if the survey is currently marked for later.
    func isSurveyMarkedForLater(surveyId: Int, userIdentifier: String) -> Bool

    /// Checks if a deferred ("show later") survey is due to be shown again,
    /// based on the number of app launches since it was deferred.
    /// - Parameter surveyId: The ID of the survey to check
    /// - Parameter userIdentifier: The user's UUID
    /// - Returns: True if the survey should be shown again
    func shouldShowSurveyLater(surveyId: Int, userIdentifier: String) -> Bool

    /// Stores the user's unique identifier for survey responses
    var surveyUserIdentifier: String { get set }

    /// Whether the survey feature is enabled
    var isSurveyEnabled: Bool { get set }

    /// The next date at which the user should be reminded about surveys
    var nextSurveyReminderDate: Date? { get set }

    /// Whether to always show surveys on stops, bypassing gating checks
    var alwaysShowSurveysOnStops: Bool { get set }

    /// Increments the app launch count for "answer later" logic
    func incrementAppLaunchCount()

    /// Returns the current app launch count
    var appLaunchCount: Int { get }
}

// MARK: - Survey Tracking Data Models

/// Represents a completed survey entry
public struct CompletedSurvey: Codable, Hashable {
    public let surveyId: Int
    public let userIdentifier: String

    public init(surveyId: Int, userIdentifier: String) {
        self.surveyId = surveyId
        self.userIdentifier = userIdentifier
    }
}

/// Represents a survey marked for later viewing. `appLaunchCountWhenMarked`
/// records the launch count at deferral so the survey can be re-shown a fixed
/// number of launches later (see `shouldShowSurveyLater`).
public struct SurveyForLater: Codable, Hashable {
    public let surveyId: Int
    public let userIdentifier: String
    public let appLaunchCountWhenMarked: Int

    public init(surveyId: Int, userIdentifier: String, appLaunchCountWhenMarked: Int) {
        self.surveyId = surveyId
        self.userIdentifier = userIdentifier
        self.appLaunchCountWhenMarked = appLaunchCountWhenMarked
    }
}

// MARK: - UserDefaultsStore + Survey Tracking

extension UserDefaultsStore {

    public func markSurveyCompleted(surveyId: Int, userIdentifier: String) {
        let completedSurvey = CompletedSurvey(surveyId: surveyId, userIdentifier: userIdentifier)
        var completedSurveys = self.completedSurveys

        // Remove any existing completion record for this survey and user
        completedSurveys.removeAll { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }

        // Add the new completion record
        completedSurveys.append(completedSurvey)

        self.completedSurveys = completedSurveys

        // Also remove from "for later" if it exists
        var surveysForLater = self.surveysForLater
        surveysForLater.removeAll { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }
        self.surveysForLater = surveysForLater
    }

    public func isSurveyCompleted(surveyId: Int, userIdentifier: String) -> Bool {
        completedSurveys.contains { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }
    }

    public func markSurveyForLater(surveyId: Int, userIdentifier: String) {
        let surveyForLater = SurveyForLater(
            surveyId: surveyId,
            userIdentifier: userIdentifier,
            appLaunchCountWhenMarked: appLaunchCount
        )

        var surveysForLater = self.surveysForLater

        // Remove any existing "for later" record for this survey and user
        surveysForLater.removeAll { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }

        // Add the new "for later" record
        surveysForLater.append(surveyForLater)

        self.surveysForLater = surveysForLater
    }

    public func isSurveyMarkedForLater(surveyId: Int, userIdentifier: String) -> Bool {
        surveysForLater.contains { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }
    }

    public func shouldShowSurveyLater(surveyId: Int, userIdentifier: String) -> Bool {
        guard let surveyForLater = surveysForLater.first(where: { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }) else {
            return false
        }

        // Show survey again after 3, 6, 9, 12, etc. app launches
        let launchesSinceMarked = appLaunchCount - surveyForLater.appLaunchCountWhenMarked
        return launchesSinceMarked > 0 && launchesSinceMarked % 3 == 0
    }

    public var surveyUserIdentifier: String {
        get {
            if let existingIdentifier = userDefaults.string(forKey: UserDefaultsKeys.surveyUserIdentifier) {
                return existingIdentifier
            } else {
                // Generate a new UUID for the user
                let newIdentifier = UUID().uuidString
                userDefaults.set(newIdentifier, forKey: UserDefaultsKeys.surveyUserIdentifier)
                return newIdentifier
            }
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.surveyUserIdentifier)
        }
    }

    public func incrementAppLaunchCount() {
        let currentCount = appLaunchCount
        userDefaults.set(currentCount + 1, forKey: UserDefaultsKeys.appLaunchCount)
    }

    public var appLaunchCount: Int {
        userDefaults.integer(forKey: UserDefaultsKeys.appLaunchCount)
    }

    public var isSurveyEnabled: Bool {
        get {
            // Default to true if never set
            if userDefaults.object(forKey: UserDefaultsKeys.isSurveyEnabled) == nil {
                return true
            }
            return userDefaults.bool(forKey: UserDefaultsKeys.isSurveyEnabled)
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.isSurveyEnabled)
        }
    }

    public var nextSurveyReminderDate: Date? {
        get {
            userDefaults.object(forKey: UserDefaultsKeys.nextSurveyReminderDate) as? Date
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.nextSurveyReminderDate)
        }
    }

    public var alwaysShowSurveysOnStops: Bool {
        get { userDefaults.bool(forKey: UserDefaultsKeys.alwaysShowSurveysOnStops) }
        set { userDefaults.set(newValue, forKey: UserDefaultsKeys.alwaysShowSurveysOnStops) }
    }

    // MARK: - Survey Tracking Private Properties

    private var completedSurveys: [CompletedSurvey] {
        get {
            decodeUserDefaultsObjects(type: [CompletedSurvey].self, key: UserDefaultsKeys.completedSurveys) ?? []
        }
        set {
            persistUserDefaultsObjects(newValue, key: UserDefaultsKeys.completedSurveys, label: "completedSurveys")
        }
    }

    private var surveysForLater: [SurveyForLater] {
        get {
            decodeUserDefaultsObjects(type: [SurveyForLater].self, key: UserDefaultsKeys.surveysForLater) ?? []
        }
        set {
            persistUserDefaultsObjects(newValue, key: UserDefaultsKeys.surveysForLater, label: "surveysForLater")
        }
    }
}
