//
//  MapLocationPromptPresenter.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import CoreLocation
import FloatingPanel
import MapKit
import OBAKitCore
import UIKit

/// Presents location status, launch-camera framing, region-mismatch bulletins,
/// feedback prompts, and floating survey cards on the classic map.
@MainActor
final class MapLocationPromptPresenter: NSObject {

    private static let programmaticRadiusInMeters = 200.0

    private let application: Application
    private weak var host: MapViewController?
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Status Pill & Launch Camera

    let mapStatusView = MapStatusView.autolayoutNew()

    /// Internal so `showPendingRentalsIfNeeded()` can latch it: a deep-linked
    /// camera must not be yanked to the device by the next GPS fix.
    var initialMapChangeMade = false

    private(set) var promptUserOnRegionMismatch = true

    /// Whether `applyLaunchCamera` has had a usable fix. Only the first fix is a
    /// launch: a rider who opened the map in the region and later walks out of
    /// it isn't asked to change region mid-session, whether the next look comes
    /// from a location update or from the map reappearing.
    private var hasAppliedLaunchFix = false
    private var regionMismatchBulletin: RegionMismatchBulletin?

    // MARK: - Feedback Prompt

    private lazy var feedbackPromptPresenter = FeedbackPromptPresenter(application: application)
    /// The pending delayed presentation, held so it can be cancelled when the map fills
    /// the space the dismissed sheet left behind. Readable for tests.
    private(set) var feedbackPromptWorkItem: DispatchWorkItem?

    /// Set while a pushed stop page covers the map. Coming back from it is a
    /// stopping point, as closing the stop sheet is, so it arms the feedback
    /// prompt too.
    var armsFeedbackPromptOnReturn = false

    // MARK: - Surveys

    private var surveyCardView: SurveyLauncherCardView?
    private var surveyCheckTask: Task<Void, Never>?
    var isSurveyCardShown: Bool { surveyCardView != nil }

    // MARK: - Init / Deinit

    init(application: Application) {
        self.application = application
        super.init()
    }

    func attach(host: MapViewController) {
        self.host = host
    }

    isolated deinit {
        tearDown()
    }

    /// Cancels pending prompts, tasks, and Combine subscriptions.
    func tearDown() {
        cancellables.removeAll()
        cancelScheduledFeedbackPrompt()
        surveyCheckTask?.cancel()
        surveyCheckTask = nil
    }

    // MARK: - Setup & Bindings

