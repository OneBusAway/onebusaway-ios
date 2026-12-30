//
//  OBATestCase.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import ObjectiveC
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Pins the process to GMT once, for the lifetime of the test bundle.
///
/// This used to be set in `setUp` and undone in `tearDown`. `NSTimeZone.default`
/// is process-global, so under Swift Testing — which may run suites
/// concurrently — one suite's teardown could reset the zone out from under
/// another suite's running test. Setting it once and never resetting it removes
/// the race entirely, and is behaviourally identical for these tests: every
/// suite that inherited `OBATestCase` wanted GMT, and no test reads the
/// system zone (the Weather tests set their own calendar's zone explicitly).
private let pinnedToGMT: Void = {
    NSTimeZone.default = NSTimeZone(forSecondsFromGMT: 0) as TimeZone
}()

// Main-actor-isolated (inherited by every test suite that uses it): the
// frameworks under test are largely @MainActor, and this annotation makes the
// async initializer and any async test methods hop to main.
//
// This is a plain base class, not a suite in its own right — it declares no
// `@Test` methods. Swift Testing instantiates the *subclass* fresh for each of
// its test functions, so `init` runs per test exactly as `setUp` used to.
@MainActor
class OBATestCase {

    var userDefaults: UserDefaults!

    /// Root temporary directory unique to this test instance, automatically
    /// removed in `deinit`. Holds all file-backed test stores (`StopCacheDatabase`,
    /// `RegionsFileStorage`, `SavedArrivalsStore`) so parallel Swift Testing suites
    /// never contend on shared Application Support, Documents, or Caches files.
    nonisolated let temporaryDirectory: URL

    nonisolated private let createdSuitesLock = NSLock()
    nonisolated(unsafe) private var createdUserDefaultsSuites: Set<String> = []
    nonisolated private let directoryTracker: TemporaryDirectoryTracker
    private var trackedInstances: [TrackedLeakCandidate] = []

    /// Replaces `setUp`. Swift Testing calls this once per test function.
    init() async throws {
        _ = pinnedToGMT

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OBAKitTests.\(UUID().uuidString)", isDirectory: true)
        temporaryDirectory = tempDir
        directoryTracker = TemporaryDirectoryTracker(directory: tempDir)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        userDefaults = buildUserDefaults()
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)

        regionsAPIService = buildRegionsAPIService()

        obacoService = buildObacoService()

