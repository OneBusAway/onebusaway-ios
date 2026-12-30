//
//  PushRegistrationManagerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UserNotifications
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `PushRegistrationManager` (issue #1204): keeping the device's APNs token
/// registered with the current region's OBACloud server — deduplicated, daily-refreshed,
/// and gated on notification authorization.
@MainActor
@Suite(.serialized)
final class PushRegistrationManagerTests: OBATestCase {

    /// Mutable state shared with the manager's injected closures. `@unchecked Sendable`
    /// because tests mutate it only between awaited calls.
    private final class Controls: @unchecked Sendable {
        var authorizationStatus: UNAuthorizationStatus = .authorized
        var locale = "en-US"
        var testDevice = false
        var testDeviceDescription: String?
        var currentRegionID: Int? = 1
        var now = Date(timeIntervalSince1970: 1_752_800_000)
        var remoteRegistrationRequests = 0
        /// When true, the next auth-status check parks on `authGate` until the test resumes it —
        /// lets the coalescing test hold a registration mid-flight deterministically.
        var holdNextAuthCheck = false
        var authGate: CheckedContinuation<Void, Never>?
        var reportedErrors: [Error] = []
    }

    private var controls: Controls!
    private var dataLoader: MockDataLoader!
    private var currentService: ObacoAPIService?
    private var defaults: UserDefaults!

    override init() async throws {
        try await super.init()

        controls = Controls()
        dataLoader = MockDataLoader(testName: name)
        currentService = buildObacoService(dataLoader: dataLoader)
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    /// Mocks the `POST /push_registrations` response. Installed per-test rather than in
    /// `init()` because `MockDataLoader` matching is first-added-wins and the
    /// failure-handling test needs a non-204 answer.
    private func mockRegistrationResponse(statusCode: Int = 204) {
        dataLoader.mock(data: Data(), statusCode: statusCode) { request in
            request.httpMethod == "POST" && (request.url?.path.hasSuffix("/push_registrations") ?? false)
        }
    }

    /// Captures the body of the request the service actually put on the wire, so the
    /// downgrade/description tests can inspect what was (or wasn't) sent, not just how many
    /// times it was sent.
    private final class RequestCapture: @unchecked Sendable {
        nonisolated(unsafe) var bodies: [String] = []
    }

    private func mockRegistrationResponseCapturingBody(statusCode: Int = 204) -> RequestCapture {
        let capture = RequestCapture()
        dataLoader.mock(data: Data(), statusCode: statusCode) { request in
            guard request.httpMethod == "POST", request.url?.path.hasSuffix("/push_registrations") ?? false else {
                return false
            }
            if let body = request.httpBody.flatMap({ String(data: $0, encoding: .utf8) }) {
                capture.bodies.append(body)
            }
            return true
        }
        return capture
    }

    private func makeManager() -> PushRegistrationManager {
        let controls = self.controls!
        return PushRegistrationManager(
            obacoServiceProvider: { [weak self] in self?.currentService },
            userDefaults: defaults,
            testDeviceProvider: { controls.testDevice },
            testDeviceDescriptionProvider: { controls.testDeviceDescription },
            currentRegionIdentifierProvider: { controls.currentRegionID },
            // Explicitly `@MainActor`: unlike the other providers, which inherit
            // the manager's isolation, AuthorizationStatusProvider is declared
            // `@Sendable`, so this closure is nonisolated by default and could
            // not touch main-actor-isolated `Controls`.
            authorizationStatusProvider: { @MainActor in
                if controls.holdNextAuthCheck {
                    controls.holdNextAuthCheck = false
                    await withCheckedContinuation { controls.authGate = $0 }
                }
                return controls.authorizationStatus
            },
            localeProvider: { controls.locale },
            dateProvider: { controls.now },
            requestRemoteNotificationsRegistration: { controls.remoteRegistrationRequests += 1 },
            errorReporter: { controls.reportedErrors.append($0) }
        )
    }

    private var registrationRequestCount: Int {
        dataLoader.recordedRequestURLs.filter { $0.path.hasSuffix("/push_registrations") }.count
    }

    // MARK: - Region change helpers

    private func mockRemovalResponse(statusCode: Int = 204) {
        dataLoader.mock(data: Data(), statusCode: statusCode) { request in
            request.httpMethod == "DELETE" && (request.url?.path.hasSuffix("/push_registrations") ?? false)
        }
    }

    /// Same host as `buildObacoService`, another region, like the service `CoreApplication`
    /// builds after a switch.
    private func makeService(regionID: Int, dataLoader: URLDataLoader? = nil) -> ObacoAPIService {
        let config = APIServiceConfiguration(baseURL: obacoURL, apiKey: apiKey, uuid: uuid, appVersion: appVersion, regionIdentifier: regionID)
        return ObacoAPIService(regionID: regionID, delegate: nil, configuration: config, dataLoader: dataLoader ?? self.dataLoader)
    }

    /// In the order `Application` sees a switch: `RegionsService` stores the new region,
    /// `willUpdateToRegion` hands over the old service, then a new one replaces it.
    private func switchRegion(_ manager: PushRegistrationManager, to regionID: Int, service: ObacoAPIService?) {
        controls.currentRegionID = regionID
        manager.regionWillChange(to: regionID, leaving: currentService)
        currentService = service
    }

    /// The push registration calls that reached the server, in order, as "POST 1" or
    /// "DELETE 2" (method and region).
    private var registrationCalls: [String] {
        dataLoader.recordedRequests.compactMap { request in
            guard let url = request.url, url.path.hasSuffix("/push_registrations") else { return nil }
            return "\(request.httpMethod ?? "GET") \(url.pathComponents.dropLast().last ?? "?")"
        }
    }

    // MARK: - Registration

    @Test func `Register if needed posts token once`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 1)

        // Nothing changed: an immediate second call must not hit the network again.
        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 1)
    }

    @Test func `Register if needed without token does nothing`() async {
        let manager = makeManager()
        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 0)
    }

    @Test func `Register if needed without authorization does nothing`() async {
        controls.authorizationStatus = .denied
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 0)
    }

    /// Provisionally-authorized users receive quiet notifications — they count as opted in.
    @Test func `Register if needed registers with provisional authorization`() async {
        controls.authorizationStatus = .provisional
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 1)
    }

    /// `CoreApplication.refreshObacoService()` leaves the previous region's service in place
    /// when the user switches to a region without a sidecar — never register against a region
    /// the user has left.
    @Test func `Register if needed skips when obaco service region is stale`() async {
        controls.currentRegionID = 99
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 0)
    }

    @Test func `Register if needed without obaco service does nothing`() async {
        currentService = nil
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 0)
    }

    // MARK: - Re-registration triggers

    @Test func `Register if needed reposts when token rotates`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        manager.updateDeviceToken("cafed00d")
        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 2)
    }

    @Test func `Register if needed reposts when locale changes`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        controls.locale = "es-MX"
        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 2)
    }

    @Test func `Register if needed reposts when test device flag changes`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        // Setting `testDevice` alone doesn't change the wire value — without a description
        // the candidate downgrades to a regular device, same as before. Naming the device is
        // what actually flips `test_device` on the wire.
        controls.testDevice = true
        controls.testDeviceDescription = "Aarons iPhone"
        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 2)
    }

    /// The server rejects `test_device=true` without a `description` — a test device that
    /// hasn't been named yet must register as a regular device rather than POST a
    /// guaranteed 422.
    @Test func `Register if needed downgrades test device without description`() async throws {
        let capture = mockRegistrationResponseCapturingBody()
        controls.testDevice = true
        controls.testDeviceDescription = nil
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 1)
        let body = try #require(capture.bodies.first)
        #expect(capture.bodies.count == 1)
        #expect(body.contains("test_device=false"), "Body: \(body)")
        #expect(!body.contains("description="), "Body: \(body)")
    }

    /// A changed description is a real change to the wire payload (it identifies the device
    /// to admins), so it must trigger a re-POST even though token/region/locale/testDevice
    /// are unchanged.
    @Test func `Register if needed reposts when description changes`() async {
        mockRegistrationResponse()
        controls.testDevice = true
        controls.testDeviceDescription = "A"
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        controls.testDeviceDescription = "B"
        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 2)
    }

    @Test func `Register if needed reposts when region changes`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 1)

        // Same host, different region — mirrors CoreApplication rebuilding obacoService
        // after a region switch.
        let config = APIServiceConfiguration(baseURL: obacoURL, apiKey: apiKey, uuid: uuid, appVersion: appVersion, regionIdentifier: 2)
        currentService = ObacoAPIService(regionID: 2, delegate: nil, configuration: config, dataLoader: dataLoader)
        controls.currentRegionID = 2

        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 2)
        #expect(dataLoader.recordedRequestURLs.contains { $0.path.hasSuffix("/regions/2/push_registrations") })
    }

    /// The server prunes tokens it hasn't seen recently; an unchanged registration is
    /// therefore re-POSTed once its age exceeds the refresh interval.
    @Test func `Register if needed reposts when stale`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        controls.now = controls.now.addingTimeInterval(PushRegistrationManager.refreshInterval + 60)
        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 2)
    }

    /// Dedupe state persists across manager instances (i.e., app launches).
    @Test func `Register if needed dedupe survives relaunch`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        let relaunched = makeManager()
        relaunched.updateDeviceToken("01abff007f")
        await relaunched.registerIfNeeded()

        #expect(registrationRequestCount == 1)
    }

    // MARK: - Failure handling

    /// A failed POST must not be recorded as a successful registration — the next call retries.
    @Test func `Register if needed does not persist on server error`() async {
        mockRegistrationResponse(statusCode: 422)

        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()
        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 2, "Expected a retry because the first POST failed")
    }

    // MARK: - Coalescing

    /// On the first foreground after a permission grant, the becomeActive trigger and the
    /// APNs token callback can both call `registerIfNeeded()` before either finishes — the
    /// second caller must coalesce into the first instead of double-POSTing.
    @Test func `Register if needed coalesces concurrent calls`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        // Hold the first registration at its auth check, mid-flight.
        controls.holdNextAuthCheck = true
        let first = Task { await manager.registerIfNeeded() }
        while controls.authGate == nil { await Task.yield() }

        // A second trigger arrives while the first is parked: it must return immediately
        // after handing its work to the in-flight pass.
        await manager.registerIfNeeded()

        controls.authGate?.resume()
        controls.authGate = nil
        _ = await first.value

        #expect(registrationRequestCount == 1)
    }

    // MARK: - refreshRegistration

    @Test func `Refresh registration requests APNs registration when authorized`() async {
        let manager = makeManager()
        await manager.refreshRegistration()
        #expect(controls.remoteRegistrationRequests == 1)
    }

    @Test func `Refresh registration skips APNs registration when denied`() async {
        controls.authorizationStatus = .denied
        let manager = makeManager()
        await manager.refreshRegistration()
        #expect(controls.remoteRegistrationRequests == 0)
        #expect(registrationRequestCount == 0)
    }

    /// The foreground refresh must POST the already-known token itself — APNs is not
    /// guaranteed to re-deliver a token callback, so this is what keeps `last_seen_at` fresh.
    @Test func `Refresh registration posts already known token`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.refreshRegistration()

        #expect(registrationRequestCount == 1)
    }

    /// A token that rotates while a registration is in flight must be registered by the
    /// coalescing loop's follow-up pass — and recorded, so it isn't re-POSTed again.
    @Test func `Register if needed registers rotated token arriving mid flight`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        controls.holdNextAuthCheck = true
        let first = Task { await manager.registerIfNeeded() }
        while controls.authGate == nil { await Task.yield() }

        manager.updateDeviceToken("cafed00d")
        await manager.registerIfNeeded()

        controls.authGate?.resume()
        controls.authGate = nil
        _ = await first.value

        #expect(registrationRequestCount == 2, "Expected the follow-up pass to register the rotated token")

        await manager.registerIfNeeded()
        #expect(registrationRequestCount == 2, "Expected the rotated token to be recorded as registered")
    }

    /// Corrupted persisted state must degrade to "never registered", not crash or skip.
    @Test func `Register if needed recovers from corrupted persisted state`() async {
        defaults.set("not a plist blob", forKey: PushRegistrationManager.lastRegistrationUserDefaultsKey)
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 1)
    }

    @Test func `Update device token ignores empty token`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("")

        await manager.registerIfNeeded()

        #expect(registrationRequestCount == 0)
    }

    // MARK: - Region change

    @Test func `Switching regions deletes the token from the old region and registers with the new one`() async throws {
        mockRegistrationResponse()
        mockRemovalResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        switchRegion(manager, to: 2, service: makeService(regionID: 2))
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "DELETE 1", "POST 2"])
        let delete = try #require(dataLoader.recordedRequests.first { $0.httpMethod == "DELETE" }?.url)
        let token = URLComponents(url: delete, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "token" }?.value
        #expect(token == "01abff007f")
    }

    @Test func `Switching regions before a token exists sends nothing`() async {
        let manager = makeManager()

        switchRegion(manager, to: 2, service: makeService(regionID: 2))
        await manager.registerIfNeeded()

        #expect(registrationCalls.isEmpty)
    }

    /// Denied authorization keeps the known token from ever being registered, so the
    /// region left has nothing to delete.
    @Test func `Switching regions without a registration sends no delete`() async {
        mockRegistrationResponse()
        controls.authorizationStatus = .denied
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        switchRegion(manager, to: 2, service: makeService(regionID: 2))
        controls.authorizationStatus = .authorized
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 2"])
    }

    @Test func `Leaving a region without an Obaco service sends no delete`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        currentService = nil
        switchRegion(manager, to: 2, service: makeService(regionID: 2))
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "POST 2"])
    }

    /// Saving an edit to the current custom region sends the region-change callbacks with
    /// the same region: no DELETE, and the registration still dedupes.
    @Test func `Saving the current region again sends nothing`() async {
        mockRegistrationResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        switchRegion(manager, to: 1, service: makeService(regionID: 1))
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1"])
    }

    /// 404 means the server no longer has the token; anything else is logged. Either way the
    /// DELETE is never retried and the new region still registers.
    @Test(arguments: [404, 500])
    func `A failed delete is dropped and the new region still registers`(statusCode: Int) async {
        mockRegistrationResponse()
        mockRemovalResponse(statusCode: statusCode)
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        switchRegion(manager, to: 2, service: makeService(regionID: 2))
        await manager.registerIfNeeded()
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "DELETE 1", "POST 2"])
        #expect(controls.reportedErrors.isEmpty)
    }

    /// The DELETE removed the registration there, so the 24-hour dedupe must not skip it.
    /// The region in between has no sidecar, so no other registration replaces the record.
    @Test func `Switching back registers again however recent the last registration there`() async {
        mockRegistrationResponse()
        mockRemovalResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        switchRegion(manager, to: 2, service: nil)
        await manager.registerIfNeeded()
        switchRegion(manager, to: 1, service: makeService(regionID: 1))
        await manager.registerIfNeeded()
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "DELETE 1", "POST 1"])
    }

    @Test func `Switching between two sidecar regions and back deletes from each one left`() async {
        mockRegistrationResponse()
        mockRemovalResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        switchRegion(manager, to: 2, service: makeService(regionID: 2))
        await manager.registerIfNeeded()
        switchRegion(manager, to: 1, service: makeService(regionID: 1))
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "DELETE 1", "POST 2", "DELETE 2", "POST 1"])
    }

    /// A switch there and back before any pass runs: the region the rider is in keeps its
    /// registration.
    @Test func `Switching away and straight back sends no delete`() async {
        mockRegistrationResponse()
        mockRemovalResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        switchRegion(manager, to: 2, service: makeService(regionID: 2))
        switchRegion(manager, to: 1, service: makeService(regionID: 1))
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "POST 1"])
    }

    /// Switching back while the DELETE is on the wire: the new POST there has to wait for
    /// it, or the DELETE could land last and leave the rider unregistered.
    @Test(.timeLimit(.minutes(1)))
    func `Switching back while the delete is in flight registers again after it`() async {
        mockRegistrationResponse()
        mockRemovalResponse()
        let gate = GatedDataLoader(dataLoader) { $0.httpMethod == "DELETE" }
        currentService = makeService(regionID: 1, dataLoader: gate)
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        switchRegion(manager, to: 2, service: makeService(regionID: 2, dataLoader: gate))
        let pass = Task { await manager.registerIfNeeded() }
        await gate.waitForRequest()

        switchRegion(manager, to: 1, service: makeService(regionID: 1, dataLoader: gate))
        await manager.registerIfNeeded()
        #expect(registrationCalls == ["POST 1"], "Nothing may reach the server while the DELETE is held")

        gate.releaseRequest()
        await pass.value
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "DELETE 1", "POST 1"])
    }

    /// The daily refresh POST is on the wire when the rider switches away and back. The
    /// DELETE queued by the first switch must not follow that POST, or the region would end
    /// unregistered while the dedupe believes otherwise.
    @Test(.timeLimit(.minutes(1)))
    func `Switching away and back during a refresh keeps the registration`() async {
        mockRegistrationResponse()
        mockRemovalResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")
        await manager.registerIfNeeded()

        controls.now = controls.now.addingTimeInterval(PushRegistrationManager.refreshInterval + 60)
        let gate = GatedDataLoader(dataLoader) { $0.httpMethod == "POST" }
        currentService = makeService(regionID: 1, dataLoader: gate)
        let pass = Task { await manager.registerIfNeeded() }
        await gate.waitForRequest()

        switchRegion(manager, to: 2, service: makeService(regionID: 2, dataLoader: gate))
        switchRegion(manager, to: 1, service: makeService(regionID: 1, dataLoader: gate))
        await manager.registerIfNeeded()
        gate.releaseRequest()
        await pass.value
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "POST 1"])
    }

    /// The first POST is on the wire when the rider switches away, too early for the switch
    /// to see a registration to remove.
    @Test(.timeLimit(.minutes(1)))
    func `A registration that lands after the rider left is deleted`() async {
        mockRegistrationResponse()
        mockRemovalResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        let gate = GatedDataLoader(dataLoader) { $0.httpMethod == "POST" }
        currentService = makeService(regionID: 1, dataLoader: gate)
        let pass = Task { await manager.registerIfNeeded() }
        await gate.waitForRequest()

        switchRegion(manager, to: 2, service: makeService(regionID: 2, dataLoader: gate))
        await manager.registerIfNeeded()
        gate.releaseRequest()
        await pass.value

        #expect(registrationCalls == ["POST 1", "DELETE 1", "POST 2"])
    }

    /// Even when no second `registerIfNeeded()` arrives before the in-flight POST finishes,
    /// queueing a removal for the departed region must schedule another pass so the DELETE
    /// is sent immediately rather than stranded until a future trigger.
    @Test(.timeLimit(.minutes(1)))
    func `A mid-flight region switch sends delete without waiting for another trigger`() async {
        mockRegistrationResponse()
        mockRemovalResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        let gate = GatedDataLoader(dataLoader) { $0.httpMethod == "POST" }
        currentService = makeService(regionID: 1, dataLoader: gate)
        let pass = Task { await manager.registerIfNeeded() }
        await gate.waitForRequest()

        switchRegion(manager, to: 2, service: makeService(regionID: 2, dataLoader: gate))
        gate.releaseRequest()
        await pass.value

        #expect(registrationCalls == ["POST 1", "DELETE 1", "POST 2"])
    }

    /// Clearing the active region to `nil` (e.g. deleting a custom region) while a POST is
    /// in flight must delete that registration and not persist it in dedupe state.
    @Test(.timeLimit(.minutes(1)))
    func `Clearing the region to nil mid-POST deletes the registration and does not persist it`() async {
        mockRegistrationResponse()
        mockRemovalResponse()
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        let gate = GatedDataLoader(dataLoader) { $0.httpMethod == "POST" }
        currentService = makeService(regionID: 1, dataLoader: gate)
        let pass = Task { await manager.registerIfNeeded() }
        await gate.waitForRequest()

        controls.currentRegionID = nil
        currentService = nil
        gate.releaseRequest()
        await pass.value

        #expect(registrationCalls == ["POST 1", "DELETE 1"])

        // Returning to region 1 must re-register rather than deduping against the cleared region.
        controls.currentRegionID = 1
        currentService = makeService(regionID: 1)
        await manager.registerIfNeeded()

        #expect(registrationCalls == ["POST 1", "DELETE 1", "POST 1"])
    }

    /// Server rejections reach the injected error reporter (Crashlytics in production);
    /// registrations are the server's only audience source, so fleet-wide failures must
    /// be observable somewhere.
    @Test func `Register if needed reports server rejections to error reporter`() async {
        mockRegistrationResponse(statusCode: 422)
        let manager = makeManager()
        manager.updateDeviceToken("01abff007f")

        await manager.registerIfNeeded()

        #expect(controls.reportedErrors.count == 1)
    }
}
