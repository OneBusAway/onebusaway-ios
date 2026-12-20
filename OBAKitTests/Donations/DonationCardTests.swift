//
//  DonationCardTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
@testable import OBAKit
@testable import OBAKitCore

/// The donation card's one piece of logic. Its buttons call the closures they
/// are given directly; `StopDeparturesBuilderTests` covers the ones the stop
/// page passes in.
@MainActor
@Suite(.serialized)
struct DonationCardTests {

    @Test func `The title names the app it is given`() {
        let title = DonationCard.title(appName: "Puget Transit")

        #expect(title == "🚨 Puget Transit needs your help")
    }
}
