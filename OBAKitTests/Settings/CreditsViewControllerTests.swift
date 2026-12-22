//
//  CreditsViewControllerTests.swift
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

@MainActor
private final class CreditsApplicationDelegate: NSObject, ApplicationDelegate {
    var uiApplication: UIApplication?
    var isIdleTimerDisabled: Bool = false
    var isRegisteredForRemoteNotifications: Bool = false
    let credits: [String: String]

    init(credits: [String: String]) {
        self.credits = credits
    }

    func applicationReloadRootInterface(_ app: Application) {}
    func canOpenURL(_ url: URL) -> Bool { false }
    func open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler completion: ((Bool) -> Void)?) {}
}

/// More > Credits on the classic tabs: the framework's `OBAKit_Credits.plist`,
/// plus whatever the app adds. The screen hosts the map panel's credits list, so
/// its entries are read from that list and taps are driven through the closure
/// the controller hands it.
@Suite(.serialized)
final class CreditsViewControllerTests: OBATestCase {

    private var queue: OperationQueue!
    private var window: UIWindow?

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        window?.rootViewController = nil
        window?.isHidden = true
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func buildController(appCredits: [String: String] = [:]) -> (CreditsViewController, CreditsApplicationDelegate) {
        let loader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: loader)
        let application = buildApplication(queue: queue, dataLoader: loader)
        let delegate = CreditsApplicationDelegate(credits: appCredits)
        application.delegate = delegate
        return (CreditsViewController(application: application), delegate)
    }

    private func plistCredits() throws -> [String: String] {
        let path = try #require(Bundle.obaKit.path(forResource: "OBAKit_Credits", ofType: "plist"))
        let plist = try #require(NSDictionary(contentsOfFile: path) as? [String: String])
        return plist
    }

    private func titles(_ controller: CreditsViewController) -> [String] {
        controller.rootView.entries.map(\.title)
    }

    /// Taps the row titled `title` and returns the license viewer it pushed.
    private func open(_ title: String, in controller: CreditsViewController) throws -> CreditViewerController {
        let navigation = UINavigationController(rootViewController: controller)
        let entry = try #require(controller.rootView.entries.first { $0.title == title })
        withExtendedLifetime(controller) {
            controller.rootView.onSelect?(entry)
        }
        #expect(navigation.viewControllers.count == 2)
        return try #require(navigation.topViewController as? CreditViewerController)
    }

    /// Rows per section of the hosted `List`. Read from its collection view:
    /// SwiftUI's accessibility elements only exist while the simulator's
    /// accessibility runtime is on.
    private func listRows(in controller: UIViewController) -> [Int] {
        guard let collectionView = controller.view.nearestDescendantScrollView() as? UICollectionView else { return [] }
        collectionView.layoutIfNeeded()
        return (0..<collectionView.numberOfSections).map { collectionView.numberOfItems(inSection: $0) }
    }

    private func licenseText(_ viewer: CreditViewerController) -> String? {
        Mirror(reflecting: viewer).descendant("licenseText") as? String
    }

    // MARK: - Tests

    /// The checkout this file is in: OBAKitTests/Settings/ is two levels down.
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// A library copied into OBAKit/ThirdParty ships inside the app, so its license must be on this screen.
    /// Nothing is vendored today, so the folder may not exist; the check is for the next library copied in.
    @Test func `Every library vendored under OBAKit/ThirdParty is credited on the screen`() throws {
        let thirdParty = Self.repoRoot.appendingPathComponent("OBAKit/ThirdParty")
        guard FileManager.default.fileExists(atPath: thirdParty.path) else { return }
        let vendored = try FileManager.default
            .contentsOfDirectory(at: thirdParty, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
            .map(\.lastPathComponent)

        let credits = try plistCredits()
        let (controller, delegate) = buildController()
        let listed = withExtendedLifetime(delegate) { titles(controller) }

        for library in vendored {
            #expect(credits[library]?.isEmpty == false, "\(library) has no license in OBAKit_Credits.plist")
            #expect(listed.contains(library), "\(library) is not listed on the Credits screen")
        }
    }

    /// A package OBAKit depends on ships inside every app built from it, so its license must be listed too.
    /// GRDB and OTPKit were missing from 26.4 and 26.5 until a release review caught it.
    @Test func `Every package in Package.swift is credited`() throws {
        let manifest = Self.repoRoot.appendingPathComponent("Package.swift")
        let source = try String(contentsOf: manifest, encoding: .utf8)
        let names = source.matches(of: /\.package\(url: "[^"]*\/([^\/"]+?)(?:\.git)?"/).map { String($0.1) }
        #expect(!names.isEmpty, "Found no packages in \(manifest.path)")

        // "swift-protobuf" is credited as "Swift Protobuf", "GRDB.swift" as "GRDB".
        func normalized(_ name: String) -> String {
            var name = name.lowercased()
            if name.hasSuffix(".swift") { name.removeLast(".swift".count) }
            return name.filter { $0.isLetter || $0.isNumber }
        }
        let credited = Set(try plistCredits().keys.map(normalized))
        for name in names {
            #expect(credited.contains(normalized(name)), "\(name) has no license in OBAKit_Credits.plist")
        }
    }

    @Test func `The screen lists the framework's credits and the app's, ignoring case when sorting`() throws {
        let appCredits = ["abseil": "Apache License", "zlib": "zlib License"]
        let (controller, delegate) = buildController(appCredits: appCredits)
        let listed = withExtendedLifetime(delegate) { titles(controller) }

        let expected = Set(try plistCredits().keys).union(appCredits.keys)
        #expect(Set(listed) == expected)
        #expect(listed.count == expected.count)

        // Sorted by case, "abseil" and "zlib" would both follow every capitalized name.
        #expect(listed.first == "abseil")
        #expect(listed.last == "zlib")
        for (earlier, later) in zip(listed, listed.dropFirst()) {
            #expect(earlier.localizedCaseInsensitiveCompare(later) == .orderedAscending, "\(earlier) is listed before \(later)")
        }
    }

    @Test func `The list has a row for each credit`() async throws {
        let (controller, delegate) = buildController(appCredits: ["abseil": "Apache License"])
        let expected = try plistCredits().count + 1

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        controller.view.layoutIfNeeded()

        await poll(until: { self.listRows(in: controller) == [expected] }, "The list never showed \(expected) credits")
        #expect(listRows(in: controller) == [expected])
        // The application holds its delegate weakly.
        withExtendedLifetime(delegate) {}
    }

    @Test func `Tapping a library opens its license under its name`() throws {
        let (controller, delegate) = buildController()

        let viewer = try withExtendedLifetime(delegate) { try open("GRDB", in: controller) }

        #expect(viewer.title == "GRDB")
        #expect(licenseText(viewer) == (try plistCredits()["GRDB"]))
    }

    @Test func `An app credit with the same name replaces the framework's`() throws {
        let (controller, delegate) = buildController(appCredits: ["FloatingPanel": "The app's FloatingPanel license"])

        let viewer = try withExtendedLifetime(delegate) { () throws -> CreditViewerController in
            #expect(titles(controller).filter { $0 == "FloatingPanel" }.count == 1)
            return try open("FloatingPanel", in: controller)
        }

        #expect(licenseText(viewer) == "The app's FloatingPanel license")
    }
}
