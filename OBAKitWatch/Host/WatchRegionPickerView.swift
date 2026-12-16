//
//  WatchRegionPickerView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Sheet allowing standalone selection of a transit region when the watch has
/// no location fix or the companion iPhone is unreachable.
public struct WatchRegionPickerView: View {
    @Environment(WatchAppHost.self) private var host
    @Environment(\.dismiss) private var dismiss
    @State private var showExperimentalRegions = false

    public init() {}

    private var sortedRegions: [Region] {
        host.availableRegions
            .filter { region in
                if region.regionIdentifier == host.currentRegion?.regionIdentifier {
                    return true
                }
                if region.isCustom == true {
                    return true
                }
                guard region.isActive else { return false }
                return !region.isExperimental || showExperimentalRegions
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public var body: some View {
        NavigationStack {
            Group {
                if sortedRegions.isEmpty {
                    if host.isRefreshingRegionsList {
                        ProgressView(OBALoc("region.picker.loading", value: "Loading regions…", comment: "Progress text while downloading available transit regions"))
                    } else {
                        MessageView(
                            text: OBALoc("region.picker.empty", value: "No regions available.", comment: "Shown in the watch region picker when no transit regions are loaded"),
                            systemImage: "map",
                            actionTitle: Strings.retry,
                            action: { host.refreshRegionsList(force: true) }
                        )
                    }
                } else {
                    List {
                        Section {
                            Button {
                                host.enableAutomaticRegionSelection()
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(OBALoc("region.picker.automatic", value: "Automatic", comment: "Automatic location-based region selection row title"))
                                            .font(.body)
                                        Text(OBALoc("region.picker.automatic_subtitle", value: "Use current location", comment: "Subtitle explaining automatic region selection"))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if host.isAutomaticRegionSelection {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                            .accessibilityAddTraits(host.isAutomaticRegionSelection ? .isSelected : [])
                        }

                        Section {
                            ForEach(sortedRegions, id: \.regionIdentifier) { region in
                                let isSelected = !host.isAutomaticRegionSelection
                                    && host.currentRegion?.regionIdentifier == region.regionIdentifier
                                Button {
                                    host.selectRegion(region)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text(region.name)
                                            .font(.body)
                                            .lineLimit(2)
                                        Spacer()
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(.tint)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                }
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        } header: {
                            Text(OBALoc("region.picker.regions_header", value: "Transit Regions", comment: "Section header above the list of selectable transit regions"))
                        }

                        Section {
                            Toggle(
                                OBALoc("region.picker.show_experimental", value: "Show Experimental", comment: "Toggle to reveal experimental transit regions in the watch region picker"),
                                isOn: $showExperimentalRegions
                            )
                        }
                    }
                }
            }
            .navigationTitle(OBALoc("region.picker.title", value: "Select Region", comment: "Navigation title for the standalone watch region picker sheet"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(OBALoc("region.picker.done", value: "Done", comment: "Dismiss button in the watch region picker sheet")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        host.refreshRegionsList(force: true)
                    } label: {
                        Label(Strings.refresh, systemImage: "arrow.clockwise")
                    }
                    .disabled(host.isRefreshingRegionsList)
                }
            }
        }
    }
}
