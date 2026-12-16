//
//  OnboardingScaffoldTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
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

    @Test func `OnboardingScaffold shows progress indicator when progress is provided`() {
        let scaffold = OnboardingScaffold(
            progress: (index: 1, total: 3),
            title: "Welcome to OneBusAway",
            bodyText: "Real-time transit arrivals and trip planning.",
            primaryTitle: "Continue",
            primaryDisabled: false,
            primaryAction: {}
        ) {
            Text("Custom content")
        }
        .fixedSize(horizontal: false, vertical: true)
        let host = UIHostingController(rootView: scaffold)
        let withProgressHeight = host.sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height

        let scaffoldWithoutProgress = OnboardingScaffold(
            progress: nil,
            title: "Welcome to OneBusAway",
            bodyText: "Real-time transit arrivals and trip planning.",
            primaryTitle: "Continue",
            primaryDisabled: false,
            primaryAction: {}
        ) {
            Text("Custom content")
        }
        .fixedSize(horizontal: false, vertical: true)
        let hostWithout = UIHostingController(rootView: scaffoldWithoutProgress)
        let withoutProgressHeight = hostWithout.sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height

        #expect(withProgressHeight > withoutProgressHeight, "Progress indicator should add height when present")
    }
}