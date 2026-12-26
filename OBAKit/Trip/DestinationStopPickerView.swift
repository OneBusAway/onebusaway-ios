//
//  DestinationStopPickerView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The stops after the rider's boarding stop, for `DestinationStopPickerController`.
struct DestinationStopPickerView: View {
    let model: DestinationStopPickerModel
    let formatters: Formatters
    @State private var searchText = ""

    private static let searchPrompt = OBALoc(
        "destination_stop_picker.search_prompt",
        value: "Search by stop name or code",
        comment: "Placeholder for searching stops in the trip destination picker"
    )

    /// The empty state's body button, which has a full row to itself.
    static let shareWithoutDestinationTitle = OBALoc(
        "destination_stop_picker.share_without_destination_button",
        value: "Share Without Destination",
        comment: "Button shown when a trip has no remaining stops, letting the user share the trip without picking a destination."
    )

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView(OBALoc(
                    "destination_stop_picker.loading_title",
                    value: "Loading Stops",
                    comment: "Title shown while loading the list of stops for destination selection."
                ))
            case .empty:
                emptyState
            case .error(let error):
                errorState(error)
            case .data(let stopTimes):
                searchableStops(stopTimes)
            }
        }
        // Pushed from Edit Bookmark, the controller's Cancel item replaces the
        // back button, as it did before this screen was hosted; the hosting
        // controller otherwise shows both.
        .navigationBarBackButtonHidden(true)
    }

    // MARK: - States

    private var emptyState: some View {
        EmptyStateView(
            title: OBALoc(
                "destination_stop_picker.no_stops_title",
                value: "No Stops Available",
                comment: "Title shown when there are no stops available after the boarding stop."
            ),
            description: OBALoc(
                "destination_stop_picker.no_stops_body",
                value: "There are no remaining stops on this trip.",
                comment: "Body text shown when there are no stops available after the boarding stop."
            ),
            systemImage: AppSymbol.bus
        ) {
            if model.offersShareFromEmptyState {
                Button(Self.shareWithoutDestinationTitle) {
                    model.skipDestination()
                }
            }
        }
    }

    private func errorState(_ error: Error) -> some View {
        EmptyStateView(
            title: error.localizedDescription,
            // The symbol the UIKit lists show for the same error, when there is one.
            systemImage: EmptyDataSetView.symbolName(for: error) ?? AppSymbol.error
        ) {
            Button(OBALoc(
                "destination_stop_picker.retry_button",
                value: "Try Again",
                comment: "Button to retry loading stops after an error."
            )) {
                model.retry()
            }
        }
    }

    private func searchableStops(_ stopTimes: [TripStopTime]) -> some View {
        let matches = model.matchingStops(in: stopTimes, query: searchText)
        return VStack(spacing: 0) {
            if stopTimes.count > 1 {
                TextField(Self.searchPrompt, text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }

            if matches.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                List {
                    Section {
                        // Indexed rather than keyed by stop: a loop can visit the same stop twice.
                        ForEach(Array(matches.enumerated()), id: \.offset) { _, stopTime in
                            if let stop = stopTime.stop {
                                row(stop: stop, stopTime: stopTime)
                            }
                        }
                    } header: {
                        Text(OBALoc(
                            "destination_stop_picker.select_destination_header",
                            value: "Where are you getting off?",
                            comment: "Section header prompting user to select their destination stop."
                        ))
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private func row(stop: Stop, stopTime: TripStopTime) -> some View {
        let time = formatters.timeFormatter.string(from: stopTime.arrivalDate)
        return Button {
            model.select(stopTime)
        } label: {
            HStack(spacing: 12) {
                // The UIKit value cell this replaces kept the time beside the
                // name while both fit on one line, and put it under the name
                // otherwise. The label colours are explicit: inside a List
                // button, `.primary` and `.secondary` resolve against the tint.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        stopNameAndCode(stop)
                        Spacer(minLength: 0)
                        Text(time)
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        stopNameAndCode(stop)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(time)
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(Color(uiColor: .label))
                Image(systemName: "chevron.forward")
                    .font(.body.weight(.semibold))
                    .imageScale(.small)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
    }

    private func stopNameAndCode(_ stop: Stop) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(stop.name)
                .fixedSize(horizontal: false, vertical: true)
            if !stop.code.isEmpty {
                Text(Formatters.formattedStopCode(stop: stop))
                    .font(.caption)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
            }
        }
    }
}
