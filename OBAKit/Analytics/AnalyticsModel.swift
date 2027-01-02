//
//  AnalyticsModel.swift
//  OBAKit
//
//  Created by Aaron Brethorst on 11/16/23.
//

import Observation
import SwiftUI

@Observable
final class AnalyticsModel {
    init(_ analytics: Analytics?) {
        self.analytics = analytics
    }

    @ObservationIgnored let analytics: Analytics?
}
