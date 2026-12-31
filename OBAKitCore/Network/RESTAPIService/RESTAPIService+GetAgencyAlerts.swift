//
//  RESTAPIService+GetAgencyAlerts.swift
//  OBAKitCore
//
//  Created by Alan Chu on 12/29/22.
//

import Foundation

extension RESTAPIService {
    struct RegionalAlertsFetchResult: Sendable {
        let alertsByAgency: [String: [AgencyAlert]]
        let failedAgencyIDs: Set<String>
        /// Failed agencies that still hold an in-memory cache entry in `RESTAPIService`
        /// from an earlier successful fetch in this session (including confirmed empty `[]`).
        let inMemoryCachedAgencyIDs: Set<String>

        var alerts: [AgencyAlert] {
            alertsByAgency.values.flatMap { $0 }
        }
    }

    private enum AgencyAlertsFetchOutcome: Sendable {
        case succeeded(agencyID: String, alerts: [AgencyAlert])
        case failed(agencyID: String, cachedAlerts: [AgencyAlert]?)
    }

    // MARK: - Regional Alerts
    public nonisolated func getAlerts(agencies: [AgencyWithCoverage]) async -> [AgencyAlert] {
        return await withTaskGroup(of: [AgencyAlert].self) { group -> [AgencyAlert] in
            for agency in agencies {
                group.addTask {
                    return await self.getAlerts(agency: agency)
                }
            }

            var alerts: [AgencyAlert] = []
            for await result in group {
                alerts.append(contentsOf: result)
            }
            return alerts
        }
    }

    nonisolated func getAlertsWithFailureTracking(agencies: [AgencyWithCoverage]) async -> RegionalAlertsFetchResult {
        var seenAgencyIDs = Set<String>()
        let uniqueAgencies = agencies.filter { seenAgencyIDs.insert($0.agencyID).inserted }

        return await withTaskGroup(of: AgencyAlertsFetchOutcome.self) { group -> RegionalAlertsFetchResult in
            for agency in uniqueAgencies {
                group.addTask {
                    return await self.fetchAlerts(agency: agency)
                }
            }

            var alertsByAgency: [String: [AgencyAlert]] = [:]
            var failedAgencyIDs: Set<String> = []
            var inMemoryCachedAgencyIDs: Set<String> = []
            for await outcome in group {
                switch outcome {
                case .succeeded(let agencyID, let alerts):
                    alertsByAgency[agencyID] = alerts
                case .failed(let agencyID, let cachedAlerts):
                    failedAgencyIDs.insert(agencyID)
                    if cachedAlerts != nil {
                        inMemoryCachedAgencyIDs.insert(agencyID)
                    }
                    alertsByAgency[agencyID] = cachedAlerts ?? []
                }
            }
            return RegionalAlertsFetchResult(
                alertsByAgency: alertsByAgency,
                failedAgencyIDs: failedAgencyIDs,
                inMemoryCachedAgencyIDs: inMemoryCachedAgencyIDs
            )
        }
    }

    public nonisolated func getAlerts(agency: AgencyWithCoverage) async -> [AgencyAlert] {
        switch await fetchAlerts(agency: agency) {
        case .succeeded(_, let alerts):
            return alerts
        case .failed(_, let cachedAlerts):
            return cachedAlerts ?? []
        }
    }

    private nonisolated func fetchAlerts(agency: AgencyWithCoverage) async -> AgencyAlertsFetchOutcome {
        let url = urlBuilder.getRESTRegionalAlerts(agencyID: agency.agencyID)
        // `agency` is an IUO populated only when the agencies-with-coverage
        // payload's references contained this agency. Fall back to the ID so
        // the error paths below log (and return cached alerts) instead of trapping.
        let agencyName = agency.agency?.name ?? agency.agencyID

        do {
            let (data, _) = try await self.getData(for: url)
            let message = try GTFSRealtimeFeedParser.standard.parse(data: data)
            let alerts = message.entity
                .filter(isQualifiedAlert)
                .compactMap { entity in
                    do {
                        return try AgencyAlert(feedEntity: entity, agencies: [agency])
                    } catch {
                        logger.error("Dropped alert \(entity.id, privacy: .public) from \(agencyName, privacy: .public) feed: \(error, privacy: .public)")
                        return nil
                    }
                }
            cachedAlertsByAgency.withLock { cache in
                cache[agency.agencyID] = alerts
            }
            return .succeeded(agencyID: agency.agencyID, alerts: alerts)
        } catch {
            logger.error("getAlerts() failed for \(agencyName, privacy: .public): \(Logger.redactingSensitiveURLParts(in: String(describing: error)), privacy: .public)")
            let cachedAlerts = cachedAlertsByAgency.withLock { cache in
                cache[agency.agencyID]
            }
            return .failed(agencyID: agency.agencyID, cachedAlerts: cachedAlerts)
        }
    }

    private nonisolated func isQualifiedAlert(_ entity: TransitRealtime_FeedEntity) -> Bool {
        return entity.hasAlert && AgencyAlert.isAgencyWideAlert(alert: entity.alert)
    }
}
