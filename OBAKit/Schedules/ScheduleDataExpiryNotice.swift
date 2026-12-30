//
//  ScheduleDataExpiryNotice.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI

struct ScheduleDataExpiryNotice: View {
    var body: some View {
        Label(
            OBALoc("schedule.expired_data", value: "This region’s schedule data has expired.", comment: "Notice above a timetable when the server reports its static transit feed has expired"),
            systemImage: "exclamationmark.triangle"
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}
