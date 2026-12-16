//
//  RESTAPIService+GetAgencyAlerts.swift
//  OBAKitCore
//
//  Created by Alan Chu on 12/29/22.
//

import Foundation

extension RESTAPIService {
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

    public nonisolated func getAlerts(agency: AgencyWithCoverage) async -> [AgencyAlert] {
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
            return alerts
        } catch {
            logger.error("getAlerts() failed for \(agencyName, privacy: .public): \(Logger.redactingSensitiveURLParts(in: String(describing: error)), privacy: .public)")
            return cachedAlertsByAgency.withLock { cache in
                cache[agency.agencyID] ?? []
            }
        }
    }

    private nonisolated func isQualifiedAlert(_ entity: TransitRealtime_FeedEntity) -> Bool {
        return entity.hasAlert && AgencyAlert.isAgencyWideAlert(alert: entity.alert)
    }
}
