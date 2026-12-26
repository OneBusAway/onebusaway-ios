//
//  ExternalSurveyURLBuilder.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

final public class ExternalSurveyURLBuilder: ExternalSurveyURLBuilderProtocol {

    private let userStore: UserDataStore

    private weak var application: SurveyURLApplicationContext?

    private let userID: String

    /// - Parameter application: Optional. When `nil`, only the context-dependent
    ///   embedded fields (`region_id`, `current_location`) are omitted; the base
    ///   URL and all other fields still build normally.
    public init(userStore: UserDataStore, userID: String, application: SurveyURLApplicationContext?) {
        self.userStore = userStore
        self.userID = userID
        self.application = application
    }

    public func buildURL(for survey: Survey, stop: Stop?) -> URL? {
        let question = targetQuestion(in: survey)
        guard let baseURL = question?.content.url,
              isValidURL(baseURL),
              var components = URLComponents(string: baseURL)
        else {
            Logger.error("External survey URL missing for survey ID: \(survey.id)")
            return nil
        }

        var queryItems: [URLQueryItem] = []

        if let keys = question?.content.embeddedDataFields {
            setEmbeddedKeyValue(to: &queryItems, for: keys, stop: stop)
        }

        // The provider may use form decoding, where a literal plus means a space.
        // Preserve its original query bytes and encode the new fields separately.
        var fields = URLComponents()
        fields.queryItems = queryItems
        let appended = fields.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let parts = [components.percentEncodedQuery, appended].compactMap { $0 }.filter { !$0.isEmpty }
        components.percentEncodedQuery = parts.isEmpty ? nil : parts.joined(separator: "&")
        return components.url
    }

    /// Selects the survey question supplying the external survey URL and embedded fields.
    /// Prefers the external `heroQuestion` (`position == 1`) regardless of JSON array
    /// ordering, falling back to any `.externalSurvey` question, `heroQuestion`, or the
    /// first question when tests omit positions.
    private func targetQuestion(in survey: Survey) -> SurveyQuestion? {
        if let hero = survey.heroQuestion, hero.content.type == .externalSurvey {
            return hero
        }
        return survey.questions.first { $0.content.type == .externalSurvey }
            ?? survey.heroQuestion
            ?? survey.questions.first
    }

    private func setEmbeddedKeyValue(to items: inout [URLQueryItem], for keys: [String], stop: Stop?) {
        for key in keys {
            if let value = getEmbeddedKeyValue(key, stop: stop) {
                items.append(.init(name: key, value: value))
            }
        }
    }

    private func getEmbeddedKeyValue(_ key: String, stop: Stop?) -> String? {
        return switch key {
        case "user_id":
            userID
        case "region_id":
            getRegionID()
        case "route_id":
            getRouteId(stop)
        case "stop_id":
            getStopId(stop)
        case "recent_stop_ids":
            getRecentStopIds()
        case "current_location":
            getCurrentLocation()
        default:
            nil
        }
    }

    private func getRegionID() -> String? {
        guard let regionId = application?.currentRegionIdentifier else {
            return nil
        }
        return "\(regionId)"
    }

    private func getRouteId(_ stop: Stop?) -> String? {
        guard let stop, !stop.routeIDs.isEmpty else { return nil }
        return stop.routeIDs.joined(separator: ",")
    }

    private func getStopId(_ stop: Stop?) -> String? {
        guard let stop else { return nil }
        return "\(stop.id)"
    }

    private func getRecentStopIds() -> String? {
        let ids = userStore.recentStops.map { $0.id }.joined(separator: ",")
        return ids.isEmpty ? nil : ids
    }

    private func getCurrentLocation() -> String? {
        guard let coordinate = application?.currentCoordinate else {
            return nil
        }
        return "\(coordinate.latitude),\(coordinate.longitude)"
    }

    private func isValidURL(_ string: String) -> Bool {
        guard let components = URLComponents(string: string),
              let scheme = components.scheme,
              ["http", "https"].contains(scheme),
              components.host != nil
        else {
            return false
        }

        return true
    }
}
