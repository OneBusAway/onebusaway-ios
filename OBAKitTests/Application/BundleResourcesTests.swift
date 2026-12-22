//
//  BundleResourcesTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
struct BundleResourcesTests {

    @Test func `Explicit Package.swift OBAKit resources load from Bundle.obaKit`() {
        #expect(Bundle.obaKit.url(forResource: "OBAKit_Credits", withExtension: "plist") != nil)
        #expect(Bundle.obaKit.url(forResource: "document_web_view_content", withExtension: "html") != nil)
    }

    @Test func `OBAKitCore localization bundle resolves English table`() {
        // OBALoc hands back `value` for a key it can't find, so only a string read
        // from the table differs from this sentinel.
        let missing = "<not in the table>"
        #expect(OBAKitCore.OBALoc("common.close", value: missing, comment: "Close button") != missing)
        #expect(Bundle.obaKitCore.preferredLocalizations.contains("en") || Bundle.obaKitCore.localizations.contains("en"))
    }

    @Test func `Shared OBAKit xcassets icons load cleanly from Bundle.obaKit`() {
        let assetNames = [
            "add_alarm",
            "busTransport",
            "ferryTransport",
            "lightRailTransport",
            "trainTransport",
            "bookmark_icon"
        ]
        for assetName in assetNames {
            #expect(UIImage(named: assetName, in: Bundle.obaKit, compatibleWith: nil) != nil, "Missing asset \(assetName)")
        }
    }
}
