//
//  LeadingPanelWidthTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
import UIKit
@testable import OBAKit

/// The iPad side panel asks for an iPhone's width. The system's default is a form
/// sheet's, which covered half of a 10-inch iPad's map.
@MainActor
@Suite(.serialized)
struct LeadingPanelWidthTests {

    /// Through the real container, because the stacked sheet is the one SwiftUI's
    /// `presentationSizing(_:)` never reached. Before iOS 27 there's no side panel.
    /// iPhones keep the system's size, which narrowing would change in landscape.
    @available(iOS 27.0, *)
    @Test func `Every sheet gets the panel's width on iPad, and the system's on iPhone`() async throws {
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        var renderedRoute: AppSheetRoute?
        let root = UIHostingController(rootView: Color.clear.floatingSheet(coordinator: coordinator) { route in
            Text(verbatim: "Sheet").onChange(of: route, initial: true) { renderedRoute = route }
        })
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            root.dismiss(animated: false)
            window.isHidden = true
        }

        await poll(until: { hasExpectedWidth(root.presentedViewController) }, "the base sheet never got its width")
        coordinator.push(.search)
        await poll(until: { renderedRoute == .search }, "the base sheet never changed route")
        coordinator.push(.stopDetails(stopID: "1_75403"))
        await poll(until: { hasExpectedWidth(root.presentedViewController?.presentedViewController) }, "the stacked sheet never got its width")
        #expect(hasExpectedWidth(root.presentedViewController), "the base sheet lost its width when its route changed")

        // The stacked sheet's width is only set as it appears, so later updates mustn't undo it.
        let stacked = try #require(root.presentedViewController?.presentedViewController)
        let settledHeight = stacked.view.bounds.height
        coordinator.setStackedDetent(.large, at: 0)
        await poll(until: { stacked.view.bounds.height > settledHeight }, "the stacked sheet never changed detent")
        #expect(hasExpectedWidth(stacked), "the stacked sheet lost its width when its detent changed")
    }

    /// On iPad, whether `sheet` asks for the panel's width and, in a regular-width
    /// window, was laid out at it. On iPhone, whether it's on screen without asking.
    private func hasExpectedWidth(_ sheet: UIViewController?) -> Bool {
        guard let sheet, sheet.viewIfLoaded?.window != nil else { return false }
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            return sheet.preferredContentSize != LeadingPanelWidth.panelSize
        }
        guard sheet.preferredContentSize == LeadingPanelWidth.panelSize else { return false }
        guard sheet.presentingViewController?.traitCollection.horizontalSizeClass == .regular else { return true }
        return sheet.view.bounds.width == LeadingPanelWidth.panelSize.width
    }

    /// UIKit drops a preferred size with no height, width and all.
    @Test func `The panel's size has a height`() {
        #expect(LeadingPanelWidth.panelSize.height > 0)
    }

    /// Outside a presentation there's no sheet to size, and the root controller
    /// must be left alone.
    @Test func `A controller that isn't in a sheet is left alone`() {
        let parent = UIViewController()
        let controller = LeadingPanelWidth.Controller()
        parent.addChild(controller)
        controller.applyPanelSize()
        #expect(parent.preferredContentSize == .zero)
    }
}
