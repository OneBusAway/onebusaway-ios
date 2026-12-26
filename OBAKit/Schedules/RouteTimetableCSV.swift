//
//  RouteTimetableCSV.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// One service date and direction, in the same stop and trip order as the route timetable.
nonisolated struct RouteTimetableCSV: Transferable, Sendable {
    struct Snapshot: Sendable {
        let stopNames: [String]
        let departures: [[Date?]]
        let timeZone: TimeZone

        /// Use explicit calendar dates and offsets so times after midnight and
        /// both occurrences of a repeated daylight-saving hour stay distinct.
        var data: Data {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            formatter.timeZone = timeZone
            let header = stopNames.map { RouteTimetableCSV.quote($0, spreadsheetText: true) }.joined(separator: ",")
            let rows = departures.map { row in
                row.map { date in
                    date.map { RouteTimetableCSV.quote(formatter.string(from: $0)) } ?? ""
                }.joined(separator: ",")
            }
            return Data(([header] + rows).joined(separator: "\r\n").appending("\r\n").utf8)
        }
    }

    let filename: String
    let load: @MainActor @Sendable () throws -> Snapshot

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { file in
            try await file.load().data
        }
        .suggestedFileName { $0.filename }
    }

    static func filename(routeID: String, date: Date, direction: Int, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = timeZone
        let safeRouteID = routeID.replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
        return "timetable-\(safeRouteID)-\(formatter.string(from: date))-\(direction + 1).csv"
    }

    private static func quote(_ value: String, spreadsheetText: Bool = false) -> String {
        // Stop names come from the transit feed. Keep a name read as text in spreadsheet apps.
        let firstCharacter = value.trimmingCharacters(in: .whitespacesAndNewlines).first
        let needsTextPrefix = spreadsheetText && firstCharacter.map { "=+-@".contains($0) } == true
        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        let prefix = needsTextPrefix ? "'" : ""
        return "\"\(prefix)\(escaped)\""
    }
}

extension ScheduleForRouteViewModel {
    var csvExport: RouteTimetableCSV? {
        guard contentState.isContent, let direction = currentDirection,
              !direction.stopIDs.isEmpty, !direction.tripsWithStopTimes.isEmpty else { return nil }

        let date = selectedDate
        let directionIndex = selectedDirectionIndex
        let timeZone = application.formatters.timeZone
        let filename = RouteTimetableCSV.filename(routeID: routeID, date: date, direction: directionIndex, timeZone: timeZone)
        return RouteTimetableCSV(filename: filename) { [weak self] in
            guard let self, self.contentState.isContent, self.selectedDate == date,
                  self.selectedDirectionIndex == directionIndex, self.application.formatters.timeZone == timeZone else {
                throw CocoaError(.fileReadUnknown)
            }
            return RouteTimetableCSV.Snapshot(stopNames: self.stopNames, departures: self.departureTimesDisplay, timeZone: timeZone)
        }
    }
}
