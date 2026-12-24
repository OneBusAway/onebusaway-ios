//
//  AlarmPermissionDeniedAlert.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import UIKit

extension UIAlertController {
    /// Says notifications being off is why a departure alarm can't be set, and offers Settings.
    static func alarmPermissionDenied(application: Application) -> UIAlertController {
        let alert = UIAlertController(
            title: OBALoc("stop_page.alarm_permission_denied.title", value: "Notifications Are Off", comment: "Title of the alert shown when the user tries to set a departure alarm but notifications are denied in Settings."),
            message: String(
                format: OBALoc("stop_page.alarm_permission_denied.message", value: "To get departure alarms, allow notifications for %@ in Settings.", comment: "Body of the alert shown when the user tries to set a departure alarm but notifications are denied in Settings. %@ is the app name."),
                Bundle.main.appName
            ),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: Strings.cancel, style: .cancel))
        alert.addAction(UIAlertAction(
            title: OBALoc("stop_page.alarm_permission_denied.open_settings", value: "Open Settings", comment: "Button that opens the system Settings app so the user can enable notifications."),
            style: .default
        ) { [weak application] _ in
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            application?.open(url, options: [:], completionHandler: nil)
        })
        return alert
    }
}
