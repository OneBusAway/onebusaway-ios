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
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class MapLayerRegionPresetTests: OBATestCase {

    @Test func `Deleting a custom region removes only its layer presets`() async throws {
        let region = Fixtures.customMinneapolisRegion
        let regionID = region.regionIdentifier
        let files = MockRegionsFileStorage()
        files.storedCustomRegions = [region]
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name), regionsFileStorage: files)
        let defaults = application.userDefaults
        let deletedKeys = ["rentals", "onDemand"].map {
            MapLayerVisibilityState.scopedPresetKey(layerID: $0, regionID: regionID)
        }
        let otherKey = MapLayerVisibilityState.scopedPresetKey(layerID: "rentals", regionID: regionID * 10 + 1)
        let globalKey = MapRegionManager.mapLayerDefaultsKey(id: "rentals")
        for key in deletedKeys + [otherKey, globalKey] {
            defaults.set(true, forKey: key)
        }

        try await application.regionsService.delete(customRegion: region)

        #expect(files.storedCustomRegions.isEmpty)
        #expect(deletedKeys.allSatisfy { defaults.object(forKey: $0) == nil })
        #expect(defaults.bool(forKey: otherKey))
        #expect(defaults.bool(forKey: globalKey))
    }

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

    @Test func `MapPanelLayersModel saves and restores layer toggles when switching regions`() {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)

        let regionA = Fixtures.pugetSoundRegion
        let regionB = Fixtures.tampaRegion

        // Seed global preference so the first time a region is seen it falls back to it.
        application.userDefaults.set(true, forKey: MapRegionManager.mapLayerDefaultsKey(id: StopsMapLayer.layerID))
        application.regionsService.currentRegion = regionA

        let layersModel = MapPanelLayersModel(application: application)
        defer { layersModel.stopObserving() }
        #expect(layersModel.isStopsLayerEnabled == true)

        // Toggle stops off in Region A; should persist under Region A's scoped key.
        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)
        #expect(layersModel.isStopsLayerEnabled == false)
        #expect(MapPanelLayersModel.savedLayerPreset(
            layerID: StopsMapLayer.layerID,
            regionID: regionA.regionIdentifier,
            userDefaults: application.userDefaults
        ) == false)

        // Switch to Region B (pre-seed Region B preset as enabled to verify switch restores it).
        MapPanelLayersModel.saveLayerPreset(
            enabled: true,
            layerID: StopsMapLayer.layerID,
            regionID: regionB.regionIdentifier,
            userDefaults: application.userDefaults
        )
        application.regionsService.currentRegion = regionB
        #expect(layersModel.isStopsLayerEnabled == true)

        // Switch back to Region A; Region A's saved off-state must be restored.
        application.regionsService.currentRegion = regionA
        #expect(layersModel.isStopsLayerEnabled == false)

        // Switch back to Region B; Region B's saved on-state must be restored.
        application.regionsService.currentRegion = regionB
        #expect(layersModel.isStopsLayerEnabled == true)
    }

    @Test func `Fallback preset persistence prevents toggling in a new region from leaking back`() {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)

        let regionA = Fixtures.pugetSoundRegion
        let regionB = Fixtures.tampaRegion

        // Region A starts untouched (no scoped presets saved yet for A or B).
        application.userDefaults.set(true, forKey: MapRegionManager.mapLayerDefaultsKey(id: StopsMapLayer.layerID))
        application.regionsService.currentRegion = regionA

        let layersModel = MapPanelLayersModel(application: application)
        defer { layersModel.stopObserving() }
        #expect(layersModel.isStopsLayerEnabled == true)
        #expect(MapPanelLayersModel.savedLayerPreset(
            layerID: StopsMapLayer.layerID,
            regionID: regionA.regionIdentifier,
            userDefaults: application.userDefaults
        ) == true)

        // Switch to Region B without pre-seeding B's preset, then toggle stops off in B.
        application.regionsService.currentRegion = regionB
        #expect(layersModel.isStopsLayerEnabled == true)
        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)
        #expect(layersModel.isStopsLayerEnabled == false)
        #expect(MapPanelLayersModel.savedLayerPreset(
            layerID: StopsMapLayer.layerID,
            regionID: regionB.regionIdentifier,
            userDefaults: application.userDefaults
        ) == false)

        // Switch back to Region A; toggling in B must not have leaked into A.
        application.regionsService.currentRegion = regionA
        #expect(layersModel.isStopsLayerEnabled == true)
    }

    @Test func `Stopped MapPanelLayersModel does not overwrite prior region preset after region change`() {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)

        let regionA = Fixtures.pugetSoundRegion
        let regionB = Fixtures.tampaRegion

        application.userDefaults.set(true, forKey: MapRegionManager.mapLayerDefaultsKey(id: StopsMapLayer.layerID))
        application.regionsService.currentRegion = regionA

        let layersModel = MapPanelLayersModel(application: application)
        #expect(layersModel.isStopsLayerEnabled == true)
        #expect(MapPanelLayersModel.savedLayerPreset(
            layerID: StopsMapLayer.layerID,
            regionID: regionA.regionIdentifier,
            userDefaults: application.userDefaults
        ) == true)

        // Simulate MapPanelRootController tearing down while SwiftUI keeps layersModel alive.
        layersModel.stopObserving()

        // Switch region and toggle layer after stopObserving(); Region A's saved preset must stay intact.
        application.regionsService.currentRegion = regionB
        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)

        #expect(MapPanelLayersModel.savedLayerPreset(
            layerID: StopsMapLayer.layerID,
            regionID: regionA.regionIdentifier,
            userDefaults: application.userDefaults
        ) == true)
        #expect(MapPanelLayersModel.savedLayerPreset(
            layerID: StopsMapLayer.layerID,
            regionID: regionB.regionIdentifier,
            userDefaults: application.userDefaults
        ) == nil)
        #expect(layersModel.isStopsLayerEnabled == true)
    }

    @Test func `MapLayerVisibilityState effectiveEnabledLayerIDs applies supporting and availability filters independently`() {
        var state = MapLayerVisibilityState()
        state.register(layer: MapLayerDescriptor(id: "stops", isEnabledByDefault: true, availability: .available), persistedEnabled: true)
        state.register(layer: MapLayerDescriptor(id: "unsupportedOnly", isEnabledByDefault: true, availability: .unsupported), persistedEnabled: true)
        state.register(layer: MapLayerDescriptor(id: "notSupportedOnly", isEnabledByDefault: true, availability: .available), persistedEnabled: true)

        #expect(state.isEnabled(id: "unsupportedOnly"))
        #expect(!state.isLayerVisible(id: "unsupportedOnly"))
        #expect(state.isEnabled(id: "notSupportedOnly"))
        // "unsupportedOnly" is excluded only by `.unsupported`; "notSupportedOnly" is excluded only by `supporting:`.
        #expect(state.effectiveEnabledLayerIDs(supporting: ["stops", "unsupportedOnly"]) == ["stops"])
    }
}
