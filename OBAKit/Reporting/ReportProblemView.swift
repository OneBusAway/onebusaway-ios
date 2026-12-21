//
//  ReportProblemView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The stop, and each trip at it, as things to report a problem with, for
/// `ReportProblemViewController`. Trips use the stop page's departure rows.
struct ReportProblemView: View {
    let model: ReportProblemModel
    /// The departure rows read the stop page's display settings from here
    /// through `@AppStorage`.
    let userDefaults: UserDefaults
    let formatters: Formatters

    var body: some View {
        List {
            ForEach(model.sections, id: \.self) { section in
                switch section {
                case .stopProblem:
                    Section {
                        stopRow
                    } header: {
                        Text(ReportProblemCopy.stopProblemHeader)
                    }
                case .tripProblem:
                    Section {
                        departureRows
                    } header: {
                        Text(ReportProblemCopy.vehicleProblemHeader)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, formatters)
    }

    // MARK: - Rows

    private var stopRow: some View {
        Button {
            model.selectStop()
        } label: {
            HStack(spacing: 12) {
                // Inside a List button, `.primary` resolves against the tint.
                Text(model.stopRowTitle)
                    .foregroundStyle(Color(uiColor: .label))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.body.weight(.semibold))
                    .imageScale(.small)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
    }

    private var departureRows: some View {
        // Identity: ArrivalDeparture.id, as on the stop page.
        ForEach(model.departures, id: \.id) { departure in
            DepartureRowView(
                departure: departure,
                status: DepartureStatus(arrivalDeparture: departure),
                // Picking a trip here only opens its report form.
                hasAlarm: false,
                canAlarm: false,
                onAlarmToggle: {},
                style: departure.temporalState == .past ? .past : .normal,
                clampsHeadsign: false,
                onTap: { model.select(departure) }
            )
            .departureRowBackground(isHighlighted: false)
            .departureRowInsets()
        }
    }
}
