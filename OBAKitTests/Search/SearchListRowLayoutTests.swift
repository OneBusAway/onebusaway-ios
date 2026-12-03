//
//  SearchListRowLayoutTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Hosted SwiftUI layout tests for `SearchListRowView` Dynamic Type behavior:
/// multi-line wrapping at AX3 and compact sizing at default Dynamic Type sizes.
@MainActor
@Suite(.serialized)
final class SearchListRowLayoutTests: OBATestCase {

    private func fittedSize(
        for row: SearchListRow,
        dynamicTypeSize: DynamicTypeSize,
        width: CGFloat = 350
    ) -> CGSize {
        let controller = UIHostingController(
            rootView: SearchListRowView(row: row)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
        )
        return controller.sizeThatFits(in: CGSize(width: width, height: UIView.layoutFittingExpandedSize.height))
    }

    @Test func `Long title wraps cleanly across multiple lines at AX3`() {
        let shortRow = SearchListRow(
            kind: .quickSearch(.route),
            title: "Route: 10",
            icon: .system("bus.fill"),
            accessory: .disclosureIndicator
        )
        let longRow = SearchListRow(
            kind: .quickSearch(.route),
            title: "Route: University of Washington Medical Center – Montlake Blvd NE & NE Pacific St",
            icon: .system("bus.fill"),
            accessory: .disclosureIndicator
        )

        let shortSize = fittedSize(for: shortRow, dynamicTypeSize: .accessibility3)
        let longSize = fittedSize(for: longRow, dynamicTypeSize: .accessibility3)

        #expect(shortSize.height >= 44)
        #expect(longSize.height >= shortSize.height * 2)
    }

    @Test func `Default Dynamic Type size does not inflate compact rows to 44pt`() {
        let rows: [SearchListRow] = [
            SearchListRow(kind: .quickSearch(.route), title: "Route: 10", icon: .system("bus.fill")),
            SearchListRow(kind: .loading, title: "Searching…"),
            SearchListRow(kind: .clearRecents, title: "Clear", icon: .system("trash"))
        ]

        for row in rows {
            let size = fittedSize(for: row, dynamicTypeSize: .large)
            #expect(size.height > 0)
            #expect(size.height < 44)
        }
    }

    @Test func `Accessibility sizes enforce 44pt minimum height on interactive and loading rows`() {
        let rows: [SearchListRow] = [
            SearchListRow(kind: .quickSearch(.route), title: "Route: 10"),
            SearchListRow(kind: .loading, title: "Searching…"),
            SearchListRow(kind: .clearRecents, title: "Clear")
        ]

        for row in rows {
            let size = fittedSize(for: row, dynamicTypeSize: .accessibility1)
            #expect(size.height >= 44)
        }
    }
}
