//
//  MoreViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SafariServices
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Answers `OBAKitConfig` with the More tab and donations settings a test
/// chooses. A fresh temporary path per instance, since `Bundle` caches instances
/// by path and would otherwise hand back an earlier test's bundle.
// `nonisolated` and `@unchecked Sendable` for the same reasons as
// `DonationsConfigBundle` in DonationsManagerTests.
private nonisolated class MoreConfigBundle: Bundle, @unchecked Sendable {
    var moreTab: [String: Any] = [:]
    var donationsEnabledValue = false

    override func object(forInfoDictionaryKey key: String) -> Any? {
        if key == "OBAKitConfig" {
            return ["MoreTab": moreTab, "Donations": ["Enabled": donationsEnabledValue, "DonationManagementPortal": "https://example.com/donations"]]
        }
        return super.object(forInfoDictionaryKey: key)
    }

    static func create(moreTab: [String: Any], donationsEnabled: Bool) throws -> MoreConfigBundle {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // `Bundle(path:)` needs the directory only to exist at init; the config
        // comes from the override above, so it can go straight away.
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = try #require(MoreConfigBundle(path: dir.path))
        bundle.moreTab = moreTab
        bundle.donationsEnabledValue = donationsEnabled
        return bundle
    }
}

/// `Application.applicationBundle` is always `Bundle.main`; this one reads the
/// test's. It is set before `super.init`, because the donations manager is
/// built during init and reads the bundle then.
@MainActor
private final class MoreConfigApplication: Application {
    private let configBundle: Bundle
    override var applicationBundle: Bundle { configBundle }

    init(config: AppConfig, configBundle: Bundle) {
        self.configBundle = configBundle
        super.init(config: config)
    }
}

/// Records the URLs the More screen hands to the system.
@MainActor
private final class OpenedURLsDelegate: NSObject, ApplicationDelegate {
    var uiApplication: UIApplication?
    var isIdleTimerDisabled: Bool = false
    var isRegisteredForRemoteNotifications: Bool = false
    private(set) var openedURLs: [URL] = []

    func applicationReloadRootInterface(_ app: Application) {}
    func canOpenURL(_ url: URL) -> Bool { true }
    func open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler completion: ((Bool) -> Void)?) {
        openedURLs.append(url)
    }
}

/// The classic layout's More tab, which hosts the map panel's More list. Its
/// sections and rows are `MoreViewModel.sections`. A tap is driven the way the
/// list drives one: through the model, with the closures the controller hands
/// the list. Rows are counted on the hosted `List`'s collection view.
@Suite(.serialized)
final class MoreViewControllerTests: OBATestCase {

