//
//  StopOnDemandServicesLoader.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Loads the on-demand services a stop references (`Stop.onDemandServiceIDs`)
/// for the stop page's on-demand card, retaining successes while retrying
/// transient failures on the next refresh.
///
/// The result goes to `onLoad`: empty for non-flex stops and when every service
/// failed to load. Failures never surface as an error — the departures list is
/// the page, and this card is an addition to it.
final class StopOnDemandServicesLoader {
    private let onLoad: ([OnDemandService]) -> Void

    /// The in-flight load; held for cancellation and so tests can await it.
    private(set) var task: Task<Void, Never>?

    /// The pointer list for the current card. During a load for these pointers,
    /// auto-extension refreshes share the in-flight task.
    private var requestedIDs: [String]?
    private weak var requestedAPIService: RESTAPIService?
    private var loadedServices: [String: OnDemandService] = [:]
    private var notFoundIDs: Set<String> = []

    init(onLoad: @escaping ([OnDemandService]) -> Void) {
        self.onLoad = onLoad
    }

    isolated deinit {
        task?.cancel()
    }

    /// Loads the missing services behind `stop.onDemandServiceIDs`, cancelling
    /// a load still running for a previous stop.
    func refresh(for stop: Stop, apiService: RESTAPIService?) {
        let ids = stop.onDemandServiceIDs
        let samePointers = ids == requestedIDs && (ids.isEmpty || apiService === requestedAPIService)
        let missingIDs = samePointers ? ids.filter { loadedServices[$0] == nil && !notFoundIDs.contains($0) } : ids
        guard !samePointers || (task == nil && !missingIDs.isEmpty) else { return }

        task?.cancel()
        task = nil
        if !samePointers {
            loadedServices = [:]
            notFoundIDs = []
            requestedAPIService = nil
        }

        guard !ids.isEmpty else {
            requestedIDs = ids
            onLoad([])
            return
        }

        guard let apiService else {
            if !samePointers {
                requestedIDs = nil
                onLoad([])
            }
            return
        }

        requestedIDs = ids
        requestedAPIService = apiService

        task = Task { [weak self] in
            // Simplified geometry: the service page this row opens draws the zones.
            let loaded = await apiService.loadOnDemandServices(ids: missingIDs, geometryDetail: .simplified)
            // The task's flag, not an error: a `URLError.cancelled` this task
            // didn't ask for is an ordinary failure that must still allow a retry.
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.loadedServices.merge(loaded.services, uniquingKeysWith: { _, latest in latest })
            self.notFoundIDs.formUnion(loaded.notFoundIDs)
            let services = ids.compactMap { self.loadedServices[$0] }
            self.onLoad(services.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
    }

    /// Drops the card and forgets its pointer set, so a later refresh reloads it.
    func clear() {
        task?.cancel()
        task = nil
        requestedIDs = nil
        requestedAPIService = nil
        loadedServices = [:]
        notFoundIDs = []
        onLoad([])
    }
}