        restService = buildRESTService()
    }

    /// Replaces `tearDown`. Deliberately `nonisolated` and reading only
    /// `nonisolated` stored state, so it needs no `isolated deinit`.
    deinit {
        directoryTracker.markOwnerDeallocated()
        UserDefaults.standard.removePersistentDomain(forName: userDefaultsSuiteName)
        let extraSuites = createdSuitesLock.withLock { Array(createdUserDefaultsSuites) }
        for suite in extraSuites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    // MARK: - Test identity

    /// The running test's name. Stands in for `XCTestCase.name`, which the many
    /// `MockDataLoader(testName: name)` call sites used to get a label for
    /// unmocked-URL failure messages.
    nonisolated var name: String {
        Test.current?.name ?? "OBAKitTests"
    }

    // MARK: - User Defaults

    func buildUserDefaults(suiteName: String? = nil) -> UserDefaults {
        let resolvedSuite = suiteName ?? userDefaultsSuiteName
        if let suiteName {
            createdSuitesLock.withLock {
                _ = createdUserDefaultsSuites.insert(suiteName)
            }
        }
        return UserDefaults(suiteName: resolvedSuite)!
    }

    /// A defaults domain unique to this instance — and therefore, since Swift
    /// Testing builds a fresh instance per test, unique to each test.
    ///
    /// It was previously `String(describing: self)`, i.e. one domain shared by
    /// every test in a class. That was safe only because XCTest ran them one at
    /// a time; a per-instance domain holds regardless of how tests are
    /// scheduled. Suites that derive their own domains from this one (the
    /// Survey tests append `.state`, `.prioritization`, …) keep working, since
    /// this is a stored constant rather than a freshly computed value.
    nonisolated let userDefaultsSuiteName = "OBAKitTests.\(UUID().uuidString)"

    // MARK: - API Service Data

    let apiKey = "org.onebusaway.iphone.test"
    let uuid = "12345-12345-12345-12345-12345"
    let appVersion = "2018.12.31"

    // MARK: - Network/Obaco

    var obacoRegionID: Int {
        return 1
    }

    var obacoHost: String {
        return "alerts.example.com"
    }

    var obacoURL: URL {
        return URL(string: "https://\(obacoHost)")!
    }

    var obacoService: ObacoAPIService!

    func buildObacoService(networkQueue: OperationQueue? = nil, dataLoader: MockDataLoader? = nil) -> ObacoAPIService {
        let config = APIServiceConfiguration(baseURL: obacoURL, apiKey: apiKey, uuid: uuid, appVersion: appVersion, regionIdentifier: obacoRegionID)
        return ObacoAPIService(regionID: obacoRegionID, delegate: nil, configuration: config, dataLoader: dataLoader ?? MockDataLoader(testName: name))
    }

    // MARK: - Network/REST API Service

    let pugetSoundRegionIdentifier = 1

    var host: String { "www.example.com" }

    var baseURL: URL { URL(string: "https://\(host)")! }

    var surveyBaseURL: URL { URL(string: "https://onebusaway.co")! }

    var restService: RESTAPIService!

    func buildRESTService(
        dataLoader: MockDataLoader? = nil,
        onDemandSupport: OnDemandSupport = OnDemandSupport(),
        retryPolicy: RetryPolicy = .disabled
    ) -> RESTAPIService {
        let config = APIServiceConfiguration(baseURL: baseURL, apiKey: apiKey, uuid: uuid, appVersion: appVersion, regionIdentifier: pugetSoundRegionIdentifier, surveyBaseURL: surveyBaseURL)
        return RESTAPIService(config, dataLoader: dataLoader ?? MockDataLoader(testName: name), onDemandSupport: onDemandSupport, retryPolicy: retryPolicy)
    }

    // MARK: - Network Request Stubbing

    func stubAgenciesWithCoverage(dataLoader: MockDataLoader, baseURL: URL? = nil) {

        let host = baseURL?.absoluteString ?? "https://www.example.com/"

        dataLoader.mock(
            URLString: "\(host)api/where/agencies-with-coverage.json",
            with: Fixtures.loadData(file: "agencies_with_coverage.json")
        )
    }

    func stubRegions(dataLoader: MockDataLoader, fixtureFile: String = "regions-v3.json") {
        dataLoader.mock(
            URLString: "https://regions.example.com/regions-v3.json",
            with: Fixtures.loadData(file: fixtureFile)
        )
    }

    func stubRegionsJustPugetSound(dataLoader: MockDataLoader) {
        dataLoader.mock(
            URLString: "https://regions.example.com/regions-v3.json",
            with: Fixtures.loadData(file: "regions-just-puget-sound.json")
        )
    }

    // MARK: - Regions Services

    var regionsHost: String {
        return "regions.example.com"
    }

    var regionsPath: String {
        return "/regions-v3.json"
    }

    var regionsURLString: String {
        return "https://\(regionsHost)"
    }

    var regionsURL: URL {
        return URL(string: regionsURLString)!
    }

    var regionsAPIService: RegionsAPIService!

    func buildRegionsAPIService(dataLoader: MockDataLoader? = nil) -> RegionsAPIService {
        let configuration = APIServiceConfiguration(
            baseURL: regionsURL,
            apiKey: "org.onebusaway.iphone.test",
            uuid: "12345-12345-12345-12345-12345",
            appVersion: "2018.12.31",
            regionIdentifier: nil
        )

        return RegionsAPIService(
            configuration,
            dataLoader: dataLoader ?? MockDataLoader(testName: name)
        )
    }

    var bundledRegionsPath: String {
        let bundle = Bundle.main
        let path = bundle.path(forResource: "regions", ofType: "json")
        return path!
    }

    var regionsAPIPath: String {
        "/regions-v3.json"
    }

    // MARK: - Application

    /// Builds a fully-wired `Application` against stubbed regions +
    /// agencies-with-coverage for tests that need the real object graph
    /// (e.g. anything that constructs a view controller which reads
    /// `application.regionsService` / stores at init time).
    ///
    /// Test suites still own their own `queue` because a per-suite queue keeps
    /// `cancelAllOperations()` scoped to one test — Swift Testing builds a fresh
    /// suite instance per test function and releases it afterwards, so the
    /// cancellation lands in that instance's `deinit`.
    ///
    /// `onDemandSupport` defaults to a fresh instance, not `.shared`, so a
    /// probe that 404s in one suite can't mark the server unsupported in another.
    /// For the same reason each application gets its own in-memory stop cache.
    ///
    /// `transport` replaces `dataLoader` as the app's network — a
    /// `GatedDataLoader` wrapping it, say. Stubs still register on `dataLoader`.
    func buildApplication(
        queue: OperationQueue,
        dataLoader: MockDataLoader,
        transport: URLDataLoader? = nil,
        bundledRegionsFilePath: String? = nil,
        onDemandSupport: OnDemandSupport = OnDemandSupport(),
        retryPolicy: RetryPolicy = .disabled,
        regionsFileStorage: RegionsFileStorageProtocol? = nil,
        savedArrivals: SavedArrivalsStore? = nil,
        stopSearchAcronyms: [RegionIdentifier: StopSearchAcronyms] = [:]
    ) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)

        let config = makeAppConfig(
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsFilePath ?? Fixtures.path(to: "regions-v3.json"),
            dataLoader: transport ?? dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name,
            stopSearchAcronyms: stopSearchAcronyms,
            onDemandSupport: onDemandSupport,
            savedArrivals: savedArrivals,
            retryPolicy: retryPolicy,
            regionsFileStorage: regionsFileStorage
        )

        let application = Application(config: config)
        application.intentDonor = FakeIntentDonor()
        application.bookmarkIntentDonations = BookmarkIntentDonations(
            store: application.userDataStore,
            userDefaults: application.userDefaults,
            regionID: { [weak application] in application?.currentRegion?.regionIdentifier },
            donor: { [weak application] in application?.intentDonor }
        )
        return application
    }

    // MARK: - Isolated Storage & AppConfig

    /// Directory inside `temporaryDirectory` for this test's stop-cache SQLite files.
    nonisolated var stopCacheDirectory: URL {
        temporaryDirectory.appendingPathComponent("StopCache", isDirectory: true)
    }

    /// Directory inside `temporaryDirectory` for this test's `RegionsFileStorage`.
    nonisolated var regionsStorageDirectory: URL {
        temporaryDirectory.appendingPathComponent("RegionsStorage", isDirectory: true)
    }

    /// Directory inside `temporaryDirectory` for this test's `SavedArrivalsStore`.
    nonisolated var savedArrivalsDirectory: URL {
        temporaryDirectory.appendingPathComponent("SavedArrivals", isDirectory: true)
    }

    /// Builds an isolated `RegionsFileStorage` rooted inside `temporaryDirectory`.
    func makeRegionsFileStorage() -> RegionsFileStorage {
        RegionsFileStorage(baseDirectory: regionsStorageDirectory)
    }

    /// Builds an isolated `SavedArrivalsStore` rooted inside `temporaryDirectory`.
    func makeSavedArrivalsStore() -> SavedArrivalsStore {
        SavedArrivalsStore(directory: savedArrivalsDirectory)
    }

    /// Builds an isolated `AppConfig` backed by this instance's per-test
    /// `stopCacheDatabase`, `regionsFileStorage`, `onDemandSupport`, and `userDefaults`.
    func makeAppConfig(
        regionsBaseURL: URL? = nil,
        apiKey: String? = nil,
        appVersion: String? = nil,
        userDefaults: UserDefaults? = nil,
        analytics: Analytics? = nil,
        queue: OperationQueue,
        locationService: LocationService,
        bundledRegionsFilePath: String? = nil,
        regionsAPIPath: String? = nil,
        dataLoader: URLDataLoader,
        fixedRegionName: String? = nil,
        fixedRegionOBABaseURL: URL? = nil,
        defaultArrivalDepartureFilter: ArrivalDepartureFilter = .all,
        launchRouteID: String? = nil,
        stopSearchAcronyms: [RegionIdentifier: StopSearchAcronyms] = [:],
        onDemandSupport: OnDemandSupport = OnDemandSupport(),
        stopCacheDatabase: StopCacheDatabase? = nil,
        savedArrivals: SavedArrivalsStore? = nil,
        retryPolicy: RetryPolicy = .standard,
        regionsFileStorage: RegionsFileStorageProtocol? = nil
    ) -> AppConfig {
        AppConfig(
            regionsBaseURL: regionsBaseURL ?? regionsURL,
            apiKey: apiKey ?? self.apiKey,
            appVersion: appVersion ?? self.appVersion,
            userDefaults: userDefaults ?? self.userDefaults,
            analytics: analytics,
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsFilePath ?? bundledRegionsPath,
            regionsAPIPath: regionsAPIPath ?? self.regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: fixedRegionName,
            fixedRegionOBABaseURL: fixedRegionOBABaseURL,
            defaultArrivalDepartureFilter: defaultArrivalDepartureFilter,
            launchRouteID: launchRouteID,
            stopSearchAcronyms: stopSearchAcronyms,
            onDemandSupport: onDemandSupport,
            stopCacheDatabase: stopCacheDatabase ?? makeStopCacheDatabase(),
            savedArrivals: savedArrivals,
            retryPolicy: retryPolicy,
            regionsFileStorage: regionsFileStorage ?? makeRegionsFileStorage()
        )
    }

    // MARK: - Stop Cache

    /// An isolated stop cache for `AppConfig(stopCacheDatabase:)`.
    ///
    /// Without one, `Application` opens `Application Support/stop_cache.sqlite`,
    /// a file shared by every `Application` in the process. Suites run in
    /// parallel, so one test's clear or save lands in the middle of another's,
    /// and writes fail with "database is locked" (#1819).
    ///
    /// Defaults to a unique SQLite file inside `temporaryDirectory` with this
    /// instance's isolated `userDefaults` so tests exercise real file-backed
    /// SQLite persistence without shared file contention. Pass `inMemory: true`
    /// when an in-memory database is specifically desired.
    func makeStopCacheDatabase(inMemory: Bool = false) -> StopCacheDatabase {
        let database: StopCacheDatabase
        if inMemory {
            // swiftlint:disable:next force_try
            database = try! StopCacheDatabase(inMemory: true, userDefaults: userDefaults)
        } else {
            // swiftlint:disable:next force_try
            try! FileManager.default.createDirectory(at: stopCacheDirectory, withIntermediateDirectories: true)
            let dbPath = stopCacheDirectory.appendingPathComponent("stop_cache-\(UUID().uuidString).sqlite").path
            // swiftlint:disable:next force_try
            database = try! StopCacheDatabase(databasePath: dbPath, userDefaults: userDefaults)
        }
        directoryTracker.attach(to: database)
        return database
    }

    /// Empties the stop cache for `application`'s current region.
    func clearStopCache(for application: Application) {
        guard let regionId = application.currentRegion?.regionIdentifier else { return }
        application.stopCacheRepository?.clearCache(regionId: regionId)
    }

    // MARK: - Surveys

    @MainActor
    func buildSurveyService(dataLoader: MockDataLoader? = nil) -> SurveyService {
        let config = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: pugetSoundRegionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        let apiService = RESTAPIService(config, dataLoader: dataLoader ?? MockDataLoader(testName: name), retryPolicy: .disabled)
        let store = UserDefaultsStore(userDefaults: buildUserDefaults())
        return SurveyService(apiService: apiService, userDataStore: store)
    }

    // MARK: - Concurrency helpers

    /// Lets pending `@MainActor` tasks run. Because the main actor runs jobs
    /// in FIFO order, awaiting a newly scheduled main-actor task guarantees
    /// that any tasks enqueued before it have finished executing.
    func drainMainActor() async {
        await Task { @MainActor in }.value
    }

    // MARK: - Memory Leak Tracking

    private struct TrackedLeakCandidate {
        weak var instance: AnyObject?
        let description: String
        let sourceLocation: SourceLocation
    }

    /// Registers `instance` to be verified as deallocated when `assertNoMemoryLeaks()`
    /// runs (or returns its weak wrapper for inline inspection).
    func trackForMemoryLeak(
        _ instance: AnyObject,
        description: String? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let label = description ?? String(describing: type(of: instance))
        trackedInstances.append(
            TrackedLeakCandidate(instance: instance, description: label, sourceLocation: sourceLocation)
        )
    }

    /// Drains pending main-actor work and asserts that every object passed to
    /// `trackForMemoryLeak(_:description:sourceLocation:)` has been deallocated.
    @discardableResult
    func assertNoMemoryLeaks(recordIssues: Bool = true) async -> [String] {
        await drainMainActor()
        // A second main-actor hop lets weak/deinit cleanup tasks complete.
        await drainMainActor()

        var leaked: [String] = []
        for candidate in trackedInstances where candidate.instance != nil {
            leaked.append(candidate.description)
            if recordIssues {
                Issue.record(
                    "Memory leak detected: \(candidate.description) was not deallocated.",
                    sourceLocation: candidate.sourceLocation
                )
            }
        }
        trackedInstances.removeAll()
        return leaked
    }
}

