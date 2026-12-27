//
//  GhostBusReportView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Context shown read-only at the top of the ghost bus report sheet, so the
/// rider can confirm what they're reporting before they submit.
struct GhostBusReportContext {
    let routeAndHeadsign: String
    let stopName: String?
    /// The scheduled time, already formatted with the application formatters
    /// (region time zone) — see `scheduledTimeText(from:formatters:)`.
    let scheduledTimeText: String?
    let vehicleID: String?

    /// Formats the scheduled time with the application formatters, so it
    /// matches the trip page. `Date.formatted` would use the device time zone
    /// instead, disagreeing with the trip page whenever "show region time
    /// zone" is on and the zones differ (#2017).
    static func scheduledTimeText(from date: Date?, formatters: Formatters) -> String? {
        date.map { formatters.timeFormatter.string(from: $0) }
    }
}

/// The "Report Ghost Bus" form: confirm the trip, say how long you waited,
/// optionally add detail, submit. Failures keep the sheet up with the rider's
/// input intact and go to `onFailure`; success goes to `onSubmitted` (#1596).
struct GhostBusReportView: View {
    let context: GhostBusReportContext
    let defaultShareLocation: Bool
    let submit: (_ waitDurationMinutes: Int, _ comment: String?, _ shareLocation: Bool) async throws -> Void
    let onSubmitted: () -> Void
    let onFailure: (Error) -> Void
    let onDismiss: () -> Void

    static let waitChoices = [5, 10, 15, 20, 30]

    /// Mirrors the server's 1,000 Unicode scalar limit. Exceeding it returns the
    /// same status as a duplicate report, so the form enforces it before sending.
    static let commentMaxLength = 1_000

    /// Keep complete visible characters while applying the server's scalar limit.
    static func limitedComment(_ value: String) -> String {
        var remaining = commentMaxLength
        return String(value.prefix { character in
            remaining -= character.unicodeScalars.count
            return remaining >= 0
        })
    }

    @State private var waitDurationMinutes = 15
    @State private var comment = ""
    @State private var shareLocation: Bool
    @State private var isSubmitting = false

    init(
        context: GhostBusReportContext,
        defaultShareLocation: Bool,
        submit: @escaping (_ waitDurationMinutes: Int, _ comment: String?, _ shareLocation: Bool) async throws -> Void,
        onSubmitted: @escaping () -> Void,
        onFailure: @escaping (Error) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.context = context
        self.defaultShareLocation = defaultShareLocation
        self.submit = submit
        self.onSubmitted = onSubmitted
        self.onFailure = onFailure
        self.onDismiss = onDismiss
        self._shareLocation = State(initialValue: defaultShareLocation)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(
                        OBALoc("ghost_bus_report.context.route", value: "Route", comment: "Label for the route being reported on the ghost bus form."),
                        value: context.routeAndHeadsign
                    )
                    if let stopName = context.stopName {
                        LabeledContent(
                            OBALoc("ghost_bus_report.context.stop", value: "Stop", comment: "Label for the stop being reported on the ghost bus form."),
                            value: stopName
                        )
                    }
                    if let scheduledTimeText = context.scheduledTimeText {
                        LabeledContent(
                            OBALoc("ghost_bus_report.context.scheduled", value: "Scheduled", comment: "Label for the scheduled time on the ghost bus form."),
                            value: scheduledTimeText
                        )
                    }
                    if let vehicleID = context.vehicleID {
                        LabeledContent(
                            OBALoc("ghost_bus_report.context.vehicle", value: "Vehicle", comment: "Label for the vehicle ID on the ghost bus form."),
                            value: vehicleID
                        )
                    }
                } header: {
                    Text(OBALoc("ghost_bus_report.context.header", value: "Reporting", comment: "Header over the trip summary on the ghost bus form."))
                }

                Section {
                    Picker(
                        OBALoc("ghost_bus_report.wait.label", value: "How long did you wait?", comment: "Label for the wait-duration picker on the ghost bus form."),
                        selection: $waitDurationMinutes
                    ) {
                        ForEach(Self.waitChoices, id: \.self) { minutes in
                            Text(minutes == 30
                                 ? OBALoc("ghost_bus_report.wait.thirty_plus", value: "30+ min", comment: "Longest wait-duration choice on the ghost bus form.")
                                 : String(format: OBALoc("ghost_bus_report.wait.minutes_fmt", value: "%d min", comment: "Wait-duration choice on the ghost bus form."), minutes))
                                .tag(minutes)
                        }
                    }
                } header: {
                    Text(OBALoc("ghost_bus_report.wait.header", value: "Past the scheduled time", comment: "Header over the wait-duration picker on the ghost bus form."))
                }

                Section {
                    TextField(
                        OBALoc("ghost_bus_report.comment.placeholder", value: "Anything else we should know? (optional)", comment: "Placeholder for the optional comment field on the ghost bus form."),
                        text: $comment,
                        axis: .vertical
                    )
                    .lineLimit(3...6)
                    .onChange(of: comment) { _, newValue in
                        let limited = Self.limitedComment(newValue)
                        if limited != newValue {
                            comment = limited
                        }
                    }

                    Toggle(
                        OBALoc("ghost_bus_report.share_location", value: "Share my location", comment: "Toggle on the ghost bus form for including the rider's location with the report."),
                        isOn: $shareLocation
                    )
                }

                Section {
                    Button {
                        Task { await performSubmit() }
                    } label: {
                        if isSubmitting {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text(OBALoc("ghost_bus_report.submit", value: "Submit Report", comment: "Submit button on the ghost bus form."))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(isSubmitting)
                } footer: {
                    // Not "anonymous": the report carries the app's persistent user identifier
                    // (ObacoAPIService.postGhostBusReport), plus location when shared.
                    Text(String(
                        format: OBALoc("ghost_bus_report.footer_recipients_fmt", value: "Your report, and your location if you choose to share it, goes to %@ and the transit agency to help improve service.", comment: "Footer under the submit button on the ghost bus form. Says who receives the report, and that location goes with it only when the rider shares it. %@ is the app name. Must not call the report anonymous: it carries the app's persistent user identifier."),
                        Bundle.main.appName
                    ))
                }
            }
            .navigationTitle(OBALoc("ghost_bus_report.title", value: "Report Ghost Bus", comment: "Title of the ghost bus report sheet."))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetDismissButton(.cancel, action: onDismiss)
                }
            }
            .interactiveDismissDisabled(isSubmitting)
        }
    }

    private func performSubmit() async {
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let trimmed = Self.limitedComment(comment.trimmingCharacters(in: .whitespacesAndNewlines))
            try await submit(waitDurationMinutes, trimmed.isEmpty ? nil : trimmed, shareLocation)
            onSubmitted()
        } catch {
            onFailure(error)
        }
    }
}
