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

    @Test func `OnboardingLayout.maxContentWidth caps regular width and leaves compact unconstrained`() {
        #expect(OnboardingLayout.maxContentWidth(for: .regular) == OnboardingLayout.readableWidth)
        #expect(OnboardingLayout.maxContentWidth(for: .compact) == nil)
        #expect(OnboardingLayout.maxContentWidth(for: nil) == nil)
    }

    @Test func `OnboardingHeroCircle sizes to outer ring 168x168`() {
        let host = UIHostingController(rootView: OnboardingHeroCircle(systemImageName: "bus.fill"))
        let fitted = host.sizeThatFits(in: CGSize(width: 400, height: 400))
        #expect(fitted == CGSize(width: 168, height: 168))
    }

    @Test func `OnboardingScaffold grows height at accessibility Dynamic Type`() {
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

        let largeHost = UIHostingController(rootView: scaffold.environment(\.dynamicTypeSize, .large))
        let largeFitted = largeHost.sizeThatFits(in: CGSize(width: 390, height: 1200))

        let a11yHost = UIHostingController(rootView: scaffold.environment(\.dynamicTypeSize, .accessibility3))
        let a11yFitted = a11yHost.sizeThatFits(in: CGSize(width: 390, height: 1200))

        #expect(a11yFitted.height > largeFitted.height)
    }

    @Test func `OnboardingScaffold renders with nil progress and disabled primary button`() {
        let scaffold = OnboardingScaffold(
            progress: nil,
            title: "Choose Region",
            bodyText: "Select your transit agency.",
            primaryTitle: "Continue",
            primaryDisabled: true,
            primaryAction: {}
        ) {
            EmptyView()
        }

        let host = UIHostingController(rootView: scaffold)
        let fitted = host.sizeThatFits(in: CGSize(width: 390, height: 844))
        #expect(fitted.height > 0)
    }
}
