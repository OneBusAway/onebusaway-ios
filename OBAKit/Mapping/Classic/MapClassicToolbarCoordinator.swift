//
//  MapClassicToolbarCoordinator.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import MapKit
import OBAKitCore
import SwiftUI
import UIKit

/// Owns the classic map's floating hover-bar controls, mirrored vertical-bar items,
/// weather display, basemap layer badge, and map-data loading indicator.
@MainActor
final class MapClassicToolbarCoordinator {

    private let application: Application
    private let viewModel: MapViewModel
    private var cancellables = Set<AnyCancellable>()
    private var weatherDisplay: WeatherDisplay?

    /// Called when the rider taps the center-on-location control.
    var onCenterUserLocation: (() -> Void)?

    /// Called when the rider taps the basemap / layers button.
    var onToggleMapType: (() -> Void)?

    /// Called to present the weather detail popup controller.
    var onPresentWeather: ((UIViewController) -> Void)?

    // MARK: - Controls

    private(set) lazy var locationButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(Icons.nearMe, for: .normal)
        button.addAction(UIAction { [weak self] _ in
            self?.onCenterUserLocation?()
        }, for: .touchUpInside)
        button.accessibilityLabel = OBALoc(
            "map_controller.center_user_location",
            value: "Center map on current location",
            comment: "Map controller for centering the map on the user's current location."
        )
        return button
    }()

    private(set) lazy var weatherButton: UIButton = {
        var config = UIButton.Configuration.plain()
        config.imagePlacement = .top
        config.title = "—"
        // The toolbar pins this button to 42pt (see the width constraint below),
        // and `.plain()` ships nonzero horizontal insets that the old
        // `UIButton(type: .system)` did not have. Zero the horizontal insets only.
        // See: https://github.com/OneBusAway/onebusaway-ios/issues/1344
        config.contentInsets.leading = 0
        config.contentInsets.trailing = 0
        let button = UIButton(configuration: config)
        // The title can't grow past what fits in 42pt, so it stops at the largest
        // non-accessibility size; beyond that the large content viewer (set up
        // with the toolbar) shows it full size. The font has to be built against
        // the button's own traits — `preferredFont(forTextStyle:)` alone reads the
        // app-wide size and ignores this cap.
        button.maximumContentSizeCategory = .extraExtraExtraLarge
        button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak button] incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: button?.traitCollection).bold
            return outgoing
        }
        // No `adjustsFontSizeToFitWidth` here, deliberately. Autoshrink only acts
        // on a label pinned to one line, and a `UIButton.Configuration` title is
        // not — so setting it shrinks nothing while reading as though the width
        // problem were handled. `7f2c1b8b` added it in 2019, #1318's Configuration
        // switch dropped it, and #1357 restored it; it has been inert since.
        //
        // It was never what fixed #1344 either: `18°` wrapped because `.plain()`
        // insets ate the 42pt, which the block above corrects.
        //
        // Making it real needs `titleLabel?.numberOfLines = 1` alongside it, which
        // trades wrapping for truncation when the scale floor still doesn't fit.
        // That is a visible change to a 42pt toolbar button and wants a device.
        button.addAction(UIAction { [weak self] _ in
            self?.showWeather()
        }, for: .touchUpInside)
        button.accessibilityLabel = OBALoc(
            "map_controller.show_weather_button",
            value: "Show Weather Forecast",
            comment: "Accessibility label for a button that provides the current forecast"
        )
        return button
    }()

    private(set) lazy var toggleMapTypeButton: UIButton = {
        let button = UIButton(type: .system)
        button.addAction(UIAction { [weak self] _ in
            self?.onToggleMapType?()
        }, for: .touchUpInside)
        button.accessibilityLabel = MapTypeButtonPresentation.accessibilityLabel

        button.addSubview(mapLayerBadge)
        NSLayoutConstraint.activate([
            mapLayerBadge.topAnchor.constraint(equalTo: button.topAnchor, constant: 2),
            mapLayerBadge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
            mapLayerBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 15),
            mapLayerBadge.heightAnchor.constraint(equalToConstant: 15),
        ])

        return button
    }()

    /// The active-layer count on the basemap button.
    private(set) lazy var mapLayerBadge: UILabel = {
        let label = UILabel.autolayoutNew()
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .bold), maximumPointSize: 13)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = MapTypeButtonPresentation.badgeTextColor
        label.textAlignment = .center
        label.backgroundColor = ThemeColors.shared.brand
        label.layer.cornerRadius = 7.5
        label.layer.masksToBounds = true
        label.isHidden = true
        label.isUserInteractionEnabled = false
        label.isAccessibilityElement = false
        return label
    }()

    private(set) lazy var toolbar: HoverBar = {
        let hover = HoverBar.autolayoutNew()
        hover.tintColor = ThemeColors.shared.label
        hover.stackView.addArrangedSubview(locationButton)

        locationButton.isHidden = !application.locationService.isLocationUseAuthorized

        hover.stackView.addArrangedSubview(HoverBarSeparator())
        hover.stackView.addArrangedSubview(toggleMapTypeButton)
        updateMapTypeButton(mapType: viewModel.mapType)

        if application.features.obaco == .running {
            hover.stackView.addArrangedSubview(HoverBarSeparator())
            hover.stackView.addArrangedSubview(weatherButton)
        }

        MapViewController.configureLargeContentViewer(on: hover, buttons: [locationButton, toggleMapTypeButton, weatherButton])

        return hover
    }()

    /// The hover bar's controls as system toolbar items, for a vertical bar.
    private(set) lazy var verticalBarItems: MapToolbarItems = {
        let items = MapToolbarItems(
            location: locationButton,
            mapLayers: toggleMapTypeButton,
            weather: weatherButton,
            showsWeather: application.features.obaco == .running
        )
        items.setLocationAvailable(application.locationService.isLocationUseAuthorized)
        return items
    }()

    // MARK: - Loading Indicator

    private(set) lazy var loadingIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.color = ThemeColors.shared.brand
        indicator.hidesWhenStopped = true
        return indicator
    }()

    var loadingIndicatorTimer: Timer?

    /// Map data loads that have started and not finished. Loads overlap, so the
    /// spinner stays up until the last one finishes, not the first (#2353).
    private(set) var dataLoadsInFlight = 0

    // MARK: - Init / Deinit

    init(application: Application, viewModel: MapViewModel) {
        self.application = application
        self.viewModel = viewModel
    }

    isolated deinit {
        tearDown()
    }

    /// Invalidates any pending loading-indicator timer and releases Combine subscriptions.
    func tearDown() {
        loadingIndicatorTimer?.invalidate()
        loadingIndicatorTimer = nil
        cancellables.removeAll()
    }

    // MARK: - Setup & Bindings

    /// Inserts the floating hover bar above `mapView` and activates its top-right layout constraints.
    func installToolbar(in containerView: UIView, above mapView: MKMapView) {
        containerView.insertSubview(toolbar, aboveSubview: mapView)

        NSLayoutConstraint.activate([
            toolbar.trailingAnchor.constraint(equalTo: containerView.safeAreaLayoutGuide.trailingAnchor, constant: -ThemeMetrics.controllerMargin),
            toolbar.topAnchor.constraint(equalTo: containerView.safeAreaLayoutGuide.topAnchor, constant: ThemeMetrics.controllerMargin),
            toolbar.widthAnchor.constraint(equalToConstant: 42.0),
            locationButton.heightAnchor.constraint(equalTo: locationButton.widthAnchor),
            toggleMapTypeButton.heightAnchor.constraint(equalTo: toggleMapTypeButton.widthAnchor),
        ])
    }

    /// Subscribes to `viewModel` weather and basemap updates.
    func bind(onMapTypeChanged: @escaping (MapBaseType) -> Void) {
        viewModel.$weatherDisplay
            .sink { [weak self] display in
                self?.applyWeatherDisplay(display)
            }
            .store(in: &cancellables)

        viewModel.$mapType
            .sink { [weak self] mapType in
                guard let self else { return }
                onMapTypeChanged(mapType)
                self.updateMapTypeButton(mapType: mapType)
            }
            .store(in: &cancellables)
    }

    // MARK: - State Updates

    func setLocationAvailable(_ available: Bool) {
        locationButton.isHidden = !available
        verticalBarItems.setLocationAvailable(available)
    }

    func updateMapTypeButton(mapType: MapBaseType? = nil) {
        let resolvedType = mapType ?? viewModel.mapType
        let layerCount = application.mapRegionManager.enabledMapLayerCount
        toggleMapTypeButton.setImage(UIImage(systemName: MapTypeButtonPresentation.symbolName(for: resolvedType)), for: .normal)
        toggleMapTypeButton.accessibilityValue = MapTypeButtonPresentation.accessibilityValue(
            mapType: resolvedType,
            layerCount: layerCount
        )
        verticalBarItems.updateMapLayers(
            image: toggleMapTypeButton.image(for: .normal),
            accessibilityValue: toggleMapTypeButton.accessibilityValue,
            layerCount: layerCount
        )
    }

    func updateMapLayerBadge() {
        let count = application.mapRegionManager.enabledMapLayerCount
        mapLayerBadge.text = String(count)
        mapLayerBadge.isHidden = count == 0
        updateMapTypeButton()
    }

    func dataLoadingStarted() {
        dataLoadsInFlight += 1
        // A load that overlaps another rides on the timer the first one started.
        guard dataLoadsInFlight == 1 else { return }

        // Never orphan a scheduled timer: one left running could show the
        // spinner after every load has finished.
        loadingIndicatorTimer?.invalidate()
        loadingIndicatorTimer = nil

        // If loading takes more than a second, show the activity indicator.
        loadingIndicatorTimer = Timer.scheduledMainActorTimer(withTimeInterval: 1, repeats: false) { [weak self] in
            guard let self, self.dataLoadsInFlight > 0 else { return }
            UIView.transition(with: self.toolbar.stackView, duration: 0.25, options: .allowAnimatedContent, animations: {
                self.toolbar.stackView.addArrangedSubview(self.loadingIndicator)
                self.loadingIndicator.startAnimating()
            })
        }
    }

    func dataLoadingFinished() {
        // Never below zero: a load that started before this coordinator was
        // listening finishes without a start.
        dataLoadsInFlight = max(dataLoadsInFlight - 1, 0)
        guard dataLoadsInFlight == 0 else { return }

        loadingIndicatorTimer?.invalidate()
        loadingIndicatorTimer = nil

        UIView.transition(with: toolbar.stackView, duration: 0.25, options: .allowAnimatedContent, animations: {
            self.toolbar.stackView.removeArrangedSubview(self.loadingIndicator)
            self.loadingIndicator.stopAnimating()
        })
    }

    // MARK: - Private

    private func showWeather() {
        guard weatherDisplay != nil else { return }

        let host = UIHostingController(
            rootView: WeatherDetailPopupHost(viewModel: viewModel)
        )
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .crossDissolve
        host.view.backgroundColor = .clear
        onPresentWeather?(host)
    }

    private func applyWeatherDisplay(_ display: WeatherDisplay?) {
        weatherDisplay = display

        if let display {
            var config = weatherButton.configuration ?? .plain()
            config.image = UIImage(systemName: WeatherFormatter.systemImageName(for: display.header.iconName))?
                .withRenderingMode(.alwaysTemplate)
            config.title = display.buttonTitle
            weatherButton.configuration = config
            weatherButton.accessibilityValue = display.buttonAccessibilityValue
            weatherButton.largeContentTitle = display.buttonTitle
            weatherButton.largeContentImage = config.image
            weatherButton.isHidden = false
            verticalBarItems.updateWeather(
                symbolName: WeatherFormatter.systemImageName(for: display.header.iconName),
                temperature: display.buttonTitle,
                accessibilityValue: display.buttonAccessibilityValue
            )
        } else {
            weatherButton.isHidden = true
            verticalBarItems.updateWeather(symbolName: nil, temperature: nil, accessibilityValue: nil)
        }
    }
}
