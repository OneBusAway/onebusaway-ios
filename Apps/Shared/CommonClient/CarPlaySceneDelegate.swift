//
//  CarPlaySceneDelegate.swift
//  App
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if canImport(CarPlay)
import CarPlay
import OBAKit
import UIKit

/// Connects the CarPlay template scene to the shared `Application` stack via `CarPlayTemplateCoordinator`.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var coordinator: CarPlayTemplateCoordinator?

    private var appDelegate: BaseAppDelegate? {
        UIApplication.shared.delegate as? BaseAppDelegate
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        guard let application = appDelegate?.app else { return }

        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController
        )
        self.coordinator = coordinator
        coordinator.start()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        coordinator?.stop()
        coordinator = nil
    }
}
#endif