    private var queue: OperationQueue!
    private let openedURLs = OpenedURLsDelegate()
    private var window: UIWindow?

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        window?.rootViewController?.dismiss(animated: false)
        window?.rootViewController = nil
        window?.isHidden = true
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    /// `ShowHelpOutSection` is off unless a test turns it on, and `DevelopURL`
    /// is empty, so neither falls back to the shipped defaults.
    private func buildController(moreTab: [String: Any] = [:], donationsEnabled: Bool = false) throws -> MoreViewController {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        // Whichever region a test switches to.
        dataLoader.mock(data: Fixtures.loadData(file: "agencies_with_coverage.json")) { request in
            request.url?.path.hasSuffix("agencies-with-coverage.json") ?? false
        }

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name,
            onDemandSupport: OnDemandSupport()
        )
        let settings: [String: Any] = ["ShowHelpOutSection": false, "DevelopURL": ""]
        let bundle = try MoreConfigBundle.create(moreTab: settings.merging(moreTab) { $1 }, donationsEnabled: donationsEnabled)
        let application = MoreConfigApplication(config: config, configBundle: bundle)
        application.delegate = openedURLs
        return MoreViewController(application: application)
    }

    private func sectionIDs(_ controller: MoreViewController) -> [MoreViewModel.SectionID] {
        controller.viewModel.sections.map(\.id)
    }

    private func rows(in sectionID: MoreViewModel.SectionID, of controller: MoreViewController) throws -> [MoreViewModel.Row] {
        try #require(controller.viewModel.sections.first { $0.id == sectionID }, "No \(sectionID) section").rows
    }

    private func row(_ id: String, of controller: MoreViewController) throws -> MoreViewModel.Row {
        try #require(controller.viewModel.sections.flatMap(\.rows).first { $0.id == id }, "No \(id) row")
    }

    /// Taps `row` as the hosted list does.
    private func tap(_ row: MoreViewModel.Row, in controller: MoreViewController) throws {
        let list = controller.hostingController.rootView
        let push = try #require(list.onPush, "The classic list pushes through its controller")
        controller.viewModel.select(row, push: push, present: list.onPresent)
    }

    /// Taps every row in the section, in order, and returns the URLs they opened.
    private func urlsOpened(byTapping sectionID: MoreViewModel.SectionID, of controller: MoreViewController) throws -> [URL] {
        for row in try rows(in: sectionID, of: controller) {
            try tap(row, in: controller)
        }
        return openedURLs.openedURLs
    }

    /// Stores the US storefront answer the donations manager caches. The key
    /// copies `DonationsManager`'s private constant on purpose: if it is renamed,
    /// the donate tests fail rather than pass without a storefront answer.
    private func allowDonationsInStorefront() {
        userDefaults.set(true, forKey: "donationsStorefrontAllowsDonationsKey")
    }

    private func url(_ string: String) throws -> URL {
        try #require(URL(string: string))
    }

    /// Puts `controller` on screen in a navigation controller, as the tab has
    /// it, where SwiftUI builds the list and the controller can present.
    @discardableResult
    private func show(_ controller: MoreViewController) throws -> UINavigationController {
        let navigation = UINavigationController(rootViewController: controller)
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = navigation
        window.isHidden = false
        self.window = window
        navigation.view.layoutIfNeeded()
        return navigation
    }

    /// Rows per section of the hosted `List`, or none when no list is on screen.
    /// Read from its collection view: SwiftUI's accessibility elements only exist
    /// while the simulator's accessibility runtime is on.
    private func listRows(in controller: UIViewController) -> [Int] {
        guard let collectionView = controller.view.nearestDescendantScrollView() as? UICollectionView else { return [] }
        collectionView.layoutIfNeeded()
        return (0..<collectionView.numberOfSections).map { collectionView.numberOfItems(inSection: $0) }
    }

    // MARK: - Sections

    @Test func `Without agency settings only the standard sections show`() throws {
        let controller = try buildController()

        #expect(sectionIDs(controller) == [.updatesAndAlerts, .myLocation, .about])
    }

    @Test func `Sections keep their order when every one is configured`() throws {
        allowDonationsInStorefront()
        let controller = try buildController(moreTab: [
            "ShowHelpOutSection": true,
            "TranslateURL": "https://example.com/translate",
            "TutorialURL": "https://example.com/tutorials",
            "CustomLinks": [["Title": "Rider Guide", "URL": "https://example.com/guide"]]
        ], donationsEnabled: true)

        #expect(sectionIDs(controller) == [.donate, .updatesAndAlerts, .myLocation, .agencyContact, .helpOut, .customLinks, .about])
    }

    /// The header is the list's first group, above the sections.
    @Test func `The list shows the header, then a group of rows for each section`() async throws {
        allowDonationsInStorefront()
        let controller = try buildController(moreTab: [
            "TutorialURL": "https://example.com/tutorials",
            "PhoneURL": "tel:+12065551234",
            "CustomLinks": [["Title": "Rider Guide", "URL": "https://example.com/guide"]]
        ], donationsEnabled: true)
        let expected = [1] + controller.viewModel.sections.map(\.rows.count)
        #expect(expected.count == 7)

        try show(controller)

        await poll(until: { self.listRows(in: controller) == expected }, "The list never showed \(expected)")
        #expect(listRows(in: controller) == expected)
    }

    @Test func `Rows keep their order within the standard sections`() throws {
        let controller = try buildController()

        #expect(try rows(in: .updatesAndAlerts, of: controller).map(\.id) == ["alerts"])
        #expect(try rows(in: .myLocation, of: controller).map(\.id) == ["region", "pay_fare", "agencies"])
        // Rate and Privacy Policy show only in an app that has an App Store ID
        // and a privacy policy.
        let about = try rows(in: .about, of: controller).map(\.id)
        #expect(about.filter { $0 != "rate_app" && $0 != "privacy_policy" } == ["credits", "logs"])
        #expect(about.contains("rate_app") == (Bundle.main.appStoreID != nil))
        #expect(about.contains("privacy_policy") == (Bundle.main.privacyPolicyURL != nil))
        if let first = about.first, about.contains("rate_app") {
            #expect(first == "rate_app")
        }
    }

    /// SwiftUI tells a list's rows apart by ID.
    @Test func `Every row has an ID of its own`() throws {
        allowDonationsInStorefront()
        let controller = try buildController(moreTab: [
            "ShowHelpOutSection": true,
            "TranslateURL": "https://example.com/translate",
            "DevelopURL": "https://example.com/develop",
            "TutorialURL": "https://example.com/tutorials",
            "PhoneURL": "tel:+12065551234",
            "TextURL": "sms:12345",
            "CustomLinks": [
                ["Title": "Rider Guide", "URL": "https://example.com/guide"],
                ["Title": "Rider Guide Again", "URL": "https://example.com/guide"]
            ]
        ], donationsEnabled: true)

        let ids = controller.viewModel.sections.flatMap(\.rows).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    // MARK: - Screens

    @Test func `Alerts, Agencies, Credits and View Logs each open their screen`() throws {
        let controller = try buildController()
        let navigation = UINavigationController(rootViewController: controller)

        func screenOpened(byTapping id: String) throws -> UIViewController? {
            navigation.popToRootViewController(animated: false)
            try tap(try row(id, of: controller), in: controller)
            return navigation.viewControllers.count == 2 ? navigation.topViewController : nil
        }

        #expect(try screenOpened(byTapping: "alerts") is AgencyAlertsViewController)
        #expect(try screenOpened(byTapping: "agencies") is AgenciesViewController)
        #expect(try screenOpened(byTapping: "credits") is CreditsViewController)
        #expect(try screenOpened(byTapping: "logs") is LogViewerViewController)
        #expect(openedURLs.openedURLs.isEmpty)
    }

    // MARK: - My Location

    /// A region the rider could switch to that has no fare payment app, as
    /// Puget Sound has.
    private func regionWithoutFarePayments(in application: Application) throws -> Region {
        try #require(application.regionsService.regions.first { !$0.supportsMobileFarePayment })
    }

    @Test func `The Region row names the current region and follows a change of region`() throws {
        let controller = try buildController()
        let application = controller.application
        let before = try row("region", of: controller).value
        #expect(before == "Puget Sound")

        let other = try regionWithoutFarePayments(in: application)
        application.regionsService.currentRegion = other

        let after = try row("region", of: controller).value
        #expect(application.currentRegion?.name == other.name)
        #expect(after == other.name)
    }

    @Test func `Pay My Fare shows only in a region with a fare payment app`() throws {
        let controller = try buildController()
        let application = controller.application
        let before = try rows(in: .myLocation, of: controller).map(\.id)
        #expect(before == ["region", "pay_fare", "agencies"])

        application.regionsService.currentRegion = try regionWithoutFarePayments(in: application)

        let after = try rows(in: .myLocation, of: controller).map(\.id)
        #expect(after == ["region", "agencies"])
    }

    @Test func `The Region row opens the region picker`() async throws {
        let controller = try buildController()
        try show(controller)

        try tap(try row("region", of: controller), in: controller)

        await poll(until: { controller.presentedViewController != nil }, "The Region row presented nothing")
        let presented = try #require(controller.presentedViewController)
        #expect(String(describing: type(of: presented)).contains("RegionPickerView"))
    }

    /// Puget Sound's payment app doesn't cover the whole region, so the flow
    /// starts with a warning.
    @Test func `Pay My Fare starts the fare payment flow`() async throws {
        let controller = try buildController()
        try show(controller)

        try tap(try row("pay_fare", of: controller), in: controller)

        await poll(until: { controller.presentedViewController != nil }, "Pay My Fare presented nothing")
        let warning = try #require(controller.presentedViewController as? UIAlertController)
        #expect(warning.title == Fixtures.pugetSoundRegion.paymentWarningTitle)
    }

    // MARK: - About

    @Test func `Privacy Policy opens the app's policy in Safari`() async throws {
        let controller = try buildController()
        try show(controller)

        // The row carries the app's own link.
        if let policy = Bundle.main.privacyPolicyURL {
            #expect(try row("privacy_policy", of: controller).action == .present(.privacyPolicy(policy)))
        }

        controller.hostingController.rootView.onPresent(.privacyPolicy(try url("https://example.com/privacy")))

        await poll(until: { controller.presentedViewController != nil }, "Privacy Policy presented nothing")
        #expect(controller.presentedViewController is SFSafariViewController)
        #expect(openedURLs.openedURLs.isEmpty)
    }

    // MARK: - Bar buttons

    @Test func `The tab keeps its Contact Us and Settings buttons`() async throws {
        let controller = try buildController()
        try show(controller)

        #expect(controller.title == Strings.moreTabTitle)
        #expect(controller.navigationItem.leftBarButtonItem?.title == "Contact Us")
        #expect(controller.navigationItem.rightBarButtonItem?.title == Strings.settings)

        controller.showSettings()

        await poll(until: { controller.presentedViewController != nil }, "Settings presented nothing")
        let navigation = try #require(controller.presentedViewController as? UINavigationController)
        #expect(navigation.topViewController is SettingsViewController)
    }

    // MARK: - Contact & Help

    /// Each configured link gets a row; the missing phone number gets none.
    @Test func `Contact and help has a row for each configured link and opens it`() throws {
        let controller = try buildController(moreTab: [
            "TutorialURL": "https://example.com/tutorials",
            "TextURL": "sms:12345"
        ])

        #expect(try urlsOpened(byTapping: .agencyContact, of: controller) == [
            try url("https://example.com/tutorials"),
            try url("sms:12345")
        ])
    }

    @Test func `Contact and help opens the agency phone number`() throws {
        let controller = try buildController(moreTab: ["PhoneURL": "tel:+12065551234"])

        #expect(try urlsOpened(byTapping: .agencyContact, of: controller) == [try url("tel:+12065551234")])
    }

    // MARK: - Help Out

    @Test func `Help out stays hidden when switched off even with links set`() throws {
        let controller = try buildController(moreTab: [
            "ShowHelpOutSection": false,
            "TranslateURL": "https://example.com/translate",
            "DevelopURL": "https://example.com/develop"
        ])

        #expect(!sectionIDs(controller).contains(.helpOut))
    }

    @Test func `Help out stays hidden when switched on with no links`() throws {
        let controller = try buildController(moreTab: ["ShowHelpOutSection": true])

        #expect(!sectionIDs(controller).contains(.helpOut))
    }

    @Test func `Help out rows open the translate and develop links`() throws {
        let controller = try buildController(moreTab: [
            "ShowHelpOutSection": true,
            "TranslateURL": "https://example.com/translate",
            "DevelopURL": "https://example.com/develop"
        ])

        #expect(try urlsOpened(byTapping: .helpOut, of: controller) == [
            try url("https://example.com/translate"),
            try url("https://example.com/develop")
        ])
    }

    // MARK: - Resources

    @Test func `Resources lists the custom links in order and opens each`() throws {
        let controller = try buildController(moreTab: ["CustomLinks": [
            ["Title": "Rider Guide", "URL": "https://example.com/guide"],
            ["Title": "Fares", "URL": "https://example.com/fares"]
        ]])

        #expect(try rows(in: .customLinks, of: controller).map(\.title) == ["Rider Guide", "Fares"])
        #expect(try urlsOpened(byTapping: .customLinks, of: controller) == [
            try url("https://example.com/guide"),
            try url("https://example.com/fares")
        ])
    }

    // MARK: - Donate

    /// The donate section also needs the US storefront answer the donations
    /// manager caches, and a sidecar to send donations to.
    @Test(arguments: [true, false])
    func `Donate section shows only when donations are enabled`(donationsEnabled: Bool) throws {
        allowDonationsInStorefront()
        let controller = try buildController(donationsEnabled: donationsEnabled)

        #expect(sectionIDs(controller).contains(.donate) == donationsEnabled)
    }

    @Test func `Donate opens the donation screen`() async throws {
        allowDonationsInStorefront()
        let controller = try buildController(donationsEnabled: true)
        try show(controller)

        try tap(try row("donate", of: controller), in: controller)

        await poll(until: { controller.presentedViewController != nil }, "Donate presented nothing")
        #expect(controller.presentedViewController != nil)
        #expect(openedURLs.openedURLs.isEmpty)
    }

    /// The portal opens in the browser, never inside the app.
    @Test func `Manage Donations opens the donation portal outside the app`() throws {
        allowDonationsInStorefront()
        let controller = try buildController(donationsEnabled: true)
        try show(controller)

        try tap(try row("manage_donations", of: controller), in: controller)

        #expect(openedURLs.openedURLs == [try url("https://example.com/donations")])
        #expect(controller.presentedViewController == nil)
    }
}
