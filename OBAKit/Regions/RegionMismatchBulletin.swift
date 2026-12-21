//
//  RegionMismatchBulletin.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore
import UIKit

/// Displays a modal card UI that informs the user about a mismatch between their physical location and current `Region`.
class RegionMismatchBulletin: NSObject {
    private let application: Application
    private let currentRegion: Region
    private let physicalRegion: Region
    private let onChangedPhysicalRegion: (() -> Void)?
    private let onShowSelectedRegionOnMap: (() -> Void)?

    init?(
        application: Application,
        onChangedPhysicalRegion: (() -> Void)? = nil,
        onShowSelectedRegionOnMap: (() -> Void)? = nil
    ) {
        guard
            let currentRegion = application.regionsService.currentRegion,
            let physicalRegion = application.regionsService.physicallyLocatedRegion
        else { return nil }

        self.application = application
        self.currentRegion = currentRegion
        self.physicalRegion = physicalRegion
        self.onChangedPhysicalRegion = onChangedPhysicalRegion
        self.onShowSelectedRegionOnMap = onShowSelectedRegionOnMap

        super.init()
    }

    /// What the card shows. Each button closes the card after doing its part.
    var card: PromptCard {
        let bodyFormat = OBALoc("region_mismatch_bulletin.body_fmt", value: "Your region is set to %@, but you appear to be in %@.", comment: "Formatted alert body shown when there is a mismatch between the user location and selected region. e.g. 'Your region is set to Puget Sound, but you appear to be in San Diego.'")
        let actionFmt = OBALoc("region_mismatch_bulletin.change_region_button_fmt", value: "Change to %@", comment: "A button on the region mismatch alert that changes the user's current region. e.g. 'Change to San Diego'")
        let altFmt = OBALoc("region_mismatch_bulletin.update_map_button_fmt", value: "Show %@ on the map", comment: "A button on the region mismatch alert that updates the map's current location to be the specified region. e.g. 'Show Puget Sound on the map'")

        return PromptCard(
            title: OBALoc("region_mismatch_bulletin.title", value: "Change Region?", comment: "Alert title shown when there is a mismatch between the user location and selected region."),
            message: String(format: bodyFormat, currentRegion.name, physicalRegion.name),
            primary: PromptCard.Action(title: String(format: actionFmt, physicalRegion.name)) { [weak self] in
                self?.changeToPhysicalRegion()
            },
            secondary: PromptCard.Action(title: String(format: altFmt, currentRegion.name)) { [weak self] in
                self?.showSelectedRegionOnMap()
            }
        )
    }

    private func changeToPhysicalRegion() {
        application.regionsService.currentRegion = physicalRegion
        application.regionsService.automaticallySelectRegion = true
        onChangedPhysicalRegion?()
    }

    private func showSelectedRegionOnMap() {
        if let onShowSelectedRegionOnMap {
            onShowSelectedRegionOnMap()
        } else if let serviceRect = LaunchMapCamera.validServiceRect(for: currentRegion) {
            application.mapRegionManager.mapView.visibleMapRect = serviceRect
        }
    }

    @MainActor
    func show(in app: UIApplication) {
        PromptCardPresenter.shared.show(card, in: app)
    }
}
