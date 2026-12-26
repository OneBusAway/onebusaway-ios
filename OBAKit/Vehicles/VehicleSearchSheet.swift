//
//  VehicleSearchSheet.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import OBAKitCore

struct VehicleSearchResult: Identifiable {
    /// GTFS-RT entity IDs can be the same in two agencies' feeds.
    struct ID: Hashable {
        let agencyID: String
        let entityID: String

        init(vehicle: RealtimeVehicle) {
            agencyID = vehicle.agencyID
            entityID = vehicle.id
        }
    }

    let vehicle: RealtimeVehicle

    var id: ID { ID(vehicle: vehicle) }

    var title: String {
        String.nilifyBlankValue(vehicle.vehicleLabel) ?? String.nilifyBlankValue(vehicle.vehicleID) ?? vehicle.id
    }

    var subtitle: String {
        guard let number = String.nilifyBlankValue(vehicle.vehicleID), number != title else { return vehicle.agencyName }
        return "\(vehicle.agencyName) · \(number)"
    }

    static func matching(_ vehicles: [RealtimeVehicle], query: String) -> [VehicleSearchResult] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen: Set<ID> = []
        return vehicles
            .map { VehicleSearchResult(vehicle: $0) }
            .filter { result in
                seen.insert(result.id).inserted && (text.isEmpty
                    || result.title.localizedStandardContains(text)
                    || result.subtitle.localizedStandardContains(text)
                    || result.vehicle.id.localizedStandardContains(text))
            }
            .sorted { lhs, rhs in
                let byTitle = lhs.title.localizedStandardCompare(rhs.title)
                if byTitle != .orderedSame { return byTitle == .orderedAscending }
                let bySubtitle = lhs.subtitle.localizedStandardCompare(rhs.subtitle)
                if bySubtitle != .orderedSame { return bySubtitle == .orderedAscending }
                return (lhs.id.agencyID, lhs.id.entityID) < (rhs.id.agencyID, rhs.id.entityID)
            }
    }
}

/// An accessible list of the positions the map has already received.
struct VehicleSearchSheet: View {
    @ObservedObject var viewModel: VehiclesViewModel
    let onSelect: (VehicleSearchResult.ID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    static let title = OBALoc("vehicle_search.title", value: "Find a Vehicle", comment: "Title of the vehicle map's search sheet")

    var body: some View {
        NavigationStack {
            let results = VehicleSearchResult.matching(viewModel.vehicles, query: searchText)
            Group {
                if results.isEmpty && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else if results.isEmpty {
                    ContentUnavailableView(
                        OBALoc("vehicle_search.no_vehicles", value: "No Live Vehicles", comment: "No vehicle positions are available to search"),
                        systemImage: "bus"
                    )
                } else {
                    List(results) { result in
                        Button {
                            onSelect(result.id)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(result.title)
                                Text(result.subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(Self.title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                prompt: OBALoc("vehicle_search.prompt", value: "Vehicle number or agency", comment: "Placeholder for searching the vehicles displayed on the map")
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetDismissButton(.done) { dismiss() }
                }
            }
        }
    }
}
