//
//  ObacoAPIServiceTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class ObacoAPIServiceTests: OBATestCase {

    private var dataLoader: MockDataLoader!
    private var service: ObacoAPIService!
    private let regionID = 1
    private let testAPIKey = "test-api-key"
    private let testAppVersion = "1.0.0"
    private let testUUID = "test-uuid"

    override init() async throws {
        try await super.init()

        dataLoader = MockDataLoader(testName: "ObacoAPIServiceTests")
        let config = ObacoAPIService.Configuration(
            regionID: regionID,
            apiKey: testAPIKey,
            appVersion: testAppVersion,
            uuid: testUUID
        )
        service = ObacoAPIService(configuration: config, dataLoader: dataLoader)
    }

    // MARK: - getWeather Tests

    @Test func `getWeather returns decoded weather on success`() async throws {
        let weatherJSON = """
        {
            "temperature": 72,
            "condition": "Clear",
            "humidity": 45,
            "windSpeed": 5.2,
            "windDirection": "NE"
        }
        """
        dataLoader.mock(data: weatherJSON.data(using: .utf8)!, statusCode: 200, path: "/api/v2/regions/\(regionID)/weather")

        let weather = try await service.getWeather()

        #expect(weather.temperature == 72)
        #expect(weather.condition == "Clear")
        #expect(weather.humidity == 45)
        #expect(weather.windSpeed == 5.2)
        #expect(weather.windDirection == "NE")

        let request = try #require(dataLoader.lastRequest)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/v2/regions/1/weather")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-api-key")
        #expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("1.0.0") == true)
    }

    @Test func `getWeather throws on HTTP 404`() async throws {
        dataLoader.mock(data: Data(), statusCode: 404, path: "/api/v2/regions/\(regionID)/weather")

        await #expect(throws: APIError.requestNotFound) {
            _ = try await service.getWeather()
        }
    }

    @Test func `getWeather throws on HTTP 500`() async throws {
        dataLoader.mock(data: Data(), statusCode: 500, path: "/api/v2/regions/\(regionID)/weather")

        await #expect(throws: APIError.serverUnavailable) {
            _ = try await service.getWeather()
        }
    }

    @Test func `getWeather throws on decoding failure`() async throws {
        dataLoader.mock(data: "invalid json".data(using: .utf8)!, statusCode: 200, path: "/api/v2/regions/\(regionID)/weather")

        await #expect(throws: DecodingError.self) {
            _ = try await service.getWeather()
        }
    }

    // MARK: - postAlarm Tests

    @Test func `postAlarm with ArrivalDeparture returns alarm URL`() async throws {
        let arrivalDeparture = try Fixtures.arrivalDeparture(
            stopID: "1_12345",
            tripID: "trip_1",
            vehicleID: "veh_1",
            stopSequence: 5
        )
        let alarmResponse = """
        {"url": "https://alerts.example.com/regions/1/alarms/1234567890"}
        """
        dataLoader.mock(data: alarmResponse.data(using: .utf8)!, statusCode: 201, path: "/api/v2/regions/\(regionID)/alarms")

        let alarm = try await service.postAlarm(minutesBefore: 5, arrivalDeparture: arrivalDeparture, userPushID: "push_123")

        #expect(alarm.url.absoluteString == "https://alerts.example.com/regions/1/alarms/1234567890")

        let request = try #require(dataLoader.lastRequest)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/v2/regions/1/alarms")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["minutesBefore"] as? Int == 5)
        #expect(body["userPushID"] as? String == "push_123")
        #expect(body["stopID"] as? String == "1_12345")
        #expect(body["tripID"] as? String == "trip_1")
        #expect(body["vehicleID"] as? String == "veh_1")
        #expect(body["stopSequence"] as? Int == 5)
    }

    @Test func `postAlarm with direct parameters returns alarm URL`() async throws {
        let alarmResponse = """
        {"url": "https://alerts.example.com/regions/1/alarms/9876543210"}
        """
        dataLoader.mock(data: alarmResponse.data(using: .utf8)!, statusCode: 201, path: "/api/v2/regions/\(regionID)/alarms")

        let alarm = try await service.postAlarm(
            minutesBefore: 10,
            stopID: "1_99999",
            tripID: "trip_2",
            vehicleID: "veh_2",
            stopSequence: 3,
            userPushID: "push_456"
        )

        #expect(alarm.url.absoluteString == "https://alerts.example.com/regions/1/alarms/9876543210")

        let request = try #require(dataLoader.lastRequest)
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["minutesBefore"] as? Int == 10)
        #expect(body["userPushID"] as? String == "push_456")
        #expect(body["stopID"] as? String == "1_99999")
        #expect(body["tripID"] as? String == "trip_2")
        #expect(body["vehicleID"] as? String == "veh_2")
        #expect(body["stopSequence"] as? Int == 3)
    }

    @Test func `postAlarm throws on HTTP 400`() async throws {
        let arrivalDeparture = try Fixtures.arrivalDeparture(
            stopID: "1_12345",
            tripID: "trip_1",
            vehicleID: "veh_1",
            stopSequence: 5
        )
        dataLoader.mock(data: Data(), statusCode: 400, path: "/api/v2/regions/\(regionID)/alarms")

        await #expect(throws: APIError.requestFailure) {
            _ = try await service.postAlarm(minutesBefore: 5, arrivalDeparture: arrivalDeparture, userPushID: "push_123")
        }
    }

    @Test func `postAlarm throws on HTTP 401`() async throws {
        let arrivalDeparture = try Fixtures.arrivalDeparture(
            stopID: "1_12345",
            tripID: "trip_1",
            vehicleID: "veh_1",
            stopSequence: 5
        )
        dataLoader.mock(data: Data(), statusCode: 401, path: "/api/v2/regions/\(regionID)/alarms")

        await #expect(throws: APIError.requestFailure) {
            _ = try await service.postAlarm(minutesBefore: 5, arrivalDeparture: arrivalDeparture, userPushID: "push_123")
        }
    }

    // MARK: - deleteAlarm Tests

    @Test func `deleteAlarm succeeds on HTTP 204`() async throws {
        dataLoader.mock(data: Data(), statusCode: 204, path: "/api/v2/regions/\(regionID)/alarms/alarm_123")

        try await service.deleteAlarm(alarmID: "alarm_123")

        let request = try #require(dataLoader.lastRequest)
        #expect(request.httpMethod == "DELETE")
        #expect(request.url?.path == "/api/v2/regions/1/alarms/alarm_123")
    }

    @Test func `deleteAlarm throws on HTTP 404`() async throws {
        dataLoader.mock(data: Data(), statusCode: 404, path: "/api/v2/regions/\(regionID)/alarms/alarm_123")

        await #expect(throws: APIError.requestNotFound) {
            try await service.deleteAlarm(alarmID: "alarm_123")
        }
    }

    // MARK: - postGhostBusReport Tests

    @Test func `postGhostBusReport succeeds on HTTP 201`() async throws {
        dataLoader.mock(data: Data(), statusCode: 201, path: "/api/v2/regions/\(regionID)/ghost-bus-reports")

        try await service.postGhostBusReport(
            stopID: "1_12345",
            routeID: "1_100002",
            vehicleID: "veh_1",
            tripID: "trip_1",
            scheduledTime: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let request = try #require(dataLoader.lastRequest)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/v2/regions/1/ghost-bus-reports")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["stopID"] as? String == "1_12345")
        #expect(body["routeID"] as? String == "1_100002")
        #expect(body["vehicleID"] as? String == "veh_1")
        #expect(body["tripID"] as? String == "trip_1")
    }

    @Test func `postGhostBusReport throws on HTTP 500`() async throws {
        dataLoader.mock(data: Data(), statusCode: 500, path: "/api/v2/regions/\(regionID)/ghost-bus-reports")

        await #expect(throws: APIError.serverUnavailable) {
            try await service.postGhostBusReport(
                stopID: "1_12345",
                routeID: "1_100002",
                vehicleID: "veh_1",
                tripID: "trip_1",
                scheduledTime: Date()
            )
        }
    }

    // MARK: - postCreatePaymentIntent Tests

    @Test func `postCreatePaymentIntent returns client secret`() async throws {
        let paymentResponse = """
        {"clientSecret": "pi_123_secret_abc", "paymentIntentID": "pi_123"}
        """
        dataLoader.mock(data: paymentResponse.data(using: .utf8)!, statusCode: 200, path: "/api/v2/regions/\(regionID)/payment-intents")

        let result = try await service.postCreatePaymentIntent(amount: 500, currency: "usd", metadata: ["donation": "true"])

        #expect(result.clientSecret == "pi_123_secret_abc")
        #expect(result.paymentIntentID == "pi_123")

        let request = try #require(dataLoader.lastRequest)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/v2/regions/1/payment-intents")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        #expect(body["amount"] as? Int == 500)
        #expect(body["currency"] as? String == "usd")
        #expect((body["metadata"] as? [String: String])?["donation"] == "true")
    }

    @Test func `postCreatePaymentIntent throws on HTTP 402`() async throws {
        dataLoader.mock(data: Data(), statusCode: 402, path: "/api/v2/regions/\(regionID)/payment-intents")

        await #expect(throws: APIError.requestFailure) {
            _ = try await service.postCreatePaymentIntent(amount: 500, currency: "usd", metadata: [:])
        }
    }

    // MARK: - shouldDisplayRegionalTestAlerts Tests

    @Test func `shouldDisplayRegionalTestAlerts returns true when enabled`() async throws {
        let response = """
        {"enabled": true, "message": "Test alerts active"}
        """
        dataLoader.mock(data: response.data(using: .utf8)!, statusCode: 200, path: "/api/v2/regions/\(regionID)/test-alerts")

        let enabled = try await service.shouldDisplayRegionalTestAlerts()

        #expect(enabled == true)
    }

    @Test func `shouldDisplayRegionalTestAlerts returns false when disabled`() async throws {
        let response = """
        {"enabled": false}
        """
        dataLoader.mock(data: response.data(using: .utf8)!, statusCode: 200, path: "/api/v2/regions/\(regionID)/test-alerts")

        let enabled = try await service.shouldDisplayRegionalTestAlerts()

        #expect(enabled == false)
    }

    @Test func `shouldDisplayRegionalTestAlerts defaults to false on error`() async throws {
        dataLoader.mock(data: Data(), statusCode: 500, path: "/api/v2/regions/\(regionID)/test-alerts")

        let enabled = try await service.shouldDisplayRegionalTestAlerts()

        #expect(enabled == false)
    }

    // MARK: - Region ID Validation Tests

    @Test func `All endpoints include correct region ID in path`() async throws {
        let endpoints: [(String, () async throws -> Void)] = [
            ("weather", { _ = try await service.getWeather() }),
            ("alarms POST", { _ = try await service.postAlarm(minutesBefore: 5, stopID: "1_1", tripID: "t", vehicleID: "v", stopSequence: 1, userPushID: "p") }),
            ("alarms DELETE", { try await service.deleteAlarm(alarmID: "a") }),
            ("ghost-bus", { try await service.postGhostBusReport(stopID: "1", routeID: "r", vehicleID: "v", tripID: "t", scheduledTime: Date()) }),
            ("payment-intents", { _ = try await service.postCreatePaymentIntent(amount: 100, currency: "usd", metadata: [:]) }),
            ("test-alerts", { _ = try await service.shouldDisplayRegionalTestAlerts() })
        ]

        for (name, call) in endpoints {
            dataLoader = MockDataLoader(testName: "ObacoAPIServiceTests-\(name)")
            let config = ObacoAPIService.Configuration(regionID: regionID, apiKey: testAPIKey, appVersion: testAppVersion, uuid: testUUID)
            service = ObacoAPIService(configuration: config, dataLoader: dataLoader)

            // Mock success for all
            dataLoader.mock(data: "{}".data(using: .utf8)!, statusCode: 200)

            try await call()

            let request = try #require(dataLoader.lastRequest)
            #expect(request.url?.path.hasPrefix("/api/v2/regions/\(regionID)/") == true, "\(name) should have region ID in path")
        }
    }

    // MARK: - Authorization Header Tests

    @Test func `All requests include Authorization header`() async throws {
        dataLoader.mock(data: "{}".data(using: .utf8)!, statusCode: 200)

        _ = try await service.getWeather()

        let request = try #require(dataLoader.lastRequest)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testAPIKey)")
    }

    // MARK: - User-Agent Tests

    @Test func `All requests include User-Agent with app version`() async throws {
        dataLoader.mock(data: "{}".data(using: .utf8)!, statusCode: 200)

        _ = try await service.getWeather()

        let request = try #require(dataLoader.lastRequest)
        let userAgent = try #require(request.value(forHTTPHeaderField: "User-Agent"))
        #expect(userAgent.contains(testAppVersion))
    }

    // MARK: - Network Error Tests

    @Test func `getWeather throws on network failure`() async throws {
        dataLoader.mock(error: URLError(.notConnectedToInternet), path: "/api/v2/regions/\(regionID)/weather")

        await #expect(throws: URLError.self) {
            _ = try await service.getWeather()
        }
    }

    @Test func `getWeather throws on timeout`() async throws {
        dataLoader.mock(error: URLError(.timedOut), path: "/api/v2/regions/\(regionID)/weather")

        await #expect(throws: URLError.self) {
            _ = try await service.getWeather()
        }
    }

    // MARK: - Cancellation Tests

    @Test func `Cancellable requests can be cancelled`() async throws {
        let gate = GatedDataLoader()
        let config = ObacoAPIService.Configuration(
            regionID: regionID,
            apiKey: testAPIKey,
            appVersion: testAppVersion,
            uuid: testUUID
        )
        let cancellableService = ObacoAPIService(configuration: config, dataLoader: gate)

        let task = Task {
            try await cancellableService.getWeather()
        }

        await gate.waitUntilFetching()
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}