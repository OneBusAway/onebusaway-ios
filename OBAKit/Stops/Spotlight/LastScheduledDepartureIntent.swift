//
//  LastScheduledDepartureIntent.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import OBAKitCore

/// Answers when the last boardable trip is scheduled to leave a bookmarked or recent stop.
public struct LastScheduledDepartureIntent: AppIntent {
    public static let title = LocalizedStringResource("last_departure_intent.title", defaultValue: "Last Scheduled Departure", table: "AppIntents")
    public static let description = IntentDescription(LocalizedStringResource("last_departure_intent.description", defaultValue: "Find the last scheduled departure from a stop.", table: "AppIntents"))

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    public init() {}

    @Parameter(title: LocalizedStringResource("stop_entity.parameter_title", defaultValue: "Stop", table: "AppIntents"))
    public var stop: StopEntity?

    @Parameter(title: LocalizedStringResource("last_departure_intent.route", defaultValue: "Route", table: "AppIntents"))
    public var route: String?

    @Parameter(title: LocalizedStringResource("last_departure_intent.service_date", defaultValue: "Service Date", table: "AppIntents"))
    public var date: Date?

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let stop else {
            let prompt = OBALoc("next_departures_at_stop_intent.choose_stop", value: "Which stop?", comment: "Siri asks which stop to report departures for when the user didn't name one.")
            throw $stop.needsValueError("\(prompt)")
        }
        let loader = NextDeparturesLoader(bundle: .main)
        let text = await loader?.lastScheduledDeparture(stopEntityID: stop.id, route: route, date: date)
            ?? NextDeparturesSummary.text(for: .noRegion, now: Date())
        return .result(value: text, dialog: "\(text)")
    }
}

extension NextDeparturesLoader {
    func lastScheduledDeparture(stopEntityID: String, route: String?, date: Date?) async -> String {
        let now = Date()
        guard let region = ResolvedRegionStore(userDefaults: userDefaults).region(bundledRegionsFilePath: bundledRegionsFilePath) else {
            return NextDeparturesSummary.text(for: .noRegion, now: now)
        }
        let store = UserDefaultsStore(userDefaults: userDefaults)
        guard
            let destination = StopEntityMapping.destination(fromIdentifier: stopEntityID),
            destination.regionID == region.regionIdentifier,
            let entity = StopEntityMapping.entities(forIdentifiers: [stopEntityID], bookmarks: store.bookmarks, recentStops: store.recentStops).first
        else {
            return NextDeparturesSummary.text(for: .stopUnavailable, now: now)
        }
        guard let service = service(region: region) else {
            return NextDeparturesSummary.text(for: .loadFailed(name: entity.title), now: now)
        }

        let timeZone = await AgencyTimeZoneProvider.shared.zone(for: service) ?? .current
        do {
            let requestDate = LastScheduledDepartureSummary.requestDate(date, now: now, transitTimeZone: timeZone)
            let schedule = try await service.getScheduleForStop(stopID: destination.stopID, date: requestDate, timeZone: timeZone).entry
            return LastScheduledDepartureSummary.text(schedule: schedule, stopName: schedule.stop?.name ?? entity.title, route: route, timeZone: timeZone)
        } catch {
            Logger.error("Last Scheduled Departure: schedule failed for stop \(destination.stopID): \(error.localizedDescription)")
            return NextDeparturesSummary.text(for: .loadFailed(name: entity.title), now: now)
        }
    }
}
