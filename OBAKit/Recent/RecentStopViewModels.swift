//
//  RecentStopRowItems.swift
//  OBAKit
//
//  Created by Alan Chu on 11/3/20.
//

import Foundation
import OBAKitCore

extension RecentStopsViewController {
    /// An alarm row on the Recent screen: the alarm, and the departure it is for.
    nonisolated struct AlarmViewModel: Hashable {
        let alarm: Alarm
        let deepLink: ArrivalDepartureDeepLink

        let title: String

        var id: URL { alarm.url }

        init?(withAlarm alarm: Alarm) {
            guard let deepLink = alarm.deepLink else { return nil }
            self.alarm = alarm
            self.deepLink = deepLink
            self.title = deepLink.title
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(title)
            alarm.hash(into: &hasher)
            deepLink.hash(into: &hasher)
        }

        static func == (lhs: AlarmViewModel, rhs: AlarmViewModel) -> Bool {
            return lhs.alarm.isEqual(rhs.alarm) &&
                lhs.deepLink.isEqual(rhs.deepLink) &&
                lhs.title == rhs.title
        }
    }
}
