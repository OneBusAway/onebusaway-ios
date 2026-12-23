//
//  MoreCreditsAndLogsViews.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UniformTypeIdentifiers
import OBAKitCore

/// Displays third-party credits: inside `MoreSheetView`'s `NavigationStack` on
/// the map panel, and hosted by `CreditsViewController` on the classic tabs.
struct MoreCreditsView: View {
    let application: Application

    /// Opens a tapped library's license. Nil inside a `NavigationStack`, where
    /// the rows are navigation links to `MoreDestination.creditDetail` instead.
    var onSelect: ((CreditEntry) -> Void)?

    var entries: [CreditEntry] {
        CreditEntry.loadEntries(application: application)
    }

    var body: some View {
        List(entries) { entry in
            if let onSelect {
                Button {
                    onSelect(entry)
                } label: {
                    HStack {
                        Text(entry.title)
                        Spacer()
                        HomeRowChevron()
                    }
                }
                .foregroundStyle(.primary)
            } else {
                NavigationLink(value: MoreDestination.creditDetail(entry)) {
                    Text(entry.title)
                }
            }
        }
        .searchListChrome()
        .navigationTitle(Text(OBALoc(
            "credits_controller.title",
            value: "Credits",
            comment: "Title of the Credits controller"
        )))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Displays the full license text for a single `CreditEntry`.
struct MoreCreditDetailView: View {
    let entry: CreditEntry

    var body: some View {
        ScrollView {
            Text(entry.licenseText)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(Text(entry.title))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Displays application logs with native SwiftUI share support inside `MoreSheetView`.
struct MoreLogsView: View {
    @State private var logContent: String?
    @State private var isShowingNoLogsAlert = false

    private var isEmpty: Bool {
        logContent?.isEmpty ?? true
    }

    var body: some View {
        Group {
            if let logContent {
                ScrollView {
                    Text(logContent.isEmpty
                        ? OBALoc(
                            "log_viewer_controller.no_logs",
                            value: "No logs available.",
                            comment: "Message shown when there are no logs to display"
                        )
                        : logContent
                    )
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            } else {
                ProgressView(Strings.loading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(Text(OBALoc(
            "log_viewer_controller.title",
            value: "Logs",
            comment: "Title of the Logs viewer controller"
        )))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let logContent, !logContent.isEmpty {
                    ShareLink(
                        item: ExportedLogFile(content: logContent),
                        preview: SharePreview("app-logs.txt")
                    ) {
                        Label(Strings.share, systemImage: "square.and.arrow.up")
                    }
                } else {
                    Button {
                        isShowingNoLogsAlert = true
                    } label: {
                        Label(Strings.share, systemImage: "square.and.arrow.up")
                    }
                    .disabled(isEmpty && logContent == nil)
                }
            }
        }
        .alert(
            OBALoc(
                "log_viewer_controller.no_logs_to_share.title",
                value: "No Logs",
                comment: "Title for alert when there are no logs to share"
            ),
            isPresented: $isShowingNoLogsAlert
        ) {
            Button(Strings.cancel, role: .cancel) {}
        } message: {
            Text(OBALoc(
                "log_viewer_controller.no_logs_to_share.message",
                value: "There are no log files to share.",
                comment: "Message for alert when there are no logs to share"
            ))
        }
        .task {
            guard logContent == nil else { return }
            logContent = await Self.loadLogContent()
        }
    }

    @concurrent
    private static func loadLogContent() async -> String {
        Logger.combinedLogContent()
    }
}

/// Transfers `app-logs.txt` lazily when sharing from `MoreLogsView`.
private nonisolated struct ExportedLogFile: Transferable, Sendable {
    let content: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("app-logs.txt")
            try file.content.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
