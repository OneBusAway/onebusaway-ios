//
//  LocationService+AsyncStream.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation

extension LocationService {

    /// Creates and returns an `AsyncStream<CLLocation>` with automatic start/stop tracking
    /// tied to the stream consumer's lifecycle.
    ///
    /// - Parameters:
    ///   - bufferingPolicy: The buffering policy for the stream. Defaults to `.bufferingNewest(1)`.
    ///   - bypassesAccuracyPruning: When `true`, yields every valid in-order fix even when
    ///     its `horizontalAccuracy` is coarser than the previous accepted fix within
    ///     `successiveLocationComparisonWindow`. Consumers that apply their own accuracy
    ///     filter (such as watch alighting proximity monitoring) use this to avoid up to a
    ///     minute of silence while moving.
    /// - Returns: An `AsyncStream<CLLocation>` yielding updates as they arrive.
    public func locationStream(
        bufferingPolicy: AsyncStream<CLLocation>.Continuation.BufferingPolicy = .bufferingNewest(1),
        bypassesAccuracyPruning: Bool = false
    ) -> AsyncStream<CLLocation> {
        let (stream, continuation) = AsyncStream<CLLocation>.makeStream(bufferingPolicy: bufferingPolicy)
        let subscriptionID = UUID()

        addLocationStreamSubscriber(
            id: subscriptionID,
            continuation: continuation,
            bypassesAccuracyPruning: bypassesAccuracyPruning
        )

        continuation.onTermination = { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.removeLocationStreamSubscriber(id: subscriptionID)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.removeLocationStreamSubscriber(id: subscriptionID)
                }
            }
        }

        return stream
    }
}