/// Defers removing `temporaryDirectory` until both the owning `OBATestCase`
/// and every `StopCacheDatabase` it created have deallocated, so GRDB/SQLite
/// closes its connections before the underlying `.sqlite` files are unlinked.
nonisolated private final class TemporaryDirectoryTracker: @unchecked Sendable {
    private let directory: URL
    private let lock = NSLock()
    private var liveDatabaseCount = 0
    private var ownerDeallocated = false

    private final class AssociatedKey: Sendable {}
    private static let associatedObjectKey = AssociatedKey()

    init(directory: URL) {
        self.directory = directory
    }

    func attach(to database: StopCacheDatabase) {
        lock.withLock {
            liveDatabaseCount += 1
        }
        let token = DatabaseReleaseToken(tracker: self)
        objc_setAssociatedObject(
            database,
            Unmanaged.passUnretained(Self.associatedObjectKey).toOpaque(),
            token,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    func markOwnerDeallocated() {
        let shouldRemove = lock.withLock {
            ownerDeallocated = true
            return liveDatabaseCount == 0
        }
        if shouldRemove {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    fileprivate func databaseDidDeallocate() {
        let shouldRemove = lock.withLock {
            liveDatabaseCount -= 1
            return ownerDeallocated && liveDatabaseCount == 0
        }
        if shouldRemove {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

nonisolated private final class DatabaseReleaseToken {
    private let tracker: TemporaryDirectoryTracker

    init(tracker: TemporaryDirectoryTracker) {
        self.tracker = tracker
    }

    deinit {
        tracker.databaseDidDeallocate()
    }
}