    func installStatusView(in containerView: UIView, leadingTo toolbar: UIView) {
        mapStatusView.configure(with: application.locationService)

        let statusTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleMapStatusTap(_:)))
        mapStatusView.addGestureRecognizer(statusTapGesture)
        // Place directly above the toolbar so the pill stays below the floating
        // panel (drawn covered when the panel expands to `.full`) and precedes
        // the panel in `MapContainerView.accessibilityElements` VoiceOver order.
        containerView.insertSubview(mapStatusView, aboveSubview: toolbar)

        mapStatusView.onLargeContentViewerActivate = { [weak self] in
            self?.activateMapStatus()
        }

        NSLayoutConstraint.activate([
            mapStatusView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            mapStatusView.topAnchor.constraint(equalTo: containerView.safeAreaLayoutGuide.topAnchor, constant: ThemeMetrics.padding),
            mapStatusView.widthAnchor.constraint(lessThanOrEqualTo: containerView.widthAnchor, multiplier: 0.85),
            mapStatusView.trailingAnchor.constraint(lessThanOrEqualTo: toolbar.leadingAnchor, constant: -ThemeMetrics.padding),
        ])
    }

    func bind(to viewModel: MapViewModel) {
        // Redrawn on the next main-queue turn, not inside the change (#1547), for two
        // reasons. `objectWillChange` fires before the new state lands, so a redraw
        // from inside it draws the value being replaced. And drawing lays the map
        // out, which can settle its region and update the warning again from inside
        // the send, where Combine drops the nested value. Either way "Zoom in for
        // stops" stayed up at street level with stops on screen. A redraw after the
        // change reads the settled state, however many changes led to it, and
        // `objectWillChange` covers every input without a list to keep in step.
        viewModel.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.host?.renderMapStatus()
            }
            .store(in: &cancellables)

        viewModel.surveyToPresent
            .receive(on: DispatchQueue.main)
            .sink { [weak self] survey in
                self?.presentSurvey(survey)
            }
            .store(in: &cancellables)
    }

    func checkForSurveyPrompt(viewModel: MapViewModel) {
        surveyCheckTask?.cancel()
        surveyCheckTask = Task { @MainActor [weak viewModel] in
            await viewModel?.checkForSurveyPrompt()
        }
    }

    // MARK: - Status Pill

    func renderMapStatus(stopSheetStopID: StopID?, isShowingTripPlannerMap: Bool, viewModel: MapViewModel) {
        let locationState = mapStatusView.state(for: application.locationService)
        // "Zoom in for stops" stays down while a stop sheet is up: it would sit on
        // top of the route lines the sheet came up to show, to tell the rider about
        // stops they are no longer looking for. Location warnings still surface —
        // those are actionable, and tapping the pill is how you act on them.
        // The rental hint follows the same rule, for the same reason.
        //
        // Both stay down in route mode too. The warnings describe the main map,
        // which is hidden behind the trip planner's then, and tapping one would zoom
        // that hidden map.
        let showsZoomHints = stopSheetStopID == nil && !isShowingTripPlannerMap
        mapStatusView.configure(
            for: locationState,
            zoomInStatus: viewModel.showZoomWarning && showsZoomHints,
            rentalZoomInStatus: viewModel.showRentalZoomHint && showsZoomHints
        )
    }

    @objc private func handleMapStatusTap(_ sender: UITapGestureRecognizer) {
        activateMapStatus()
    }

    private func activateMapStatus() {
        // The stops zoom target (~1 km tall) is inside the rental window too, so
        // one zoom serves both hints.
        //
        // Branch on what the pill shows, not on the view model: while a stop sheet
        // is up or in route mode the zoom hints stand down and a location warning
        // can show in their place, and tapping that must open its alert rather
        // than zoom the map behind it.
        switch mapStatusView.indicator {
        case .zoomInForStops, .zoomInForRentals:
            didTapZoomInForStops()
        default:
            didTapMapStatus()
        }
    }

    private func didTapZoomInForStops() {
        let currentCenter = application.mapRegionManager.mapView.region.center
        let targetSpan = MKCoordinateSpan(
            latitudeDelta: MapViewModel.zoomInForStopsSpan,
            longitudeDelta: MapViewModel.zoomInForStopsSpan
        )
        let newRegion = MKCoordinateRegion(center: currentCenter, span: targetSpan)
        application.mapRegionManager.mapView.setRegion(newRegion, animated: true)
    }

    func didTapMapStatus() {
        guard let host, host.isLoadedAndOnScreen else { return }
        // See `MapStatusTapAction` for the App Review rule this follows.
        switch MapStatusTapAction(mapStatusView.state(for: application.locationService)) {
        case .requestAuthorization:
            application.locationService.requestInUseAuthorization()
        case .requestFullAccuracy:
            application.locationService.requestTemporaryFullAccuracyAuthorization(withPurposeKey: MapStatusView.fullAccuracyPurposeKey)
        case .offerSettings:
            let alert = MapStatusView.locationServicesOffAlert { [weak self] in
                guard let self, let url = URL(string: UIApplication.openSettingsURLString) else { return }
                self.application.open(url, options: [:], completionHandler: nil)
            }
            host.topmostPresentedController.present(alert, animated: true)
        case .nothing:
            break
        }
    }

    // MARK: - Launch Camera & Region Mismatch

    func updateVisibleMapRect() {
        applyLaunchCamera(userLocation: application.locationService.currentLocation)
    }

    func locationChanged(_ location: CLLocation) {
        applyLaunchCamera(userLocation: location)
    }

    func programmaticallyUpdateVisibleMapRegion(location: CLLocation) {
        guard !initialMapChangeMade else { return }

        initialMapChangeMade = true
        let region = MKCoordinateRegion(
            center: location.coordinate,
            latitudinalMeters: Self.programmaticRadiusInMeters,
            longitudinalMeters: Self.programmaticRadiusInMeters
        )
        application.mapRegionManager.mapView.setRegion(region, animated: false)
    }

    /// Frames GPS when it sits in the selected region; otherwise the region's
    /// service rect (or last in-region viewport). The first location fix used
    /// to call `programmaticallyUpdateVisibleMapRegion` unconditionally, which
    /// is why a Taipei GPS with Puget Sound selected opened on Taipei (#615).
    private func applyLaunchCamera(userLocation: CLLocation?) {
        guard !hasAppliedLaunchFix,
              let currentRegion = application.regionsService.currentRegion else { return }
        if LaunchMapCamera.isValidLocation(userLocation) {
            hasAppliedLaunchFix = true
        }

        switch LaunchMapCamera.target(
            selectedRegion: currentRegion,
            userLocation: userLocation,
            lastVisibleMapRect: application.mapRegionManager.lastVisibleMapRect
        ) {
        case .userLocation:
            if let userLocation {
                programmaticallyUpdateVisibleMapRegion(location: userLocation)
            }
        case .mapRect(let rect, let showMismatch):
            if !initialMapChangeMade {
                application.mapRegionManager.mapView.visibleMapRect = rect
                // Latch on mismatch so the next GPS callback cannot yank the
                // camera to the device. No GPS yet: leave the latch open so a
                // later in-region fix can still zoom in for stops.
                if showMismatch {
                    initialMapChangeMade = true
                }
            }
            if showMismatch && promptUserOnRegionMismatch {
                promptUserOnRegionMismatch = false
                if let bulletin = RegionMismatchBulletin(application: application),
                   let uiApp = application.delegate?.uiApplication {
                    regionMismatchBulletin = bulletin
                    regionMismatchBulletin?.show(in: uiApp)
                }
            }
        }
    }

    // MARK: - Feedback Prompt

    /// Arms the feedback prompt a beat after a stop sheet leaves the screen.
    ///
    /// The delay keeps the alert from racing the sheet's dismissal animation, per Apple's
    /// sample guidance on delaying review asks. It also means the map can change out from
    /// under the scheduled block — another sheet, a place card, a tab switch, a trip to the
    /// background — so eligibility is re-checked when the timer fires rather than when it
    /// is set.
    func scheduleFeedbackPrompt() {
        cancelScheduledFeedbackPrompt()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let host = self.host else { return }
            self.feedbackPromptWorkItem = nil
            self.feedbackPromptPresenter.presentIfEligible(from: host) { [weak self] in
                self?.host?.mapIsAtANaturalStoppingPoint ?? false
            }
        }

        feedbackPromptWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: workItem)
    }

    func cancelScheduledFeedbackPrompt() {
        feedbackPromptWorkItem?.cancel()
        feedbackPromptWorkItem = nil
    }

    func mapIsAtANaturalStoppingPoint(
        stopSheetIsPresenting: Bool,
        semiModalPanel: FloatingPanelController?,
        semiModalMapItemController: FloatingPanelController?,
        applicationIsActive: Bool
    ) -> Bool {
        guard let host else { return false }
        return !stopSheetIsPresenting
            && semiModalPanel == nil
            && semiModalMapItemController == nil
            && host.view.window != nil
            && applicationIsActive
    }

    // MARK: - Surveys

    private func presentSurvey(_ survey: Survey) {
        guard let host else { return }
        guard surveyCardView == nil else {
            host.viewModel.didPresentSurveyPrompt(survey, presented: false)
            return
        }
        presentMapSurveyCard(for: survey, in: host)
        host.viewModel.didPresentSurveyPrompt(survey, presented: true)
    }

    private func presentMapSurveyCard(for survey: Survey, in host: MapViewController) {
        let card = SurveyLauncherCardView(style: .floating)
        card.configure(title: survey.launcherTitle, subtitle: nil)
        card.onTakeSurvey = { [weak self] in self?.handleMapSurveyTakeSurvey(survey) }
        card.onDismiss = { [weak self] in self?.handleMapSurveyDismiss(survey) }

        let cardInset: CGFloat = 16.0
        host.view.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.leadingAnchor, constant: cardInset),
            card.trailingAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.trailingAnchor, constant: -cardInset),
            card.bottomAnchor.constraint(equalTo: host.floatingPanel.surfaceView.topAnchor, constant: -cardInset),
        ])
        surveyCardView = card

        card.alpha = 0
        card.transform = CGAffineTransform(translationX: 0, y: 12)
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseOut) {
            card.alpha = 1
            card.transform = .identity
        }
        host.updateOnDemandDockContext()
    }

    private func handleMapSurveyTakeSurvey(_ survey: Survey) {
        guard let host else { return }
        if survey.isExternalSurvey {
            let launcher = ExternalSurveyLauncher(surveyService: application.surveyService)
            launcher.launch(
                survey: survey,
                stop: nil,
                onSuccess: { [weak self] in self?.dismissMapSurveyCard() },
                onFailure: { [weak self] in
                    self?.dismissMapSurveyCard()
                    self?.showMapExternalSurveyError()
                }
            )
        } else {
            let surveyVC = SurveyViewController(survey: survey, surveyService: application.surveyService)
            let navigation = UINavigationController(rootViewController: surveyVC)
            host.topmostPresentedController.present(navigation, animated: true)
            dismissMapSurveyCard()
        }
    }

    private func handleMapSurveyDismiss(_ survey: Survey) {
        application.surveyService.postpone(survey)
        dismissMapSurveyCard()
    }

    private func dismissMapSurveyCard() {
        guard let card = surveyCardView else { return }
        surveyCardView = nil
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseIn, animations: {
            card.alpha = 0
            card.transform = CGAffineTransform(translationX: 0, y: 12)
        }, completion: { _ in
            card.removeFromSuperview()
        })
        host?.updateOnDemandDockContext()
    }

    private func showMapExternalSurveyError() {
        host?.topmostPresentedController.present(ExternalSurveyLauncher.errorAlert(), animated: true)
    }
}
