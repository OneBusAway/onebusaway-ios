//
//  WatchSessionBridge.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import WatchConnectivity

public enum WatchSessionActivationStatus: Int, Sendable, Equatable {
    case notActivated = 0
    case inactive = 1
    case activated = 2

    init(_ state: WCSessionActivationState) {
        switch state {
        case .notActivated:
            self = .notActivated
        case .inactive:
            self = .inactive
        case .activated:
            self = .activated
        @unknown default:
            self = .notActivated
        }
    }
}

public struct WatchSessionConnectionState: Sendable, Equatable {
    public let activationStatus: WatchSessionActivationStatus
    public let isReachable: Bool

    public var isActivated: Bool {
        activationStatus == .activated
    }

    public init(activationStatus: WatchSessionActivationStatus, isReachable: Bool) {
        self.activationStatus = activationStatus
        self.isReachable = isReachable
    }
}

public struct CompanionPayloadRequest: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case prolongedDisconnection
        case companionMessage
        case manual
    }

    public let reason: Reason
    public let requestedAt: Date

    public init(reason: Reason, requestedAt: Date) {
        self.reason = reason
        self.requestedAt = requestedAt
    }
}

public final class WatchSessionBridge: NSObject, WCSessionDelegate, @unchecked Sendable {
    public static let shared = WatchSessionBridge()
    public static let payloadRefreshRequestMessageKey = "requestPayloadRefresh"
    public static let defaultProlongedDisconnectionInterval: TimeInterval = 300

    private struct State {
        var activationStatus: WatchSessionActivationStatus = .notActivated
        var isReachable = false
        var disconnectedSince: Date?
        var lastPayloadReceivedAt: Date?
        var lastDeliveredPayload: WatchSyncPayload?

        var connectionState: WatchSessionConnectionState {
            WatchSessionConnectionState(activationStatus: activationStatus, isReachable: isReachable)
        }
    }

    public let payloads: AsyncStream<WatchSyncPayload>
    public let connectionStates: AsyncStream<WatchSessionConnectionState>
    public let companionPayloadRequests: AsyncStream<CompanionPayloadRequest>

    private let payloadContinuation: AsyncStream<WatchSyncPayload>.Continuation
    private let connectionStateContinuation: AsyncStream<WatchSessionConnectionState>.Continuation
    private let companionPayloadRequestContinuation: AsyncStream<CompanionPayloadRequest>.Continuation
    private let state = Mutex(State())
    private let prolongedDisconnectionInterval: TimeInterval
    private let now: @Sendable () -> Date
    private let messageSender: (@Sendable ([String: Bool]) -> Void)?

    public var connectionState: WatchSessionConnectionState {
        state.withLock { $0.connectionState }
    }

    public var isReachable: Bool {
        state.withLock { $0.isReachable }
    }

    public var activationStatus: WatchSessionActivationStatus {
        state.withLock { $0.activationStatus }
    }

    public convenience override init() {
        self.init(prolongedDisconnectionInterval: Self.defaultProlongedDisconnectionInterval)
    }

    init(
        prolongedDisconnectionInterval: TimeInterval = defaultProlongedDisconnectionInterval,
        now: @escaping @Sendable () -> Date = Date.init,
        messageSender: (@Sendable ([String: Bool]) -> Void)? = nil
    ) {
        let (payloadStream, payloadContinuation) = AsyncStream<WatchSyncPayload>.makeStream()
        let (connectionStream, connectionStateContinuation) = AsyncStream<WatchSessionConnectionState>.makeStream()
        let (requestStream, companionPayloadRequestContinuation) = AsyncStream<CompanionPayloadRequest>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )

