//
//  RESTAPIService+OnDemandPointers.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

extension RESTAPIService {
    /// Fetches the service behind every `onDemandServiceIds` pointer at once and
    /// returns the loaded services and pointers that returned HTTP 404.
    /// Cancelling the calling task cancels every request.
    nonisolated func loadOnDemandServices(
        ids: [String], geometryDetail: OnDemandGeometryDetail
    ) async -> (services: [String: OnDemandService], notFoundIDs: Set<String>) {
        await withTaskGroup(of: (id: String, service: OnDemandService?, notFound: Bool).self) { group in
            for id in ids {
                group.addTask {
                    do {
                        return (id, try await self.getOnDemandService(id: id, geometryDetail: geometryDetail).entry, false)
                    } catch APIError.requestNotFound(let response) where response.statusCode == 404 {
                        return (id, nil, true)
                    } catch {
                        if !Task.isCancelled {
                            Logger.error("On-demand service \(id) failed to load: \(error)")
                        }
                        return (id, nil, false)
                    }
                }
            }
            var services: [String: OnDemandService] = [:]
            var notFoundIDs: Set<String> = []
            for await result in group {
                services[result.id] = result.service
                if result.notFound { notFoundIDs.insert(result.id) }
            }
            return (services, notFoundIDs)
        }
    }
}
