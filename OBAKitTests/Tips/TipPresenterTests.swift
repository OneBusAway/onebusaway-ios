//
//  TipPresenterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import TipKit
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class TipPresenterTests: OBATestCase {

    private var queue: OperationQueue!
    private var application: Application!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.onUnmatchedRequest = MockDataLoader.throwOnUnmatchedRequest
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        application = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func makeVisibleWindow(rootViewController: UIViewController) throws -> UIWindow {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = rootViewController
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func tearDownWindow(_ window: UIWindow) {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
    }

    // MARK: - Anchor Validation (#2970)

    @Test func `Unattached UIBarButtonItem is rejected before popover presentation`() throws {
        let host = UIViewController()
        let window = try makeVisibleWindow(rootViewController: host)
        defer { tearDownWindow(window) }

        let unattachedItem = UIBarButtonItem(systemItem: .add)
        let presenter = TipPresenter(tip: MapLayersTip())

        #expect(!TipPresenter.isAnchorable(unattachedItem, in: host))
        #expect(!presenter.presentIfAnchorable(in: host, sourceItem: unattachedItem, animated: false))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(host.presentedViewController == nil)
    }

    @Test func `Toolbar-installed UIBarButtonItem presents and stops cleanly`() async throws {
        let root = UIViewController()
        let nav = UINavigationController(rootViewController: root)
        nav.setToolbarHidden(false, animated: false)
        let item = UIBarButtonItem(systemItem: .add)
        root.setToolbarItems([item], animated: false)

        let window = try makeVisibleWindow(rootViewController: nav)
        defer { tearDownWindow(window) }
        nav.toolbar.layoutIfNeeded()
        await poll(until: { TipPresenter.isAnchorable(item, in: root) }, "Toolbar item never laid out")

        let presenter = TipPresenter(tip: MapLayersTip())
        #expect(presenter.presentIfAnchorable(in: root, sourceItem: item, animated: false))

        let hosted = try #require(root.presentedViewController as? TipHostingViewController)
        #expect(hosted.popoverPresentationController?.sourceItem === item)
        #expect(hosted.popoverPresentationController?.delegate === presenter)
        await poll(until: { hosted.viewIfLoaded?.window != nil }, "Tip popover never finished presenting")

        presenter.stop()
        await poll(until: { root.presentedViewController == nil }, "Tip popover never dismissed on stop()")
    }

    @Test func `Hidden UIBarButtonItem is rejected even when installed in a toolbar`() throws {
        let root = UIViewController()
        let nav = UINavigationController(rootViewController: root)
        nav.setToolbarHidden(false, animated: false)
        let item = UIBarButtonItem(systemItem: .add)
        item.isHidden = true
        root.setToolbarItems([item], animated: false)

        let window = try makeVisibleWindow(rootViewController: nav)
        defer { tearDownWindow(window) }
        nav.toolbar.layoutIfNeeded()

        let presenter = TipPresenter(tip: MapLayersTip())
        #expect(!TipPresenter.isAnchorable(item, in: root))
        #expect(!presenter.presentIfAnchorable(in: root, sourceItem: item, animated: false))
        #expect(root.presentedViewController == nil)
    }

    @Test func `View anchor requires same visible window and visible superview chain`() throws {
        let host = UIViewController()
        let window = try makeVisibleWindow(rootViewController: host)
        defer { tearDownWindow(window) }

        let container = UIView(frame: CGRect(x: 0, y: 100, width: 240, height: 44))
        let anchor = UIView(frame: CGRect(x: 0, y: 0, width: 240, height: 44))
        container.addSubview(anchor)
        host.view.addSubview(container)

        let detachedView = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 44))
        let otherWindow = try makeVisibleWindow(rootViewController: UIViewController())
        defer { tearDownWindow(otherWindow) }
        let foreignView = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 44))
        otherWindow.rootViewController?.view.addSubview(foreignView)

        #expect(TipPresenter.isAnchorable(anchor, in: host))
        #expect(!TipPresenter.isAnchorable(detachedView, in: host))
        #expect(!TipPresenter.isAnchorable(foreignView, in: host))

        anchor.isHidden = true
        #expect(!TipPresenter.isAnchorable(anchor, in: host))
        anchor.isHidden = false

        container.isHidden = true
        #expect(!TipPresenter.isAnchorable(anchor, in: host))
        container.isHidden = false

        let presenter = TipPresenter(tip: TripPlannerTip())
        #expect(presenter.presentIfAnchorable(in: host, sourceItem: anchor, sourceRect: anchor.bounds, animated: false))
        #expect(host.presentedViewController is TipHostingViewController)
        presenter.stop()
    }

    // MARK: - Presenter Hierarchy Validation

    @Test func `Detached presenter added as raw subview is rejected`() throws {
        let detached = UIViewController()
        let anchor = UIView(frame: CGRect(x: 10, y: 10, width: 200, height: 44))
        detached.view.addSubview(anchor)

        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.addSubview(detached.view)
        window.isHidden = false
        defer { window.isHidden = true }

        let presenter = TipPresenter(tip: TripPlannerTip())
        #expect(!TipPresenter.canPresentPopover(from: detached))
        #expect(!presenter.presentIfAnchorable(in: detached, sourceItem: anchor, animated: false))
        #expect(detached.presentedViewController == nil)
    }

    @Test func `Window visibility, child controllers, and existing presentations gate popover presentation`() async throws {
        let root = UIViewController()
        let child = UIViewController()
        root.addChild(child)
        root.view.addSubview(child.view)
        child.didMove(toParent: root)

        let window = try makeVisibleWindow(rootViewController: root)
        defer { tearDownWindow(window) }

        #expect(TipPresenter.canPresentPopover(from: root))
        #expect(TipPresenter.canPresentPopover(from: child))

        window.isHidden = true
        #expect(!TipPresenter.canPresentPopover(from: root))
        #expect(!TipPresenter.canPresentPopover(from: child))
        window.isHidden = false

        let modal = UIViewController()
        root.present(modal, animated: false)
        await poll(until: { modal.viewIfLoaded?.window != nil }, "Modal never finished presenting")
        #expect(!TipPresenter.canPresentPopover(from: root))
        #expect(TipPresenter.canPresentPopover(from: modal))
    }

    // MARK: - MapViewController Map Layers Tip Anchor

    @Test func `MapViewController refuses unattached vertical bar item when hosted without a navigation controller`() throws {
        let controller = MapViewController(application: application)
        let window = try makeVisibleWindow(rootViewController: controller)
        defer { tearDownWindow(window) }

        controller.presentsBarsVerticallyOverride = true
        controller.updateControlsPlacement(animated: false)

        #expect(controller.navigationController == nil)
        #expect(controller.mapLayersTipSourceItem() == nil)
    }

    @Test func `MapViewController resolves vertical and horizontal map layers tip anchors across posture changes`() throws {
        let controller = MapViewController(application: application)
        let nav = UINavigationController(rootViewController: controller)
        let window = try makeVisibleWindow(rootViewController: nav)
        defer { tearDownWindow(window) }

        controller.presentsBarsVerticallyOverride = true
        controller.updateControlsPlacement(animated: false)
        nav.toolbar.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let verticalAnchor = try #require(controller.mapLayersTipSourceItem())
        #expect(verticalAnchor === controller.verticalBarItems.mapLayers)
        #expect(TipPresenter.isAnchorable(verticalAnchor, in: controller))

        let pushed = UIViewController()
        nav.pushViewController(pushed, animated: false)
        #expect(controller.mapLayersTipSourceItem() == nil)
        nav.popToRootViewController(animated: false)

        nav.setToolbarHidden(true, animated: false)
        #expect(controller.mapLayersTipSourceItem() == nil)

        controller.presentsBarsVerticallyOverride = false
        controller.updateControlsPlacement(animated: false)
        controller.view.layoutIfNeeded()

        let horizontalAnchor = try #require(controller.mapLayersTipSourceItem())
        #expect(horizontalAnchor === controller.toggleMapTypeButton)
        #expect(TipPresenter.isAnchorable(horizontalAnchor, in: controller))
    }
}
