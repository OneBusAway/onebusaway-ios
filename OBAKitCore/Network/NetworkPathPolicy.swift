//
//  NetworkPathPolicy.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Network
import Synchronization

/// Snapshot of network constraints relevant to polling cadence and background sync.
public struct NetworkPathConstraints: Equatable, Sendable {
    public let isSatisfied: Bool
    public let isConstrained: Bool
    public let isExpensive: Bool

    public static let unconstrained = NetworkPathConstraints(
        isSatisfied: true,
        isConstrained: false,
        isExpensive: false
    )

    public init(isSatisfied: Bool = true, isConstrained: Bool = false, isExpensive: Bool = false) {
        self.isSatisfied = isSatisfied
        self.isConstrained = isConstrained
        self.isExpensive = isExpensive
    }
}

/// Adapts polling intervals and non-essential background syncs to Low Data Mode
/// (`NWPath.isConstrained`) and metered/cellular paths (`NWPath.isExpensive`).
public final class NetworkPathPolicy: Sendable {

    /// Live shared monitor used by default pollers and sync coordinators.
    public static let shared = NetworkPathPolicy(startMonitor: true)

    private let currentState: Mutex<NetworkPathConstraints>
    private let monitor: Mutex<NWPathMonitor?>

    public var currentConstraints: NetworkPathConstraints {
        currentState.withLock { $0 }
    }

    public init(initialConstraints: NetworkPathConstraints = .unconstrained) {
        self.currentState = Mutex(initialConstraints)
        self.monitor = Mutex(nil)
    }

    /// Creates a policy that does not start monitoring until `startMonitoring()` is called.
    public static func live() -> NetworkPathPolicy {
        NetworkPathPolicy(initialConstraints: .unconstrained)
    }

    private init(startMonitor: Bool) {
        self.currentState = Mutex(.unconstrained)
        self.monitor = Mutex(nil)
        if startMonitor {
            startMonitoring()
        }
    }

    deinit {
        stopMonitoring()
    }

    /// Starts observing network path updates if not already monitoring. Safe to call repeatedly.
    public func startMonitoring() {
        let shouldStart = monitor.withLock { existing -> NWPathMonitor? in
            guard existing == nil else { return nil }
            let pathMonitor = NWPathMonitor()
            pathMonitor.pathUpdateHandler = { [weak self] path in
                let updated = NetworkPathConstraints(
                    isSatisfied: path.status == .satisfied,
                    isConstrained: path.isConstrained,
                    isExpensive: path.isExpensive
                )
                self?.updateConstraints(updated)
            }
            existing = pathMonitor
            return pathMonitor
        }
        shouldStart?.start(queue: DispatchQueue.global(qos: .utility))
    }

    /// Stops observing network path updates and releases the underlying monitor.
    public func stopMonitoring() {
        let toCancel = monitor.withLock { existing -> NWPathMonitor? in
            let current = existing
            existing = nil
            return current
        }
        toCancel?.cancel()
    }

    /// Updates constraints programmatically (primarily for deterministic testing).
    public func updateConstraints(_ constraints: NetworkPathConstraints) {
        currentState.withLock { $0 = constraints }
    }

    /// Whether background stop/sync prefetches may run automatically on the current path.
    public var allowsBackgroundPrefetch: Bool {
        let constraints = currentConstraints
        return constraints.isSatisfied && !constraints.isConstrained
    }

    /// Polling interval multiplier driven by Low Data Mode (`2x`) and metered data (`1.5x`).
    public static func cadenceMultiplier(
        isLowPower: Bool,
        lowPowerMultiplier: Double,
        constraints: NetworkPathConstraints
    ) -> Double {
        var multiplier = 1.0
        if isLowPower {
            multiplier = max(multiplier, lowPowerMultiplier)
        }
        if constraints.isConstrained {
            multiplier *= 2.0
        } else if constraints.isExpensive {
            multiplier *= 1.5
        }
        return multiplier
    }

    /// Scales `baseInterval` for power and constrained-network states. Explicit user-initiated
    /// pull-to-refresh signals bypass this throttle directly in `StopArrivalsPoller`.
    public static func scaledInterval(
        baseInterval: Duration,
        isLowPower: Bool,
        lowPowerMultiplier: Double = 2.0,
        constraints: NetworkPathConstraints
    ) -> Duration {
        let factor = cadenceMultiplier(
            isLowPower: isLowPower,
            lowPowerMultiplier: lowPowerMultiplier,
            constraints: constraints
        )
        return factor == 1.0 ? baseInterval : baseInterval * factor
    }
}
