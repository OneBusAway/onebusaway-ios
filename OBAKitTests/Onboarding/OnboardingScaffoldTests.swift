//
//  OnboardingScaffoldTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class OnboardingScaffoldTests: OBATestCase {

    @Test func `OnboardingHeroCircle sizes to outer ring 168x168`() {
        let host = UIHostingController(rootView: OnboardingHeroCircle(systemImageName: "bus.fill"))
        let fitted = host.sizeThatFits(in: CGSize(width: 400, height: 400))
        #expect(fitted == CGSize(width: 168, height: 168))
    }

    @Test func `OnboardingScaffold renders without crashing across progress and button states`() {
        let withProgress = OnboardingScaffold(
            progress: (index: 1, total: 3),
            title: "Welcome to OneBusAway",
            bodyText: "Real-time transit arrivals and trip planning.",
            primaryTitle: "Continue",
            primaryDisabled: false,
            primaryAction: {}
        ) {
            Text("Custom content")
        }
        let host1 = UIHostingController(rootView: withProgress)
        host1.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host1.view.layoutIfNeeded()

        let withoutProgress = OnboardingScaffold(
            progress: nil,
            title: "Choose Region",
            bodyText: "Select your transit agency.",
            primaryTitle: "Continue",
            primaryDisabled: true,
            primaryAction: {}
        ) {
            EmptyView()
        }
        let host2 = UIHostingController(rootView: withoutProgress)
        host2.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host2.view.layoutIfNeeded()
    }
}
