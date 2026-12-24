//
//  WatchTripScreen.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Owns the trip screen's model for the lifetime of the pushed view, like
/// `StopArrivalsScreen`, so a parent re-render cannot replace it with a fresh
/// `.loading` model and orphan the running poll.
struct WatchTripScreen: View {
    let departure: ArrivalDeparture
    @Environment(WatchAppHost.self) private var host
    @State private var model: WatchTripModel?

    var body: some View {
        Group {
            if let model {
                WatchTripView(model: model)
            } else {
                ProgressView()
            }
        }
        .task {
            guard model == nil else { return }
            model = WatchTripModel(host: host, departure: departure)
        }
    }
}

extension WatchTripModel {
    convenience init(host: WatchAppHost, departure: ArrivalDeparture) {
        self.init(departure: departure, apiServiceProvider: { [weak host] in host?.apiService })
    }
}
