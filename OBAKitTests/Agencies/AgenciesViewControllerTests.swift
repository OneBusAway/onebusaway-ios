//
//  AgenciesViewControllerTests.swift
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

// swiftlint:disable force_cast

@MainActor
private final class DialRecordingApplicationDelegate: NSObject, ApplicationDelegate {
    var uiApplication: UIApplication?
    var isIdleTimerDisabled: Bool = false
    var isRegisteredForRemoteNotifications: Bool = false
    var openedURLs: [URL] = []

    func applicationReloadRootInterface(_ app: Application) {}

    func canOpenURL(_ url: URL) -> Bool { true }

    func open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler completion: ((Bool) -> Void)?) {
        openedURLs.append(url)
        completion?(true)
    }
}

/// The classic layout's Agencies screen, which hosts the map panel's agencies
/// list, and the options each agency opens. Rows are counted on the hosted
/// `List`'s collection view. An option is run on the list's `AgenciesViewModel`
/// with the closures the controller hands the list, since the options sheet is
/// SwiftUI's. `OnDemandServicesListTests` covers when the on-demand option is offered.
@MainActor
@Suite(.serialized)
final class AgenciesViewControllerTests: OBATestCase {

    private var queue: OperationQueue!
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

    /// The screen, and a model like the one its list makes for itself.
    private func buildController(dataLoader: MockDataLoader? = nil) -> (AgenciesViewController, AgenciesViewModel) {
        let loader = dataLoader ?? MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: loader)
        let application = buildApplication(queue: queue, dataLoader: loader)
        return (AgenciesViewController(application: application), AgenciesViewModel(application: application))
    }

    /// Picks `action` from `agency`'s options, as the list does.
    private func pick(_ action: AgenciesViewModel.AgencyAction, for agency: AgencyWithCoverage, on viewModel: AgenciesViewModel, in controller: AgenciesViewController) {
        viewModel.perform(
            action,
            for: agency,
            showRoutes: controller.rootView.onSelectRoutes,
            showOnDemandServices: controller.rootView.onSelectOnDemandAgency,
            showWebsite: controller.rootView.onShowWebsite
        )
    }

    /// The agencies in `agencies_with_coverage.json`, optionally rewriting one agency's
    /// phone number or website URL in the payload's references.
    private func agencies(phone: String? = nil, url: String? = nil, forAgencyID agencyID: String = "3") throws -> [AgencyWithCoverage] {
        var json = try JSONSerialization.jsonObject(with: Fixtures.loadData(file: "agencies_with_coverage.json")) as! [String: Any]
        if phone != nil || url != nil {
            var data = json["data"] as! [String: Any]
            var references = data["references"] as! [String: Any]
            references["agencies"] = (references["agencies"] as! [[String: Any]]).map { agency in
                guard agency["id"] as? String == agencyID else { return agency }
                var agency = agency
                if let phone {
                    agency["phone"] = phone
                }
                if let url {
                    agency["url"] = url
                }
                return agency
            }
            data["references"] = references
            json["data"] = data
        }
        let payload = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[AgencyWithCoverage]>.self, from: payload).list
    }

    private func agency(id: String, phone: String? = nil, url: String? = nil) throws -> AgencyWithCoverage {
        try #require(try agencies(phone: phone, url: url, forAgencyID: id).first { $0.agencyID == id })
    }

    /// Agencies decoded from a payload whose references omit every agency,
    /// so each `AgencyWithCoverage.agency` IUO is nil.
    private func unresolvedAgencies() throws -> [AgencyWithCoverage] {
        var json = try JSONSerialization.jsonObject(with: Fixtures.loadData(file: "agencies_with_coverage.json")) as! [String: Any]
        var data = json["data"] as! [String: Any]
        var references = data["references"] as! [String: Any]
        references["agencies"] = [] as [Any]
        data["references"] = references
        json["data"] = data
        let payload = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[AgencyWithCoverage]>.self, from: payload).list
    }

    /// Puts `controller` on screen, where SwiftUI builds the list.
    private func show(_ controller: UIViewController) throws {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        controller.view.layoutIfNeeded()
    }

    /// Rows per section of the hosted `List`, or none when no list is on screen.
    /// Read from its collection view: SwiftUI's accessibility elements only exist
    /// while the simulator's accessibility runtime is on.
    private func listRows(in controller: UIViewController) -> [Int] {
        guard let collectionView = controller.view.nearestDescendantScrollView() as? UICollectionView else { return [] }
        collectionView.layoutIfNeeded()
        return (0..<collectionView.numberOfSections).map { collectionView.numberOfItems(inSection: $0) }
    }

    // MARK: - Options

    @Test func `An agency with a phone number offers its routes, website, a call and on-demand services`() throws {
        let (_, viewModel) = buildController()
        let pierce = try agency(id: "3")
        #expect(pierce.agency.phone == "(253)581-8000")

        viewModel.showOptions(for: pierce)

        #expect(viewModel.isShowingOptions)
        #expect(viewModel.optionsTitle == "Pierce Transit")
        #expect(viewModel.options(for: pierce).map(\.title) == ["Routes", "Open Website", "Call Agency", Strings.agenciesOnDemandServices])
    }

    @Test func `An agency with no phone number offers no call`() throws {
        let (_, viewModel) = buildController()
        let childrens = try agency(id: "98")
        #expect(childrens.agency.phone.isEmpty)

        #expect(viewModel.options(for: childrens).map(\.title) == ["Routes", "Open Website", Strings.agenciesOnDemandServices])
    }

    @Test func `Calling an agency dials its number`() throws {
        let (controller, viewModel) = buildController()
        let delegate = DialRecordingApplicationDelegate()
        controller.application.delegate = delegate

        // The application holds its delegate weakly.
        let pierce = try agency(id: "3")
        withExtendedLifetime(delegate) {
            pick(.callAgency, for: pierce, on: viewModel, in: controller)
        }

        #expect(delegate.openedURLs == [URL(string: "tel://2535818000")!])
        #expect(!viewModel.isShowingInvalidPhoneAlert)
    }

    @Test func `An agency phone number with no digits shows an error instead of dialing`() throws {
        let (controller, viewModel) = buildController()
        let delegate = DialRecordingApplicationDelegate()
        controller.application.delegate = delegate

        let pierce = try agency(id: "3", phone: "Ask the driver")
        withExtendedLifetime(delegate) {
            pick(.callAgency, for: pierce, on: viewModel, in: controller)
        }

        #expect(delegate.openedURLs.isEmpty)
        #expect(viewModel.isShowingInvalidPhoneAlert)
    }

    @Test func `On-demand services opens the services list`() throws {
        let (controller, viewModel) = buildController()
        let navigation = UINavigationController(rootViewController: controller)

        pick(.onDemandServices, for: try agency(id: "3"), on: viewModel, in: controller)

        #expect(navigation.viewControllers.count == 2)
        #expect(navigation.topViewController is OnDemandServicesListViewController)
    }

    @Test func `Routes opens the agency's route list, titled with its name`() throws {
        let (controller, viewModel) = buildController()
        let navigation = UINavigationController(rootViewController: controller)

        pick(.routes, for: try agency(id: "3"), on: viewModel, in: controller)

        let list = try #require(navigation.topViewController as? AgencyRoutesHostingController)
        #expect(navigation.viewControllers.count == 2)
        #expect(list.title == "Pierce Transit")
        #expect(list.rootView.model.agencyID == "3")
        #expect(list.navigationItem.searchController?.searchBar.placeholder == "Search routes")
    }

    /// The route list needs only the agency ID, so it opens even when the agency's
    /// details didn't resolve.
    @Test func `Routes opens for an unresolved agency, titled with its ID`() throws {
        let (controller, viewModel) = buildController()
        let navigation = UINavigationController(rootViewController: controller)
        let unresolved = try #require(unresolvedAgencies().first { $0.agencyID == "3" })

        pick(.routes, for: unresolved, on: viewModel, in: controller)

        let list = try #require(navigation.topViewController as? AgencyRoutesHostingController)
        #expect(list.title == "3")
    }

    @Test func `Typing in the route list's search field filters the list`() throws {
        let (controller, _) = buildController()
        let navigation = UINavigationController(rootViewController: controller)
        controller.showRoutes(try agency(id: "3"))
        let list = try #require(navigation.topViewController as? AgencyRoutesHostingController)
        let searchController = try #require(list.navigationItem.searchController)

        searchController.searchBar.text = "Tacoma"
        list.updateSearchResults(for: searchController)

        #expect(list.rootView.model.query == "Tacoma")
    }

    /// How each pick in `routeListWithSlowPicks` ended, by route ID.
    private final class PickRecorder {
        var started: [RouteID] = []
        var cancelled: [RouteID] = []
        var finished: [RouteID] = []
    }

    /// A route list whose picks wait for cancellation, five seconds at most, the way
    /// a pick waits for a slow stops-for-route response.
    private func routeListWithSlowPicks(_ recorder: PickRecorder) -> AgencyRoutesHostingController {
        let model = AgencyRoutesModel(agencyID: "3", agencyName: "Pierce Transit") { _ in [] }
        return AgencyRoutesHostingController(model: model, regionName: nil) { route, _ in
            recorder.started.append(route.id)
            let deadline = ContinuousClock.now + .seconds(5)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            if Task.isCancelled { recorder.cancelled.append(route.id) }
            recorder.finished.append(route.id)
        }
    }

    @Test func `Backing out of the route list cancels a pick still loading`() async throws {
        let recorder = PickRecorder()
        let list = routeListWithSlowPicks(recorder)
        let navigation = UINavigationController(rootViewController: UIViewController())
        try show(navigation)
        navigation.pushViewController(list, animated: false)
        await poll(until: { list.viewIfLoaded?.window != nil }, "the route list never appeared")

        list.rootView.onSelectRoute(try Fixtures.createRoute(id: "3_1"))
        await poll(until: { recorder.started == ["3_1"] }, "the pick never started")
        navigation.popViewController(animated: false)
        await poll(until: { recorder.finished == ["3_1"] }, timeout: .seconds(10), "the pick never finished")

        #expect(recorder.cancelled == ["3_1"])
    }

    @Test func `Picking another route cancels the first pick`() async throws {
        let recorder = PickRecorder()
        let list = routeListWithSlowPicks(recorder)

        list.rootView.onSelectRoute(try Fixtures.createRoute(id: "3_1"))
        await poll(until: { recorder.started == ["3_1"] }, "the first pick never started")
        list.rootView.onSelectRoute(try Fixtures.createRoute(id: "3_2"))
        await poll(until: { recorder.finished.contains("3_1") }, timeout: .seconds(10), "the first pick never finished")

        #expect(recorder.cancelled == ["3_1"])
        #expect(recorder.started == ["3_1", "3_2"])
    }

    /// Safari over the whole tab, as the classic tab has always opened an
    /// agency's site, rather than the sheet the map panel puts it in.
    @Test func `Opening an HTTP(S) agency website presents Safari`() async throws {
        let (controller, viewModel) = buildController()
        let delegate = DialRecordingApplicationDelegate()
        controller.application.delegate = delegate
        try show(controller)

        let pierce = try agency(id: "3", url: "https://www.piercetransit.org/")
        pick(.openWebsite, for: pierce, on: viewModel, in: controller)

        await poll(until: { controller.presentedViewController != nil }, "Open Website presented nothing")
        #expect(controller.presentedViewController is SFSafariViewController)
        #expect(viewModel.safariLink == nil)
        withExtendedLifetime(delegate) {
            #expect(delegate.openedURLs.isEmpty)
        }
    }

    /// The map panel hands the list nothing to show a web page with, so the
    /// page goes in the list's own Safari sheet.
    @Test func `With no host to show it, an HTTP(S) agency website goes in the list's Safari sheet`() throws {
        let (_, viewModel) = buildController()
        let pierce = try agency(id: "3", url: "https://www.piercetransit.org/")

        viewModel.perform(.openWebsite, for: pierce, showRoutes: { _ in }, showOnDemandServices: { _ in })

        #expect(viewModel.safariLink?.url == URL(string: "https://www.piercetransit.org/"))
    }

    @Test(arguments: ["mailto:info@piercetransit.org", "tel:+12535818000"])
    func `Opening a non-HTTP(S) external agency URL routes through application open`(urlString: String) throws {
        let (controller, viewModel) = buildController()
        let delegate = DialRecordingApplicationDelegate()
        controller.application.delegate = delegate

        let externalAgency = try agency(id: "3", url: urlString)
        withExtendedLifetime(delegate) {
            pick(.openWebsite, for: externalAgency, on: viewModel, in: controller)
        }

        #expect(viewModel.safariLink == nil)
        #expect(delegate.openedURLs == [try #require(URL(string: urlString))])
    }

    @Test(arguments: ["javascript:alert(1)", "data:text/html,<script>evil()</script>"])
    func `Opening a blocked agency website scheme is ignored without presenting Safari`(urlString: String) throws {
        let (controller, viewModel) = buildController()
        let delegate = DialRecordingApplicationDelegate()
        controller.application.delegate = delegate

        let blockedAgency = try agency(id: "3", url: urlString)
        withExtendedLifetime(delegate) {
            pick(.openWebsite, for: blockedAgency, on: viewModel, in: controller)
        }

        #expect(viewModel.safariLink == nil)
        #expect(delegate.openedURLs.isEmpty)
    }

    @Test func `Unresolved agency reference falls back to agency ID and offers no call`() throws {
        let (_, viewModel) = buildController()
        let unresolved = try #require(unresolvedAgencies().first { $0.agencyID == "3" })
        #expect(unresolved.agency == nil)

        viewModel.showOptions(for: unresolved)

        #expect(viewModel.optionsTitle == "3")
        #expect(viewModel.options(for: unresolved).map(\.title) == ["Routes", "Open Website", Strings.agenciesOnDemandServices])
    }

    @Test func `Opening website or on-demand services for unresolved agency is a no-op`() throws {
        let (controller, viewModel) = buildController()
        let delegate = DialRecordingApplicationDelegate()
        controller.application.delegate = delegate
        let navigation = UINavigationController(rootViewController: controller)
        let unresolved = try #require(unresolvedAgencies().first { $0.agencyID == "3" })

        withExtendedLifetime(delegate) {
            pick(.openWebsite, for: unresolved, on: viewModel, in: controller)
            pick(.onDemandServices, for: unresolved, on: viewModel, in: controller)
            pick(.callAgency, for: unresolved, on: viewModel, in: controller)
        }

        #expect(viewModel.safariLink == nil)
        #expect(delegate.openedURLs.isEmpty)
        #expect(!viewModel.isShowingInvalidPhoneAlert)
        #expect(navigation.viewControllers.count == 1)
    }

    // MARK: - List

    @Test func `Loaded agencies are listed by name, one row each`() async throws {
        let (controller, viewModel) = buildController()
        #expect(viewModel.agencies.isEmpty)

        await viewModel.reload()

        #expect(viewModel.agencies.map { $0.agency?.name } == [
            "City of Seattle", "Community Transit", "Everett Transit", "Intercity Transit",
            "Kingcounty Marine Divison", "Metro Transit", "Pierce Transit", "Seattle Children's Hospital",
            "SeattleCenterMonorail", "Sound Transit", "Washington State Ferries"
        ])
        #expect(!viewModel.isLoading)
        #expect(viewModel.loadError == nil)

        // The screen's own list loads the same agencies when it appears.
        try show(controller)
        await poll(until: { self.listRows(in: controller) == [11] }, "The list never showed the eleven agencies")
        #expect(listRows(in: controller) == [11])
    }

    @Test func `Tapping an agency opens its options`() async throws {
        let (_, viewModel) = buildController()
        await viewModel.reload()
        let pierce = try #require(viewModel.agencies.first { $0.agency?.name == "Pierce Transit" })
        #expect(!viewModel.isShowingOptions)

        viewModel.showOptions(for: pierce)

        #expect(viewModel.isShowingOptions)
        #expect(viewModel.selectedAgency?.agencyID == "3")
        #expect(viewModel.optionsTitle == "Pierce Transit")
    }

    // MARK: - Loading

    /// A failed load is kept for the error the list shows, with Retry.
    @Test func `A failed load keeps the error and lists no agencies`() async throws {
        let loader = MockDataLoader(testName: name)
        let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: failure) { request in
            request.url?.path.contains("agencies-with-coverage") == true
        })
        let (_, viewModel) = buildController(dataLoader: loader)

        await viewModel.reload()

        #expect((viewModel.loadError as NSError?)?.code == NSURLErrorTimedOut)
        #expect(viewModel.agencies.isEmpty)
        #expect(!viewModel.isLoading)
    }

    @Test func `Retrying after a failed load clears the error and lists the agencies`() async throws {
        let loader = MockDataLoader(testName: name)
        let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: failure) { request in
            request.url?.path.contains("agencies-with-coverage") == true
        })
        let (_, viewModel) = buildController(dataLoader: loader)
        await viewModel.reload()
        #expect(viewModel.loadError != nil)

        loader.replaceMappedResponses { loader in
            stubRegions(dataLoader: loader)
            Fixtures.stubAllAgencyAlerts(dataLoader: loader)
            stubAgenciesWithCoverage(dataLoader: loader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        }
        await viewModel.reload()

        #expect(viewModel.loadError == nil)
        #expect(viewModel.agencies.count == 11)
    }

    /// Leaving the screen cancels the load. That isn't a failure to show.
    @Test func `A load cancelled by leaving the screen is not shown as a failure`() async throws {
        let loader = MockDataLoader(testName: name)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) { request in
            request.url?.path.contains("agencies-with-coverage") == true
        })
        let (_, viewModel) = buildController(dataLoader: loader)

        let load = Task { await viewModel.reload() }
        load.cancel()
        await load.value

        #expect(viewModel.loadError == nil)
        #expect(!viewModel.isLoading)
    }

    private func agencyListRequests(_ loader: MockDataLoader) -> Int {
        loader.recordedRequestURLs.filter { $0.path.contains("agencies-with-coverage") }.count
    }

    /// Switching tabs before the first load ends cancels it, and the list is
    /// still empty when the rider comes back.
    @Test(.timeLimit(.minutes(1)))
    func `Coming back after a cancelled first load loads the agencies`() async throws {
        let loader = MockDataLoader(testName: name)
        loader.mock(hangs: { $0.url?.path.contains("agencies-with-coverage") == true })
        let (_, viewModel) = buildController(dataLoader: loader)

        let firstVisit = Task { await viewModel.loadIfNeeded() }
        await poll(until: { self.agencyListRequests(loader) == 1 }, "The first load never asked for the agencies")
        firstVisit.cancel()
        await firstVisit.value
        #expect(viewModel.agencies.isEmpty)
        #expect(viewModel.loadError == nil)

        loader.replaceMappedResponses { loader in
            stubRegions(dataLoader: loader)
            Fixtures.stubAllAgencyAlerts(dataLoader: loader)
            stubAgenciesWithCoverage(dataLoader: loader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        }
        await viewModel.loadIfNeeded()

        #expect(viewModel.agencies.count == 11)
        #expect(!viewModel.isLoading)
    }

    @Test func `Coming back after a finished load doesn't load again`() async throws {
        let loader = MockDataLoader(testName: name)
        let (_, viewModel) = buildController(dataLoader: loader)

        await viewModel.loadIfNeeded()
        #expect(viewModel.agencies.count == 11)
        loader.resetRecordedRequestURLs()
        await viewModel.loadIfNeeded()

        #expect(agencyListRequests(loader) == 0)
        #expect(viewModel.agencies.count == 11)
    }

    /// Only Retry loads again, so the error is still there to come back to.
    @Test func `Coming back after a failed load keeps the error`() async throws {
        let loader = MockDataLoader(testName: name)
        let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: failure) { request in
            request.url?.path.contains("agencies-with-coverage") == true
        })
        let (_, viewModel) = buildController(dataLoader: loader)

        await viewModel.loadIfNeeded()
        loader.resetRecordedRequestURLs()
        await viewModel.loadIfNeeded()

        #expect((viewModel.loadError as NSError?)?.code == NSURLErrorTimedOut)
        #expect(agencyListRequests(loader) == 0)
    }

    /// A request can fail with `URLError.cancelled` while the load's task is still
    /// running. That is a failure like any other, with Retry, not an empty list.
    @Test func `A request cancelled below the model fails the load`() async throws {
        let loader = MockDataLoader(testName: name)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) { request in
            request.url?.path.contains("agencies-with-coverage") == true
        })
        let (_, viewModel) = buildController(dataLoader: loader)

        await viewModel.reload()

        #expect((viewModel.loadError as? URLError)?.code == .cancelled)
        #expect(viewModel.agencies.isEmpty)
    }
}

// swiftlint:enable force_cast
