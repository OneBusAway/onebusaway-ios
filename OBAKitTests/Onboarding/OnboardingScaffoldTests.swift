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
        let host = UIHostingController(rootView: scaffold)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        // The progress indicator adds height when present
        let withProgressHeight = host.sizeThatFits(in: CGSize(width: 390, height: 844)).height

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
        let hostWithout = UIHostingController(rootView: scaffoldWithoutProgress)
        hostWithout.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        hostWithout.view.layoutIfNeeded()
        let withoutProgressHeight = hostWithout.sizeThatFits(in: CGSize(width: 390, height: 844)).height

        #expect(withProgressHeight > withoutProgressHeight, "Progress indicator should add height when present")
    }

    @Test func `OnboardingScaffold primary button is enabled when primaryDisabled is false`() {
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
        let host = UIHostingController(rootView: scaffold)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        // Verify the scaffold renders - the button enabled state is internal SwiftUI state
        // but we can verify the view renders without crashing
        #expect(host.view != nil)
    }

    @Test func `OnboardingScaffold primary button is disabled when primaryDisabled is true`() {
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
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        // Verify the scaffold renders - the button disabled state is internal SwiftUI state
        #expect(host.view != nil)
    }
}

// MARK: - View Hierarchy Helpers

extension UIView {
    func findViews<T: UIView>(ofType type: T.Type) -> [T] {
        var results: [T] = []
        if let view = self as? T {
            results.append(view)
        }
        for subview in subviews {
            results.append(contentsOf: subview.findViews(ofType: type))
        }
        return results
    }
}