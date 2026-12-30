//
//  WatchSessionBridgeTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import Testing
import WatchConnectivity
@testable import OBAKitCore

@Suite(.serialized)
struct WatchSessionBridgeTests {

    private func makePayload(
        name: String,
        sequenceNumber: Int64 = 0,
        epoch: UUID? = nil
    ) throws -> WatchSyncPayload {
        let bookmark = WatchBookmark(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            name: name,
            regionIdentifier: 1,
            stopID: "stop_\(name)",
            stopName: "Stop \(name)",
            latitude: 47.6,
            longitude: -122.3,
            isFavorite: false
        )
        return try WatchSyncPayload(
            schemaVersion: 1,
            sequenceNumber: sequenceNumber,
            epoch: epoch,
            bookmarks: [bookmark],
            groups: [],
            region: nil
        )
    }

    @Test func `Calling delegate callback from background thread does not trap`() async throws {
        let bridge = WatchSessionBridge()
        let payload = try makePayload(name: "BackgroundTest")
        let data = try payload.encodeToBinaryPlist()

        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                if WCSession.isSupported() {
                    bridge.session(WCSession.default, didReceiveApplicationContext: ["payload": data])
                }
                continuation.resume()
            }
        }
    }

    @Test func `Stream delivers incoming payloads in FIFO order`() async throws {
        let bridge = WatchSessionBridge()
        let payloadA = try makePayload(name: "PayloadA")
        let payloadB = try makePayload(name: "PayloadB")
        let dataA = try payloadA.encodeToBinaryPlist()
        let dataB = try payloadB.encodeToBinaryPlist()

        guard WCSession.isSupported() else {
            return
        }

        let session = WCSession.default

        bridge.session(session, didReceiveApplicationContext: ["payload": dataA])
        bridge.session(session, didReceiveApplicationContext: ["payload": dataB])

        var receivedNames: [String] = []
        var iterator = bridge.payloads.makeAsyncIterator()

        if let first = await iterator.next() {
            receivedNames.append(first.bookmarks.first?.name ?? "")
        }
        if let second = await iterator.next() {
            receivedNames.append(second.bookmarks.first?.name ?? "")
        }

        #expect(receivedNames == ["PayloadA", "PayloadB"])
    }

    @Test func `Bridge handles unsupported or inactive session safely`() throws {
        let bridge = WatchSessionBridge()
        let dummyPayload = try makePayload(name: "Dummy")
        #expect(throws: Never.self) {
            try bridge.send(payload: dummyPayload)
        }
    }

    @Test func `Session activation state transitions update connectionState and emit on stream`() async {
        let bridge = WatchSessionBridge()
        #expect(bridge.connectionState == WatchSessionConnectionState(activationStatus: .notActivated, isReachable: false))

        var iterator = bridge.connectionStates.makeAsyncIterator()

        bridge.handleActivationDidComplete(state: .activated, isReachable: true)
        let activated = await iterator.next()
        #expect(activated == WatchSessionConnectionState(activationStatus: .activated, isReachable: true))
        #expect(bridge.activationStatus == .activated)
        #expect(bridge.isReachable)

        bridge.handleActivationDidComplete(state: .inactive, isReachable: true)
        let inactive = await iterator.next()
        #expect(inactive == WatchSessionConnectionState(activationStatus: .inactive, isReachable: false))
        #expect(!bridge.isReachable)

        bridge.handleActivationDidComplete(state: .activated, isReachable: false)
        let reactivatedUnreachable = await iterator.next()
        #expect(reactivatedUnreachable == WatchSessionConnectionState(activationStatus: .activated, isReachable: false))
    }

    @Test func `Reachability toggle emits connection state changes and posts notification`() async {
        let bridge = WatchSessionBridge()
        bridge.handleActivationDidComplete(state: .activated, isReachable: false)

        let notificationCount = Mutex(0)
        let observer = NotificationCenter.default.addObserver(
            forName: .watchSessionStateDidChange,
            object: bridge,
            queue: nil
        ) { _ in
            notificationCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        var iterator = bridge.connectionStates.makeAsyncIterator()
        _ = await iterator.next() // drain initial activation state

        bridge.handleReachabilityChange(isReachable: true)
        let becameReachable = await iterator.next()
        #expect(becameReachable == WatchSessionConnectionState(activationStatus: .activated, isReachable: true))

        // Duplicate identical reachability update does not emit again.
        bridge.handleReachabilityChange(isReachable: true)

        bridge.handleReachabilityChange(isReachable: false)
        let becameUnreachable = await iterator.next()
        #expect(becameUnreachable == WatchSessionConnectionState(activationStatus: .activated, isReachable: false))

        #expect(notificationCount.withLock { $0 } == 2)
    }

    @Test func `Prolonged disconnection triggers companion payload refresh ping and emits request`() async {
        let clock = Mutex(Date(timeIntervalSince1970: 1_000))
        let sentMessages = Mutex<[[String: Bool]]>([])

        let bridge = WatchSessionBridge(
            prolongedDisconnectionInterval: 300,
            now: { clock.withLock { $0 } },
            messageSender: { message in
                sentMessages.withLock { $0.append(message) }
            }
        )

        bridge.handleActivationDidComplete(state: .activated, isReachable: true)

        // Brief disconnection (60s < 300s) should not ping companion.
        bridge.handleReachabilityChange(isReachable: false)
        clock.withLock { $0 = $0.addingTimeInterval(60) }
        bridge.handleReachabilityChange(isReachable: true)
        #expect(sentMessages.withLock { $0 }.isEmpty)

        // Prolonged disconnection (301s >= 300s) should ping companion.
        bridge.handleReachabilityChange(isReachable: false)
        clock.withLock { $0 = $0.addingTimeInterval(301) }
        bridge.handleReachabilityChange(isReachable: true)

        #expect(sentMessages.withLock { $0 } == [[WatchSessionBridge.payloadRefreshRequestMessageKey: true]])
    }

    @Test func `Reachability change while inactive keeps isReachable false and preserves prolonged disconnection refresh`() {
        let clock = Mutex(Date(timeIntervalSince1970: 1_000))
        let sentMessages = Mutex<[[String: Bool]]>([])

        let bridge = WatchSessionBridge(
            prolongedDisconnectionInterval: 300,
            now: { clock.withLock { $0 } },
            messageSender: { message in
                sentMessages.withLock { $0.append(message) }
            }
        )

        bridge.handleActivationDidComplete(state: .activated, isReachable: true)
        bridge.handleActivationDidComplete(state: .inactive, isReachable: false)

        let notificationCount = Mutex(0)
        let observer = NotificationCenter.default.addObserver(
            forName: .watchSessionStateDidChange,
            object: bridge,
            queue: nil
        ) { _ in
            notificationCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        clock.withLock { $0 = $0.addingTimeInterval(301) }

        // A reachability callback before activation finishes must not expose an
        // inactive-but-reachable state or wipe `disconnectedSince`.
        bridge.handleReachabilityChange(isReachable: true)
        #expect(!bridge.isReachable)
        #expect(bridge.connectionState == WatchSessionConnectionState(activationStatus: .inactive, isReachable: false))
        #expect(notificationCount.withLock { $0 } == 0)
        #expect(sentMessages.withLock { $0 }.isEmpty)

        // Once activation completes, the preserved prolonged disconnection must
        // still trigger the companion payload refresh ping.
        bridge.handleActivationDidComplete(state: .activated, isReachable: true)
        #expect(bridge.isReachable)
        #expect(sentMessages.withLock { $0 } == [[WatchSessionBridge.payloadRefreshRequestMessageKey: true]])
    }

    @Test func `Reachability change before activation does not mark bridge reachable`() {
        let bridge = WatchSessionBridge()
        bridge.handleReachabilityChange(isReachable: true)

        #expect(bridge.activationStatus == .notActivated)
        #expect(!bridge.isReachable)
        #expect(bridge.connectionState == WatchSessionConnectionState(activationStatus: .notActivated, isReachable: false))
    }

    @Test func `Incoming companion refresh message notifies the local sync sender`() async {
        let bridge = WatchSessionBridge()
        let notificationCount = Mutex(0)
        let observer = NotificationCenter.default.addObserver(
            forName: .watchSessionStateDidChange,
            object: bridge,
            queue: nil
        ) { _ in
            notificationCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        bridge.handleReceivedMessage([WatchSessionBridge.payloadRefreshRequestMessageKey: true])

        var iterator = bridge.companionPayloadRequests.makeAsyncIterator()
        let request = await iterator.next()
        #expect(request?.reason == .companionMessage)
        #expect(notificationCount.withLock { $0 } == 1)
    }

    @Test func `Duplicate and stale out-of-order payloads are filtered while newer payloads pass`() async throws {
        let bridge = WatchSessionBridge()
        let epoch1 = UUID()
        let epoch2 = UUID()

        let p1 = try makePayload(name: "StopOne", sequenceNumber: 2, epoch: epoch1)
        let p1Duplicate = try makePayload(name: "StopOne", sequenceNumber: 2, epoch: epoch1)
        let p1Older = try makePayload(name: "StopOld", sequenceNumber: 1, epoch: epoch1)
        let p2 = try makePayload(name: "StopTwo", sequenceNumber: 3, epoch: epoch1)
        let p3NewEpoch = try makePayload(name: "StopOne", sequenceNumber: 1, epoch: epoch2)

        bridge.handleReceivedApplicationContext(["payload": try p1.encodeToBinaryPlist()])
        bridge.handleReceivedApplicationContext(["payload": try p1Duplicate.encodeToBinaryPlist()])
        bridge.handleReceivedApplicationContext(["payload": try p1Older.encodeToBinaryPlist()])
        bridge.handleReceivedApplicationContext(["payload": try p2.encodeToBinaryPlist()])
        bridge.handleReceivedApplicationContext(["payload": try p3NewEpoch.encodeToBinaryPlist()])

        var iterator = bridge.payloads.makeAsyncIterator()
        var delivered: [(String, Int64)] = []
        for _ in 0..<3 {
            if let next = await iterator.next() {
                delivered.append((next.bookmarks.first?.name ?? "", next.sequenceNumber))
            }
        }

        #expect(delivered.count == 3)
        #expect(delivered[0] == ("StopOne", 2))
        #expect(delivered[1] == ("StopTwo", 3))
        #expect(delivered[2] == ("StopOne", 1))
    }
}
