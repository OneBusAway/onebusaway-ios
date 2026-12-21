//
//  MapViewController+Accessibility.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import FloatingPanel
import UIKit

extension MapViewController {

    /// The toolbar's buttons are 42pt icons that don't grow with Dynamic Type, so
    /// at the accessibility sizes a long press shows them in the large content
    /// viewer, as the tab bar does.
    ///
    /// The interaction has no delegate: the default lift action sends the button
    /// its `touchUpInside`.
    func configureLargeContentViewer(on toolbar: UIView, buttons: [UIButton]) {
        Self.configureLargeContentViewer(on: toolbar, buttons: buttons)
    }

    static func configureLargeContentViewer(on toolbar: UIView, buttons: [UIButton]) {
        for button in buttons {
            button.showsLargeContentViewer = true
            button.scalesLargeContentImage = true
            if button.largeContentTitle == nil {
                button.largeContentTitle = button.accessibilityLabel
            }
        }
        toolbar.addInteraction(UILargeContentViewerInteraction())
    }

    /// Adds a semi-modal panel over the map and moves VoiceOver into it. Without
    /// the screen change, focus stays on whatever opened the panel — often a pin
    /// that is now underneath it — and nothing says that a card appeared.
    func addSemiModalPanel(_ panel: FloatingPanelController) {
        panel.addPanel(toParent: self)
        UIAccessibility.post(notification: .screenChanged, argument: panel.contentViewController?.view)
    }

    /// Panels that are drawn over stay in the view hierarchy, where VoiceOver and
    /// Speak Screen read them in place of what's on screen (#2329). The search panel
    /// is covered by the stop sheet and by every semi-modal panel (route stops, place
    /// details, trip planner); the trip planner is covered by a stop sheet opened
    /// from it. Runs from `updateOnDemandDockContext()`, which every one of those
    /// presentations and dismissals already calls, `stopSheetStopID` and panel
    /// state changes included.
    ///
    /// Only while the search panel is collapsed: every path collapses it to `.tip`
    /// except route stops, which opens over search results that stay partly drawn
    /// above it, and touchable, until the rider collapses them.
    func updateCoveredPanelAccessibility() {
        let isSearchPanelCollapsed = floatingPanel.state == .tip || floatingPanel.state == .hidden
        floatingPanel.view.accessibilityElementsHidden = isSearchPanelCollapsed && (isStopSheetPresented || hasSemiModalPanelPresented)
        semiModalTripPlannerController?.view.accessibilityElementsHidden = isStopSheetPresented
    }
}