        self.payloads = payloadStream
        self.payloadContinuation = payloadContinuation
        self.connectionStates = connectionStream
        self.connectionStateContinuation = connectionStateContinuation
        self.companionPayloadRequests = requestStream
        self.companionPayloadRequestContinuation = companionPayloadRequestContinuation
        self.prolongedDisconnectionInterval = prolongedDisconnectionInterval
        self.now = now
        self.messageSender = messageSender
        super.init()
    }

    public func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    public var isSupported: Bool {
        WCSession.isSupported()
    }

    public var latestReceivedPayload: WatchSyncPayload? {
        guard WCSession.isSupported() else { return nil }
        guard let data = WCSession.default.receivedApplicationContext["payload"] as? Data else { return nil }
        return try? WatchSyncPayload.decode(fromBinaryPlist: data)
    }

    public func requestCompanionPayloadRefresh(reason: CompanionPayloadRequest.Reason = .manual) {
        let timestamp = now()
        dispatchCompanionPayloadRefresh(reason: reason, at: timestamp)
    }

    // MARK: - WCSessionDelegate

    nonisolated public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        if let error {
            Logger.warn("WatchSessionBridge: activation failed with error: \(error.localizedDescription)")
        }
        handleActivationDidComplete(
            state: activationState,
            isReachable: session.isReachable,
            receivedApplicationContext: activationState == .activated ? session.receivedApplicationContext : nil,
            error: error
        )
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
        handleReachabilityChange(isReachable: session.isReachable)
    }

    nonisolated public func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        handleReceivedApplicationContext(applicationContext)
    }

    nonisolated public func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any]
    ) {
        handleReceivedMessage(message)
    }

    nonisolated public func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        handleReceivedMessage(message)
        replyHandler(["acknowledged": true])
    }

    // MARK: - State & Payload Handling

    private struct StateTransition {
        let previous: WatchSessionConnectionState
        let current: WatchSessionConnectionState
        let shouldRequestRefresh: Bool
    }

    nonisolated func handleActivationDidComplete(
        state activationState: WCSessionActivationState,
        isReachable: Bool,
        receivedApplicationContext: [String: Any]? = nil,
        error: (any Error)? = nil
    ) {
        let currentTime = now()
        let status = WatchSessionActivationStatus(activationState)

        let transition = state.withLock { state -> StateTransition in
            let previous = state.connectionState
            state.activationStatus = status
            state.isReachable = (status == .activated) ? isReachable : false

            var shouldRequestRefresh = false
            if status == .activated && state.isReachable {
                if let disconnectedAt = state.disconnectedSince,
                   currentTime.timeIntervalSince(disconnectedAt) >= prolongedDisconnectionInterval {
                    shouldRequestRefresh = true
                }
                state.disconnectedSince = nil
            } else if state.disconnectedSince == nil {
                state.disconnectedSince = currentTime
            }

            return StateTransition(previous: previous, current: state.connectionState, shouldRequestRefresh: shouldRequestRefresh)
        }

        if transition.current != transition.previous {
            connectionStateContinuation.yield(transition.current)
        }
        if status == .activated || transition.current != transition.previous {
            notifySessionStateDidChange()
        }

        if status == .activated, let receivedApplicationContext {
            handleReceivedApplicationContext(receivedApplicationContext)
        }

        if transition.shouldRequestRefresh {
            dispatchCompanionPayloadRefresh(reason: .prolongedDisconnection, at: currentTime)
        }
    }

    nonisolated func handleReachabilityChange(isReachable: Bool) {
        let currentTime = now()

        let transition = state.withLock { state -> StateTransition in
            let previous = state.connectionState
            let effectiveReachable = (state.activationStatus == .activated) ? isReachable : false
            state.isReachable = effectiveReachable

            var shouldRequestRefresh = false
            if effectiveReachable {
                if let disconnectedAt = state.disconnectedSince,
                   currentTime.timeIntervalSince(disconnectedAt) >= prolongedDisconnectionInterval {
                    shouldRequestRefresh = true
                }
                state.disconnectedSince = nil
            } else if state.disconnectedSince == nil {
                state.disconnectedSince = currentTime
            }

            return StateTransition(previous: previous, current: state.connectionState, shouldRequestRefresh: shouldRequestRefresh)
        }

        if transition.current != transition.previous {
            connectionStateContinuation.yield(transition.current)
            notifySessionStateDidChange()
        }

        if transition.shouldRequestRefresh {
            dispatchCompanionPayloadRefresh(reason: .prolongedDisconnection, at: currentTime)
        }
    }

    nonisolated func handleReceivedApplicationContext(_ applicationContext: [String: Any]) {
        // Extract Data blob immediately; Data is Sendable, [String: Any] is not.
        guard let data = applicationContext["payload"] as? Data else { return }
        guard let payload = try? WatchSyncPayload.decode(fromBinaryPlist: data) else { return }

        let currentTime = now()
        let accepted = state.withLock { state -> Bool in
            guard Self.shouldDeliver(payload, after: state.lastDeliveredPayload) else {
                return false
            }
            state.lastDeliveredPayload = payload
            state.lastPayloadReceivedAt = currentTime
            return true
        }

        if accepted {
            payloadContinuation.yield(payload)
        }
    }

    nonisolated func handleReceivedMessage(_ message: [String: Any]) {
        if message[Self.payloadRefreshRequestMessageKey] as? Bool == true {
            companionPayloadRequestContinuation.yield(
                CompanionPayloadRequest(reason: .companionMessage, requestedAt: now())
            )
            // The iPhone sender already observes this notification and performs
            // the forced resend. Keep the request stream for diagnostics and
            // tests, but make the message actionable for the app.
            notifySessionStateDidChange()
        }
    }

    private nonisolated func dispatchCompanionPayloadRefresh(reason: CompanionPayloadRequest.Reason, at timestamp: Date) {
        let message = [Self.payloadRefreshRequestMessageKey: true]
        if let messageSender {
            messageSender(message)
            return
        }

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        session.sendMessage(message, replyHandler: nil) { error in
            Logger.warn("WatchSessionBridge: companion payload refresh ping failed: \(error.localizedDescription)")
        }
    }

    private nonisolated static func shouldDeliver(_ candidate: WatchSyncPayload, after previous: WatchSyncPayload?) -> Bool {
        guard let previous else { return true }
        guard candidate.epoch == previous.epoch else { return true }
        guard candidate.revision != previous.revision || candidate.sequenceNumber > previous.sequenceNumber else {
            return false
        }
        if previous.sequenceNumber > 0, candidate.sequenceNumber > 0, candidate.sequenceNumber < previous.sequenceNumber {
            return false
        }
        return true
    }

    nonisolated func notifySessionStateDidChange() {
        NotificationCenter.default.post(name: .watchSessionStateDidChange, object: self)
    }
}

extension Notification.Name {
    /// Posted when a WatchConnectivity session activates or when the companion watch state changes.
    public static let watchSessionStateDidChange = Notification.Name("OBAWatchSessionStateDidChangeNotification")
}
