//
//  DataMigrationReportView.swift
//  OBAKit
//
//  Created by Alan Chu on 1/4/23.
//

import SwiftUI
import OBAKitCore

struct DataMigrationReportView: View {

    var reports: [DataMigrationReportGroup]

    var numberOfSuccessItems: Int
    var numberOfErrorItems: Int

    init(report: DataMigrator.MigrationReport) {
        self.init(reports: report.viewModel())
    }

    init(reports: [DataMigrationReportGroup]) {
        self.reports = reports

        var numberOfSuccessItems = 0
        var numberOfErrorItems = 0
        for report in reports {
            for item in report.items {
                if item.error == nil {
                    numberOfSuccessItems += 1
                } else {
                    numberOfErrorItems += 1
                }
            }
        }

        self.numberOfSuccessItems = numberOfSuccessItems
        self.numberOfErrorItems = numberOfErrorItems
    }

    @Environment(\.dismiss) var dismiss
    @State var isViewingReport = false

    var body: some View {
        Group {
            if isViewingReport {
                report
            } else {
                Spacer()
            }
        }
        .safeAreaInset(edge: .top) {
            OnboardingHeaderView(imageSystemName: "checkmark", headerText: OBALoc("data_migration_bulletin.finished_loading", value: "Data Upgrade Complete!", comment: "This comment is displayed after the user's data is upgraded in the DataMigrationBulletinPage."))
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 14) {
                Button {
                    dismiss()
                } label: {
                    Text(Strings.dismiss)
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(uiColor: ThemeColors.shared.brandAccent))

                if !isViewingReport {
                    Button(OBALoc("data_migration_bulletin.view_report_button", value: "View Report", comment: "Button title to let the user view a data migration report.")) {
                        isViewingReport = true
                    }
                }
            }
            .background(.background)
        }
        .padding()
    }

    var report: some View {
        List {
            Section(OBALoc("data_migration_bulletin.report_summary_title", value: "Summary", comment: "Title for the Summary section of a data migration report")) {
                Text(
                    CountPlural.format(OBALoc("data_migration_bulletin.report_summary_number_of_successes", value: "%d successful", comment: "Data migration report label for showing the number of successful migration tasks. Plural forms live in Localizable.stringsdict; the value above is only the not-found fallback."), count: numberOfSuccessItems)
                )
                Text(
                    CountPlural.format(OBALoc("data_migration_bulletin.report_summary_number_of_failures", value: "%d failures", comment: "Data migration report label for showing the number of failed migration tasks. Plural forms live in Localizable.stringsdict; the value above is only the not-found fallback."), count: numberOfErrorItems)
                )
            }

            ForEach(reports) { group in
                Section(group.title) {
                    ForEach(group.items) { item in
                        listView(item)
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder func listView(_ item: DataMigrationReportItem) -> some View {
        DisclosureGroup {
            if let error = item.error {
                Text(error.localizedDescription)
            }
        } label: {
            Label(item.title, systemImage: item.systemImageName)
                .symbolVariant(item.error == nil ? .none : .fill)
                .foregroundColor(item.error == nil ? Color.primary : Color.red)
        }
    }
}

struct DataMigrationReportView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            DataMigrationReportView(reports: Self.sampleData)
        }
    }

    static var sampleData: [DataMigrationReportGroup] {
        return [
            .init(title: "Metadata", items: [
                .init(systemImageName: "checkmark.diamond", title: "User ID", subtitle: nil),
                .init(systemImageName: "checkmark.diamond", title: "Region", subtitle: nil)
            ])
        ]
    }
}
