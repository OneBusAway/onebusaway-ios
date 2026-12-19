//
//  RESTAPIService.swift
//  OBAKitCore
//
//  Created by Alan Chu on 12/28/22.
//

import Foundation
import os.log
import Synchronization

/// Makes API calls to the OBA REST service and converts the server's responses into model objects.
public actor RESTAPIService: @preconcurrency APIService, ServerClockTrackable {
    public let configuration: APIServiceConfiguration
    public nonisolated let dataLoader: URLDataLoader

    /// The configuration's base URL, readable without an actor hop. `OnDemandSupport`
    /// keys on it, and `@MainActor` callers consult support synchronously.
    public nonisolated let baseURL: URL

    /// The region identifier for this service, if bound to a region.
    public nonisolated let regionIdentifier: Int?

    /// Where the `services-for-location` probe records a server that lacks
    /// `/api/ondemand`. Injectable so tests never share the process-wide cache.
    public nonisolated let onDemandSupport: OnDemandSupport
    public nonisolated let retryPolicy: RetryPolicy

    public let logger = os.Logger(subsystem: "org.onebusaway.iphone", category: "RESTAPIService")

    nonisolated let urlBuilder: RESTAPIURLBuilder
    nonisolated let decoder: JSONDecoder
    nonisolated let cachedAlertsByAgency = Mutex<[String: [AgencyAlert]]>([:])
    nonisolated let serverClockTracker: ServerClockTracker

    public init(
        _ configuration: APIServiceConfiguration,
        dataLoader: URLDataLoader = URLSession.shared,
        onDemandSupport: OnDemandSupport = .shared,
        retryPolicy: RetryPolicy = .standard
    ) {
        self.init(
            configuration,
            dataLoader: dataLoader,
            onDemandSupport: onDemandSupport,
            retryPolicy: retryPolicy,
            serverClockTracker: ServerClockTracker()
        )
    }

    init(
        _ configuration: APIServiceConfiguration,
        dataLoader: URLDataLoader = URLSession.shared,
        onDemandSupport: OnDemandSupport = .shared,
        retryPolicy: RetryPolicy = .standard,
        serverClockTracker: ServerClockTracker
    ) {
        self.configuration = configuration
        self.dataLoader = dataLoader
        self.baseURL = configuration.baseURL
        self.regionIdentifier = configuration.regionIdentifier
        self.onDemandSupport = onDemandSupport
        self.retryPolicy = retryPolicy
        self.serverClockTracker = serverClockTracker
        self.urlBuilder = RESTAPIURLBuilder(
            baseURL: configuration.baseURL,
            defaultQueryItems: configuration.defaultQueryItems,
            surveyBaseURL: configuration.surveyBaseURL
        )
        self.decoder = JSONDecoder.RESTDecoder(regionIdentifier: configuration.regionIdentifier)
    }

    /// Satisfies `APIService`'s two-parameter `init(_:dataLoader:)` requirement.
    /// A default argument value doesn't count toward protocol witness matching,
    /// so the three-parameter initializer above can't stand in for it on its own.
    public init(_ configuration: APIServiceConfiguration, dataLoader: URLDataLoader) {
        self.init(configuration, dataLoader: dataLoader, onDemandSupport: .shared, retryPolicy: .standard)
    }
}
