//
//  StopAnnotationViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class StopAnnotationViewTests: OBATestCase {

    // MARK: - Test Delegate

    private final class MockStopAnnotationDelegate: NSObject, StopAnnotationDelegate {
        var bookmarkedStopIDs: Set<String> = []
        var alertStopIDs: Set<String> = []
        var shouldHideExtraStopAnnotationData: Bool = false
        var clustersStops: Bool = true
        let iconFactory: StopIconFactory

        init(themeColors: ThemeColors = ThemeColors()) {
            self.iconFactory = StopIconFactory(
                iconSize: ThemeMetrics.defaultMapAnnotationSize,
                themeColors: themeColors
            )
            super.init()
        }

        func isStopBookmarked(_ stop: Stop) -> Bool {
            bookmarkedStopIDs.contains(stop.id)
        }

        func hasAlert(for stop: Stop) -> Bool {
            alertStopIDs.contains(stop.id)
        }
    }

    // MARK: - Fixtures

    private func makeStop(
        id: String = "1_100",
        name: String = "Westlake Station",
        code: String = "100",
        direction: Direction = .n,
        routeIDs: [String] = []
    ) throws -> Stop {
        let dict: [String: Any] = [
            "id": id,
            "name": name,
            "code": code,
            "direction": direction.canonicalAbbreviation ?? "",
            "lat": 47.6114,
            "lon": -122.3375,
            "locationType": 0,
            "routeIds": routeIDs,
            "routes": [],
            "wheelchairBoarding": "ACCESSIBLE"
        ]
        return try Fixtures.dictionaryToModel(type: Stop.self, dictionary: dict)
    }

    private func makeBookmark(name: String = "Morning Commute", stop: Stop) -> Bookmark {
        Bookmark(name: name, regionIdentifier: 1, stop: stop)
    }

    // MARK: - Initialization & Defaults

    @Test func `Init configures accessibility element, button trait, and label stack`() throws {
        let stop = try makeStop()
        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")

        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityTraits.contains(.button))
        #expect(view.titleLabel.numberOfLines == StopAnnotationView.LabelTypography.maxLines)
        #expect(view.titleLabel.lineBreakMode == .byTruncatingTail)
        #expect(!view.titleLabel.adjustsFontSizeToFitWidth)
        #expect(view.titleLabel.textAlignment == .center)
    }

    // MARK: - Reuse Lifecycle

    @Test func `prepareForReuse resets annotation-derived state`() throws {
        let stop = try makeStop(name: "3rd Ave & Pike St")
        let delegate = MockStopAnnotationDelegate()
        delegate.shouldHideExtraStopAnnotationData = true
        delegate.clustersStops = true

        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        view.delegate = delegate
        view.annotation = stop
        view.prepareForDisplay()

        #expect(view.isHidingExtraStopAnnotationData)
        #expect(view.accessibilityLabel != nil)

        view.annotation = nil
        view.prepareForReuse()

        #expect(view.titleLabel.attributedText == nil)
        #expect(view.accessibilityLabel == nil)
        #expect(view.accessibilityValue == nil)
        #expect(view.image != nil)
    }

    // MARK: - Delegate Integration

    @Test func `Delegate controls extra stop annotation data visibility`() throws {
        let stop = try makeStop()
        let delegate = MockStopAnnotationDelegate()
        delegate.shouldHideExtraStopAnnotationData = false

        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        view.delegate = delegate
        view.annotation = stop
        view.prepareForDisplay()
        #expect(!view.isHidingExtraStopAnnotationData)

        delegate.shouldHideExtraStopAnnotationData = true
        view.annotation = stop
        view.prepareForDisplay()
        #expect(view.isHidingExtraStopAnnotationData)
    }

    @Test func `Delegate clustersStops toggles clusteringIdentifier for stop annotations`() throws {
        let stop = try makeStop()
        let delegate = MockStopAnnotationDelegate()
        delegate.clustersStops = true

        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        view.delegate = delegate
        view.annotation = stop
        view.prepareForDisplay()
        #expect(view.clusteringIdentifier != nil)

        delegate.clustersStops = false
        view.annotation = stop
        view.prepareForDisplay()
        #expect(view.clusteringIdentifier == nil)
    }

    @Test func `Bookmarked stop and Bookmark annotation render distinct images from unbookmarked stop`() throws {
        let stop = try makeStop(id: "1_500", name: "Capitol Hill")
        let delegate = MockStopAnnotationDelegate()

        let unbookmarkedView = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        unbookmarkedView.delegate = delegate
        unbookmarkedView.annotation = stop
        unbookmarkedView.prepareForDisplay()
        let unbookmarkedData = unbookmarkedView.image?.pngData()

        delegate.bookmarkedStopIDs.insert(stop.id)
        let bookmarkedView = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        bookmarkedView.delegate = delegate
        bookmarkedView.annotation = stop
        bookmarkedView.prepareForDisplay()
        let bookmarkedData = bookmarkedView.image?.pngData()

        #expect(unbookmarkedData != nil)
        #expect(bookmarkedData != nil)
        #expect(unbookmarkedData != bookmarkedData)

        let bookmark = makeBookmark(stop: stop)
        let bookmarkView = StopAnnotationView(annotation: bookmark, reuseIdentifier: "bookmark")
        bookmarkView.delegate = delegate
        bookmarkView.annotation = bookmark
        bookmarkView.prepareForDisplay()
        #expect(bookmarkView.image != nil)
    }

    @Test func `Alerted stop updates alert semantics and accessibilityValue`() throws {
        let stop = try makeStop(id: "1_777", name: "University District")
        let delegate = MockStopAnnotationDelegate()

        let normalView = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        normalView.delegate = delegate
        normalView.annotation = stop
        normalView.prepareForDisplay()

        delegate.alertStopIDs.insert(stop.id)
        let alertedView = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        alertedView.delegate = delegate
        alertedView.annotation = stop
        alertedView.prepareForDisplay()

        #expect(delegate.hasAlert(for: stop))
        #expect(alertedView.accessibilityValue != normalView.accessibilityValue)
    }

    /// A pin works out its alert when it is shown. One already on screen when
    /// alerts load has to be told, or VoiceOver reads it as having none.
    @Test func `Refreshing a shown pin picks up an alert that loaded since`() throws {
        let stop = try makeStop(id: "1_778", name: "Pioneer Square")
        let delegate = MockStopAnnotationDelegate()
        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        view.delegate = delegate
        view.annotation = stop
        view.prepareForDisplay()
        #expect(view.accessibilityValue == nil)

        delegate.alertStopIDs.insert(stop.id)
        view.refreshAlert()

        #expect(view.hasAlert)
        #expect(view.accessibilityValue == StopAnnotationView.alertState(hasAlert: true))
    }

    @Test func `Refreshing a bookmark pin reads its stop's alert`() throws {
        let stop = try makeStop(id: "1_779", name: "Westlake")
        let bookmark = makeBookmark(stop: stop)
        let delegate = MockStopAnnotationDelegate()
        let view = StopAnnotationView(annotation: bookmark, reuseIdentifier: "bookmark")
        view.delegate = delegate
        view.annotation = bookmark
        view.prepareForDisplay()

        delegate.alertStopIDs.insert(stop.id)
        view.refreshAlert()

        #expect(view.hasAlert)
    }

    // MARK: - Dynamic Type & Typography Clamping

    @Test(arguments: [
        UIContentSizeCategory.extraSmall,
        UIContentSizeCategory.small,
        UIContentSizeCategory.medium,
        UIContentSizeCategory.large,
        UIContentSizeCategory.extraLarge,
        UIContentSizeCategory.extraExtraLarge,
        UIContentSizeCategory.extraExtraExtraLarge,
        UIContentSizeCategory.accessibilityMedium,
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge
    ])
    func `Title label font point size stays clamped within LabelTypography bounds`(
        category: UIContentSizeCategory
    ) throws {
        let stop = try makeStop(name: "Pioneer Square")
        let delegate = MockStopAnnotationDelegate()
        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        view.delegate = delegate
        view.annotation = stop
        view.prepareForDisplay()

        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let scaledFont = view.scaledLabelFont(for: stop.name, compatibleWith: traits)

        #expect(scaledFont.pointSize >= StopAnnotationView.LabelTypography.minimumPointSize)
        #expect(scaledFont.pointSize <= StopAnnotationView.LabelTypography.maximumPointSize)
    }

    @Test func `Title label attributed string applies stroke width for legibility`() throws {
        let stop = try makeStop(name: "Montlake")
        let bookmark = makeBookmark(name: "Montlake", stop: stop)
        let delegate = MockStopAnnotationDelegate()
        let view = StopAnnotationView(annotation: bookmark, reuseIdentifier: "bookmark")
        view.delegate = delegate
        view.annotation = bookmark
        view.prepareForDisplay()

        let attributed = try #require(view.titleLabel.attributedText)
        try #require(attributed.length > 0)
        let strokeWidth = attributed.attribute(.strokeWidth, at: 0, effectiveRange: nil) as? NSNumber

        #expect(strokeWidth?.doubleValue == Double(StopAnnotationView.LabelTypography.strokeWidth))
    }

    // MARK: - Accessibility Labels & Route Context

    @Test func `Static accessibilityLabel resolves Stop, Bookmark, and non-stop annotations`() throws {
        let stop = try makeStop(name: "3rd & Union", direction: .s)
        let bookmark = makeBookmark(name: "Work Stop", stop: stop)
        let generic = MKPointAnnotation()
        generic.title = "Custom Pin"

        #expect(StopAnnotationView.accessibilityLabel(for: stop) == Formatters.formattedAccessibilityLabel(stop: stop))
        #expect(StopAnnotationView.accessibilityLabel(for: bookmark) != nil)
        #expect(StopAnnotationView.accessibilityLabel(for: generic) == nil)
        #expect(StopAnnotationView.accessibilityLabel(for: nil) == nil)
    }

    @Test func `Accessibility label getter dynamically tracks current annotation`() throws {
        let stop1 = try makeStop(id: "1_1", name: "First Ave")
        let stop2 = try makeStop(id: "1_2", name: "Second Ave")
        let view = StopAnnotationView(annotation: stop1, reuseIdentifier: "stop")

        #expect(view.accessibilityLabel == Formatters.formattedAccessibilityLabel(stop: stop1))

        view.annotation = stop2
        #expect(view.accessibilityLabel == Formatters.formattedAccessibilityLabel(stop: stop2))
    }

    @Test func `Accessibility hint matches static StopAnnotationView hint`() throws {
        let stop = try makeStop()
        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        #expect(view.accessibilityHint == StopAnnotationView.accessibilityHint)
    }

    // MARK: - Route Context

    @Test func `routeContext returns nil for empty stop and retains direction when present`() throws {
        let emptyStop = try makeStop(id: "1_1", direction: .unknown, routeIDs: [])
        #expect(StopAnnotationView.routeContext(for: emptyStop) == nil)

        let directionOnlyStop = try makeStop(id: "1_2", direction: .n, routeIDs: [])
        let directionContext = StopAnnotationView.routeContext(for: directionOnlyStop)
        #expect(directionContext != nil)
    }

    @Test func `Updating annotation from Stop to Bookmark updates titleLabel and accessibilityLabel`() throws {
        let stop = try makeStop(id: "1_900", name: "Columbia City")
        let bookmark = makeBookmark(name: "Evening Train", stop: stop)
        let delegate = MockStopAnnotationDelegate()

        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        view.delegate = delegate
        view.annotation = stop
        let stopA11y = view.accessibilityLabel

        view.annotation = bookmark
        let bookmarkA11y = view.accessibilityLabel

        #expect(stopA11y != nil)
        #expect(bookmarkA11y != nil)
        #expect(stopA11y != bookmarkA11y)
    }

    @Test func `Annotation size updates frame`() throws {
        let stop = try makeStop(name: "Mount Baker")
        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        let customSize: CGFloat = 36.0
        view.annotationSize = customSize

        #expect(view.frame.size.width == customSize)
        #expect(view.frame.size.height == customSize)
    }

    // MARK: - Non-Stop Annotation Fallback

    @Test func `Setting non-stop MKAnnotation clears stop-specific state without crashing`() throws {
        let stop = try makeStop(name: "SODO")
        let delegate = MockStopAnnotationDelegate()
        let view = StopAnnotationView(annotation: stop, reuseIdentifier: "stop")
        view.delegate = delegate
        view.annotation = stop
        view.prepareForDisplay()

        let genericPin = MKPointAnnotation()
        genericPin.title = "Drop Pin"
        view.prepareForReuse()
        view.annotation = genericPin
        view.prepareForDisplay()

        #expect(view.accessibilityLabel == nil)
        #expect(view.accessibilityValue == nil)
    }

    // MARK: - Alerts Loading

    /// The SwiftUI map has no annotation views to refresh, so it draws its pins
    /// again on this.
    @Test func `An alerts update tells the SwiftUI map to draw its pins again`() {
        let dataLoader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        let queue = OperationQueue()
        defer { queue.cancelAllOperations() }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        var posts = 0
        let token = NotificationCenter.default.addObserver(forName: .mapStopAlertsDidChange, object: application.mapRegionManager, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        application.mapRegionManager.agencyAlertsUpdated()

        #expect(posts == 1)
    }
}
