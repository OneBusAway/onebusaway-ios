//
//  AlarmTimePicker.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Observation
import SwiftUI
import OBAKitCore

// MARK: - AlarmTimePickerModel

/// What the Add Alarm card offers and what the rider has chosen in it: how long before the
/// departure the alarm goes off, and whether to follow the trip on the Lock Screen too.
@Observable
final class AlarmTimePickerModel {

    /// The lead times on offer, in minutes, longest first. Empty when the departure is less
    /// than two minutes away.
    let leadTimes: [Int]

    /// The lead time the wheel is on. Nil only when `leadTimes` is empty, which leaves Add
    /// Alarm nothing to post.
    var selectedMinutes: Int?

    /// Whether Add Alarm also starts a Live Activity. The next picker starts where the rider
    /// left it.
    var trackOnLockScreen: Bool {
        didSet { userDefaults.set(trackOnLockScreen, forKey: Self.trackOnLockScreenKey) }
    }

    @ObservationIgnored private let userDefaults: UserDefaults

    /// Named for the picker that first saved the choice, so riders keep it.
    static let trackOnLockScreenKey = "AlarmTimePickerItem.trackOnLockScreen"

    /// - Parameters:
    ///   - minutesUntilDeparture: How far off the departure is, which bounds the lead times.
    ///   - initialMinutes: The lead time to start on: the rider's default, or the current
    ///     alarm's when changing one. A value between two steps starts on the closer step.
    ///   - userDefaults: Where the Track on Lock Screen choice is kept.
    init(minutesUntilDeparture: Int, initialMinutes: Int, userDefaults: UserDefaults) {
        let leadTimes = Self.leadTimes(minutesUntilDeparture: minutesUntilDeparture)
        self.leadTimes = leadTimes
        self.selectedMinutes = leadTimes.min { abs($0 - initialMinutes) < abs($1 - initialMinutes) }
        self.userDefaults = userDefaults

        userDefaults.register(defaults: [Self.trackOnLockScreenKey: true])
        self.trackOnLockScreen = userDefaults.bool(forKey: Self.trackOnLockScreenKey)
    }

    /// The lead times for a departure `minutes` away, longest first: every minute up to ten,
    /// then every five up to half an hour, every fifteen up to two hours, and every thirty
    /// past that.
    static func leadTimes(minutesUntilDeparture minutes: Int) -> [Int] {
        var increments = [Int]()

        var cursor = 1

        while cursor < minutes {
            increments.append(cursor)

            if cursor < 10 {
                cursor += 1
            }
            else if cursor < 30 {
                cursor += 5
            }
            else if cursor < 120 {
                cursor += 15
            }
            else {
                cursor += 30
            }
        }

        return increments.reversed()
    }

    // MARK: - Text

    static var title: String {
        OBALoc("alarm_time_picker.title", value: "Add Alarm", comment: "Title of the Alarm Time Picker page.")
    }

    static var prompt: String {
        OBALoc("alarm_time_picker.description", value: "Remind me when this vehicle will depart in:", comment: "Explains what the Alarm Time Picker page does.")
    }

    static var trackOnLockScreenTitle: String {
        OBALoc(
            "alarm_time_picker.track_on_lock_screen",
            value: "Track on Lock Screen",
            comment: "Toggle label that starts a Live Activity widget on the Lock Screen when an alarm is set."
        )
    }

    /// How the wheel names a lead time: "1 minute", "5 minutes".
    static func label(forMinutes minutes: Int) -> String {
        if minutes == 1 {
            return OBALoc("alarm_builder_controller.one_minute", value: "1 minute", comment: "One minute/1 minute")
        }
        else {
            let fmt = OBALoc("alarm_builder_controller.minutes_fmt", value: "%d minutes", comment: "{X} minutes. always plural.")
            // localizedStringWithFormat, not String(format:): the latter resolves
            // `%#@count@` against the root plural rule, so Polish `few`/`many` would
            // be unreachable and 5 would read "5 minuty" instead of "5 minut".
            return String.localizedStringWithFormat(fmt, minutes)
        }
    }
}

// MARK: - AlarmTimePickerView

/// The Add Alarm card's own rows: what the wheel is for, the lead time wheel, and the Track on
/// Lock Screen switch. `AlarmBuilder` puts them in a `PromptCard` under its title.
struct AlarmTimePickerView: View {
    @Bindable var model: AlarmTimePickerModel

    var body: some View {
        VStack(spacing: 8) {
            Text(AlarmTimePickerModel.prompt)
                .font(.title3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                // The wheel carries these words as its label, so VoiceOver reads them once,
                // with the lead time they ask for.
                .accessibilityHidden(true)

            Picker(AlarmTimePickerModel.prompt, selection: $model.selectedMinutes) {
                ForEach(model.leadTimes, id: \.self) { minutes in
                    Text(AlarmTimePickerModel.label(forMinutes: minutes))
                        .tag(Optional(minutes))
                }
            }
            .pickerStyle(.wheel)
            .labelsHidden()

            Toggle(AlarmTimePickerModel.trackOnLockScreenTitle, isOn: $model.trackOnLockScreen)
                .font(.body)
        }
    }
}

// MARK: - Previews

#Preview {
    PromptCardView(
        card: PromptCard(
            title: AlarmTimePickerModel.title,
            content: AnyView(AlarmTimePickerView(model: AlarmTimePickerModel(
                minutesUntilDeparture: 30,
                initialMinutes: 5,
                userDefaults: UserDefaults(suiteName: "AlarmTimePickerPreview") ?? .standard
            ))),
            primary: PromptCard.Action(title: Strings.addAlarm) {}
        ),
        onAction: { _ in },
        onClose: {}
    )
    .padding(12)
}
