//
//  MapLayerRegionPresetTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit

@MainActor
@Suite(.serialized)
struct MapLayerRegionPresetTests {

    @Test func `Per-region layer presets isolate bikeshare preferences across region switches`() {
        let suiteName = "org.onebusaway.tests.layer-presets.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }

        let bikeshareRegionID = 1
        let busOnlyRegionID = 2

        MapPanelLayersModel.saveLayerPreset(enabled: true, layerID: "rentals", regionID: bikeshareRegionID, userDefaults: defaults)
        MapPanelLayersModel.saveLayerPreset(enabled: false, layerID: "rentals", regionID: busOnlyRegionID, userDefaults: defaults)

        #expect(MapPanelLayersModel.savedLayerPreset(layerID: "rentals", regionID: bikeshareRegionID, userDefaults: defaults) == true)
        #expect(MapPanelLayersModel.savedLayerPreset(layerID: "rentals", regionID: busOnlyRegionID, userDefaults: defaults) == false)
        #expect(MapPanelLayersModel.savedLayerPreset(layerID: "onDemand", regionID: bikeshareRegionID, userDefaults: defaults) == nil)
    }

    @Test func `MapLayerVisibilityState hides unsupported layers without mutating stored preference`() {
        var state = MapLayerVisibilityState()
        state.register(layer: MapLayerDescriptor(id: "stops", isEnabledByDefault: true, availability: .available), persistedEnabled: true)
        state.register(layer: MapLayerDescriptor(id: "rentals", isEnabledByDefault: true, availability: .unsupported), persistedEnabled: true)

        #expect(state.isEnabled(id: "rentals"))
        #expect(!state.isLayerVisible(id: "rentals"))
        #expect(state.effectiveEnabledLayerIDs(supporting: ["stops"]) == ["stops"])
    }
}
