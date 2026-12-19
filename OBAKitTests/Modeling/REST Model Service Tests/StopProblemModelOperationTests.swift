//
//  StopProblemModelOperationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
import CoreLocation
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_cast

@Suite(.serialized)
final class StopProblemModelOperationTests: OBATestCase {
    let stopID = "1_1234"
    let comment = "comment comment comment"
    let location = CLLocation(latitude: 47.1, longitude: -122.1)
    lazy var expectedParams = [
        "code": StopProblemCode.locationWrong.APIStringValue,
        "userComment": comment,
        "userLat": "47.1",
        "userLon": "-122.1"
    ]

    @Test func `Successful request`() async throws {
        let dataLoader = (restService.dataLoader as! MockDataLoader)

        // Hoisted: the matcher is @Sendable, so it must not capture `self` — the
        // suite is main-actor isolated and `expectedParams` with it.
        let expectedParams = self.expectedParams
        dataLoader.mock(data: Fixtures.loadData(file: "report_stop_problem.json")) { request -> Bool in
            let url = request.url!
            return url.absoluteString.starts(with: "https://www.example.com/api/where/report-problem-with-stop/1_1234.json")
            && url.containsQueryParams(expectedParams)
        }

        let report = RESTAPIService.StopProblemReport(stopID: stopID, code: .locationWrong, comment: comment, location: location)
        let response = try await restService.getStopProblem(report: report)
        #expect(response.code == 200)
    }

    // MARK: - Retries

    /// The server may have filed a report whose reply failed, so the report goes
    /// out once, even from a service that retries reads (#1727).
    @Test func `A stop problem report that gets a 500 is sent once`() async {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Data("{}".utf8), statusCode: 500) { _ in true }
        let service = buildRESTService(dataLoader: dataLoader, retryPolicy: .standard)

        await #expect(throws: APIError.self) {
            _ = try await service.getStopProblem(report: RESTAPIService.StopProblemReport(stopID: self.stopID, code: .locationWrong))
        }
        #expect(dataLoader.recordedRequests.count == 1)
    }

    @Test func `A stop problem report that times out is sent once`() async {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.timedOut)) { _ in true })
        let service = buildRESTService(dataLoader: dataLoader, retryPolicy: .standard)

        await #expect(throws: URLError.self) {
            _ = try await service.getStopProblem(report: RESTAPIService.StopProblemReport(stopID: self.stopID, code: .locationWrong))
        }
        #expect(dataLoader.recordedRequests.count == 1)
    }

    /// The control for the report tests: the same 500 on a read from the same
    /// kind of service is tried three times.
    @Test func `A stop lookup that gets a 500 is tried three times`() async {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Data("{}".utf8), statusCode: 500) { _ in true }
        let service = buildRESTService(dataLoader: dataLoader, retryPolicy: .standard)

        await #expect(throws: APIError.self) {
            _ = try await service.getStop(id: self.stopID)
        }
        #expect(dataLoader.recordedRequests.count == 3)
    }
}
