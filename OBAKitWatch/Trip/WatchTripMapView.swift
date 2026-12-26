//
//  WatchTripMapView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import SwiftUI
import OBAKitCore

/// The trip on a map: the vehicle, the rider's stop, and the route line, gray
/// behind the vehicle and in the route's color ahead of it.
///
/// It reads the trip screen's model and polls nothing itself: the trip screen
/// keeps its cadence running while this is on top of it. It never shows the
/// rider's own location, which would need continuous location updates.
struct WatchTripMapView: View {
    let model: WatchTripModel
    let routeColor: Color
    let routeTextColor: Color?
    /// Tells the trip screen this screen is showing.
    @Binding var isVisible: Bool
    @Environment(WatchAppHost.self) private var host
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var vehicleSize = 22.0
    @State private var position: MapCameraPosition = .automatic
    /// The camera frames once, after the shape request; a poll then moves the
    /// vehicle, never the camera, so the rider's pan and zoom stay.
    @State private var hasFramed = false

    private var loaded: (stops: WatchTripStops, stale: Bool)? {
        if case .loaded(let stops, _, let stale) = model.phase {
            return (stops, stale)
        }
        return nil
    }

    var body: some View {
        content
            .navigationTitle(Self.title)
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .task(id: model.shapeID) {
                await model.loadShapeIfNeeded()
                guard !Task.isCancelled else { return }
                frameOnce()
            }
    }

    @ViewBuilder
    private var content: some View {
        if !hasFramed {
            ProgressView()
        } else if let loaded {
            let map = WatchTripMap(stops: loaded.stops, shape: model.shape)
            // An inset, not an overlay: the camera frames the trip in the
            // space above the caption, which at the largest text sizes is a
            // fifth of the screen, where an overlay would cover a marker.
            mapView(map)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    captions(map.caption, stale: loaded.stale)
                }
        } else {
            MessageView(text: WatchTripView.unavailableText, systemImage: "map")
        }
    }

    private func mapView(_ map: WatchTripMap) -> some View {
        Map(position: $position) {
            if !map.spentLine.isEmpty {
                MapPolyline(coordinates: map.spentLine)
                    .stroke(.gray, lineWidth: 4)
            }
            if !map.aheadLine.isEmpty {
                MapPolyline(coordinates: map.aheadLine)
                    .stroke(routeColor, lineWidth: 4)
            }
            if let stop = map.userStop {
                Marker(stop.name, systemImage: "mappin", coordinate: stop.coordinate)
            }
            if let vehicle = map.vehicle {
                Annotation(Self.vehicleLabel, coordinate: vehicle.coordinate) {
                    vehicleMarker
                        .opacity(vehicle.isOld ? WatchTripMap.oldVehicleOpacity : 1)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
    }

    /// The trip list's vehicle marker, so the two screens draw it alike.
    private var vehicleMarker: some View {
        Circle()
            .fill(RouteBadgeStyle.backgroundStyle(routeColor: routeColor, contrast: contrast))
            .frame(width: vehicleSize, height: vehicleSize)
            .overlay {
                Image(systemName: "bus.fill")
                    .font(.system(size: vehicleSize * 0.55))
                    .foregroundStyle(RouteBadgeStyle.textColor(routeColor: routeColor, routeTextColor: routeTextColor, contrast: contrast))
            }
            .overlay {
                Circle().strokeBorder(.white, lineWidth: 1.5)
            }
            .accessibilityLabel(Self.vehicleLabel)
    }

    @ViewBuilder
    private func captions(_ caption: WatchTripMap.Caption?, stale: Bool) -> some View {
        if caption != nil || stale {
            VStack(spacing: 2) {
                if let caption {
                    Text(text(for: caption))
                }
                if stale {
                    Text(WatchTripView.staleText)
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private func text(for caption: WatchTripMap.Caption) -> String {
        switch caption {
        case .pastYourStop:
            WatchTripView.statusLine(for: .pastYourStop) ?? ""
        case .ended:
            WatchTripView.statusLine(for: .ended) ?? ""
        case .scheduled:
            WatchTripView.statusLine(for: .scheduled) ?? ""
        case .lastReported(let fixTime):
            Self.lastReportedText(at: fixTime, formatters: host.formatters)
        }
    }

    /// Also what VoiceOver says of the position's age on the trip screen.
    static func lastReportedText(at fixTime: Date, formatters: Formatters) -> String {
        String(
            format: OBALoc("trip.map.last_reported_fmt", value: "Vehicle last reported at %@", comment: "Trip map: the vehicle's position hasn't been updated for a while. %@ is a short time, e.g. 3:42 PM"),
            formatters.timeFormatter.string(from: fixTime)
        )
    }

    private func frameOnce() {
        guard !hasFramed else { return }
        if let loaded, let rect = WatchTripMap(stops: loaded.stops, shape: model.shape).cameraRect {
            position = .rect(rect)
        }
        hasFramed = true
    }

    static let title = OBALoc("trip.map", value: "Map", comment: "Trip screen: the button that opens the trip's map, and that screen's title")

    private static let vehicleLabel = OBALoc("trip.map.vehicle", value: "Vehicle", comment: "VoiceOver label of the trip's vehicle on the trip map")
}
