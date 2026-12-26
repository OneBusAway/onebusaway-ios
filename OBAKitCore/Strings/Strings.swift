//
//  Strings.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public class Strings: NSObject {

    public static let addAlarm = OBALoc("common.add_alarm", value: "Add Alarm", comment: "This will appear on a button or as a title, and indicates that this UI will create a new bookmark.")

    public static let addBookmark = OBALoc("common.add_bookmark", value: "Add Bookmark", comment: "This will appear on a button or as a title, and indicates that this UI will create a new bookmark.")

    public static let alarm = OBALoc("common.alarm", value: "Alarm", comment: "The noun, like an alarm clock or an alarm bell.")

    public static let back = OBALoc("common.back", value: "Back", comment: "Back, as in 'back to the previous screen.'")

    public static let bookmark = OBALoc("common.bookmark", value: "Bookmark", comment: "The verb 'to bookmark'.")

    public static let cancel = OBALoc("common.cancel", value: "Cancel", comment: "The verb 'to cancel', i.e. to stop an action.")

    public static let close = OBALoc("common.close", value: "Close", comment: "The verb 'to close'.")

    public static let `continue` = OBALoc("common.continue", value: "Continue", comment: "The verb 'to continue'.")

    public static let delete = OBALoc("common.delete", value: "Delete", comment: "The verb 'to delete', as in to destroy something.")

    public static let donate = OBALoc("common.donate", value: "Donate", comment: "The verb 'to donate', as in to give money to a charitable cause.")

    public static let donationThankYouTitle = OBALoc("common.donation_thank_you.title", value: "Thank you for your support!", comment: "Title of an alert to display to the user after they donate to OTSF")

    public static let donationThankYouBody = String(
        format: OBALoc("common.donation_thank_you.body", value: "Your support will help us continue to improve %@.", comment: "The body of the message to display to the user after they donate to OTSF. %@ is the app name."),
        Bundle.main.appName
    )

    public static let confirmDelete = OBALoc("common.confirmdelete", value: "Confirm Delete", comment: "Asks the user to confirm a delete action. Typically this is showned when the user taps a 'delete' button on an important item.")

    public static let dismiss = OBALoc("common.dismiss", value: "Dismiss", comment: "The verb 'to dismiss', as in to hide or get rid of something. Used as a button title on alerts.")

    public static let done = OBALoc("common.done", value: "Done", comment: "Past participle of 'do'. As in 'I am done' or 'I am finished.'")

    public static let edit = OBALoc("common.edit", value: "Edit", comment: "The verb 'to edit', as in to change or modify something. Used as a button title.")

    public static let error = OBALoc("common.error", value: "Error", comment: "The noun 'error', as in 'something went wrong'.")

    public static let exportData = OBALoc("common.export_data", value: "Export Data", comment: "The title of a button that exports all of the user's data into a file.")

    public static let filter = OBALoc("common.filter", value: "Filter", comment: "The verb 'to filter'.")

    public static let learnMore = OBALoc("common.learn_more", value: "Learn More", comment: "This is button text that tells the user they can tap on it to learn more about the topic at hand.")

    public static let loading = OBALoc("common.loading", value: "Loading…", comment: "Used to indicate that content is loading.")

    public static let locationUnavailable = OBALoc("common.location_unavailable", value: "Location Unavailable", comment: "A common error message that can be used when the user's location is not available and we need it to accomplish something.")

    public static let map = OBALoc("common.map", value: "Map", comment: "The noun for a map.")

    public static let migrateData = OBALoc("common.migrate_data", value: "Migrate Data", comment: "A title or command for upgrading data from older versions of OBA.")

    public static let migrateDataDescription = OBALoc("common.migrate_data_description", value: "Upgrade your recent stops and bookmarks to work with the latest version of the app. (Requires an internet connection.)", comment: "An explanation about what the Migrate Data feature does.")

    public static let more = OBALoc("common.more", value: "More", comment: "As in 'see more' or 'learn more'.")

    public static let ok = OBALoc("common.ok", value: "OK", comment: "OK")

    public static let recentStops = OBALoc("common.recent_stops", value: "Recent Stops", comment: "i.e. recently viewed or visited stops for transit vehicles, like a bus stop, ferry terminal, or train station.")

    public static let recentSearches = OBALoc("common.recent_searches", value: "Recent Searches", comment: "i.e. recently selected search results for map locations from the trip planner.")

    public static let clearRecentSearches = OBALoc("common.clear_recent_searches", value: "Clear Recent Searches", comment: "Button to clear recent search results")

    public static let clearRecentSearchesConfirmation = OBALoc("common.clear_recent_searches.confirmation", value: "Are you sure you want to clear your recent searches?", comment: "Confirmation message before clearing recent search results")

    public static let tripPlannerTipTitle = OBALoc("trip_planner_tip.title", value: "Plan Your Trip", comment: "Title for the trip planner tip")

    public static let tripPlannerTipMessage = OBALoc("trip_planner_tip.message", value: "Tap here to search for places and plan your journey with transit directions.", comment: "Message for the trip planner tip")

    public static let scheduleTipTitle = OBALoc("schedule_tip.title", value: "View Your Route's Schedule", comment: "Title for the schedule/timetable feature tip")

    public static let scheduleTipMessage = OBALoc("schedule_tip.message", value: "Tap here to view the schedule or timetable for your buses and trains.", comment: "The body of the schedule/timetable feature tip")

    public static let mapLayersTipTitle = OBALoc("map_layers_tip.title", value: "New: Bikes and Scooters", comment: "Title for the tip pointing at the map toolbar's basemap button when a region gains bike and scooter rental map layers")

    public static let mapLayersTipMessage = OBALoc("map_layers_tip.message", value: "Tap here to show bikes and scooters on the map.", comment: "The body of the tip pointing at the map toolbar's basemap button, which opens the Map sheet where the rental layers are turned on and off")

    public static let refresh = OBALoc("common.refresh", value: "Refresh", comment: "The verb 'refresh', as in 'reload'.")

    public static let retry = OBALoc("common.retry", value: "Retry", comment: "The verb 'retry'.")

    public static let noTransitRegion = OBALoc("arrivals.no_service", value: "No transit region selected.", comment: "Arrivals cannot load without a region")

    public static let locationFailed = OBALoc("nearby.location_failed", value: "Couldn't find your location. Try again.", comment: "Shown when a location fix fails or times out")

    public static let nearbyOffline = OBALoc("nearby.offline", value: "You're offline. Couldn't find nearby routes.", comment: "Shown when offline")

    /// Title shown when arrival times fail to load.
    public static let arrivalTimesLoadFailed = OBALoc(
        "error_report.title.arrival_times",
        value: "Couldn't load arrival times",
        comment: "Title of an error shown when arrival times fail to load."
    )

    public static let offlineTitle = OBALoc("error_report.title.offline", value: "You're offline", comment: "Title of an error shown when the device has no internet connection.")

    public static let offlineSummary = OBALoc("error_report.summary.offline", value: "Check your connection and try again.", comment: "One-line toast text: the device has no internet connection.")

    public static let save = OBALoc("common.save", value: "Save", comment: "The verb 'save', as in 'save data'.")

    public static let scheduledNotRealTime = OBALoc("common.scheduled_not_real_time", value: "Scheduled/not real-time", comment: "Explains that this is departure comes from schedule data, not from a real-time vehicle location.")

    public static let serviceAlert = OBALoc("common.service_alert", value: "Service Alert", comment: "A noun referring to an alert about service interruptions, reroutes, or other disruptions or changes.")

    public static let serviceAlerts = OBALoc("common.service_alerts", value: "Service Alerts", comment: "Plural form of a noun referring to an alert about service interruptions, reroutes, or other disruptions or changes.")

    public static let settings = OBALoc("common.settings", value: "Settings", comment: "A noun referring to a collection of options for adjusting app behavior.")

    public static let schedule = OBALoc("common.schedule", value: "Schedule", comment: "A noun referring to a bus/train schedule or timetable.")

    public static let schedules = OBALoc("common.schedules", value: "Schedules", comment: "Plural form of schedule, referring to bus/train schedules or timetables.")

    public static let share = OBALoc("common.share", value: "Share", comment: "A verb referring to sharing something generic.")

    public static let shareTrip = OBALoc("common.share_trip", value: "Share Trip", comment: "Button title for sharing the status of your trip (i.e. location, arrival time, etc.)")

    public static let skip = OBALoc("common.skip", value: "Skip", comment: "The verb 'to skip' as in 'don't perform a particular step and go on to the next one instead.'")

    public static let sort = OBALoc("common.sort", value: "Sort", comment: "The verb 'to sort' as in to arrange things in an order.")

    public static let stops = OBALoc("common.stops", value: "Stops", comment: "Noun. Plural form of a transit stop.")

    public static let vehicles = OBALoc("common.vehicles", value: "Vehicles", comment: "The title of the Vehicles tab showing real-time vehicle positions on a map.")

    /// "4 min walk". A function because the plural form depends on the count,
    /// and only `localizedStringWithFormat` reaches a locale's own plural rules:
    /// `String(format:)` stops at the root rule's one and other.
    public static func minutesWalk(_ minutes: Int) -> String {
        String.localizedStringWithFormat(
            OBALoc("walk_time.minutes_fmt", value: "%d min walk", comment: "How long the walk to a stop or a rental vehicle takes, e.g. '4 min walk'. Plural forms live in Localizable.stringsdict; this value is only the not-found fallback."),
            minutes
        )
    }

    public static let likelyMissedOnFoot = OBALoc("stop_page.row.a11y_missed", value: "likely missed — departs sooner than your walk to the stop", comment: "VoiceOver clause appended to a departure row that's upcoming but not reachable on foot before it leaves.")

    public static let updatedAtFormat = OBALoc("common.updated_at_fmt", value: "Updated: %@", comment: "A format string used to tell the user when the UI they are looking at was last updated. e.g. Updated: 9:41 AM. The time is calculated at runtime.")

    public static let updating = OBALoc("common.updating", value: "Updating…", comment: "Used to tell the user that the UI they are looking at is actively being updated with new data from the server.")

    public static let emptyBookmarkTitle = OBALoc("common.empty_bookmark_set.title", value: "No Bookmarks", comment: "Title for the bookmark empty set indicator.")

    public static let emptyBookmarkBody = OBALoc("common.empty_bookmark_set.body", value: "Add a bookmark for a stop or trip to easily access it here.", comment: "Body for the bookmark empty set indicator.")

    public static let emptyBookmarkBodyWithPendingMigration = OBALoc("common.empty_bookmark_set.body_with_pending_migration", value: "Go to the More tab > Settings > Migrate Data to see your bookmarks appear here.", comment: "Body for the bookmark empty set indicator when the user has a pending migration from the old version of the app.")

    public static let emptyAlertTitle = OBALoc("common.empty_alert_set.title", value: "No Alerts", comment: "Title for the alert empty set indicator.")

    public static let externalSurveyPrivacyInfo = OBALoc("common.external_survey_privacy_info.description", value: "This survey will share your stop, route, region, current location", comment: "Description of the privacy policy for sharing data with the external survey service.")

    public static let go = OBALoc("common.go", value: "Go", comment: "The verb 'to go'")

    public static let submit = OBALoc("common.submit", value: "Submit", comment: "The verb 'to submit', i.e. to submit a survey answer.")

    public static let next = OBALoc("common.next", value: "Next", comment: "The verb 'to next', i.e. to get next survey question.")

    public static let surveyDismissAlertTitle = OBALoc("survey_alert.dismissal.title", value: "Dismiss Survey", comment: "Title for survey dismissal action alert.")

    public static let surveyDismissAlertBody = OBALoc("survey_alert.dismissal.body", value: "Your feedback helps improve transit services and app experiences.", comment: "Body for survey dismissal action alert.")

    public static let skipSurvey = OBALoc("survey_alert.skip.survey", value: "Skip This Survey", comment: "The action of skipping the current survey.")

    public static let remindLater = OBALoc("survey_alert.remind.later", value: "Remind Me Later", comment: "The action of reminding later. i.e, to remind me later on the survey.")

    public static let surveyRequiredRemainingQuestionsError = OBALoc("survey_error.required_remaining_questions.error", value: "Please answer all required questions", comment: "Error message to show when the user has not answered all required survey questions.")

    public static let surveyHeroQuestionAnswerError = OBALoc("survey_error.hero_question_answer.error", value: "Please enter a valid answer", comment: "Error message to show when the user has not answered the hero survey question with a valid answer.")

    public static let surveyAnswerSuccessfullySubmitted = OBALoc("survey_success.submitted", value: "Survey answer submitted! Please answer rest of the questions for better feedback.", comment: "Success message to show when the survey is successfully submitted.")

    public static let doNotShowAgain = OBALoc("survey_alert.do.not.show.again", value: "Don't Show Again", comment: "The action of not showing the survey again.")

    public static let surveyServiceNotAvailable = OBALoc("survey_service.not.available", value: "Survey Service is unavailable.", comment: "Indicating that survey service is not setup up right or has some other issue.")

    public static let externalSurveyMissing = OBALoc("survey.external.url.missing", value: "We couldn’t open the survey right now. Please try again later.", comment: "Indicating missing external survey url")

    public static let surveyMissingUpdatePath = OBALoc("survey_service.update.path.missing", value: "Something went wrong when submitting your responses. Please try again later.", comment: "Indicating missing survey update id when submitting responses")

    public static let selectedValueAccessibility = OBALoc("surveys.accessibility_selected_value", value: "Selected", comment: "Accessibility label for a selected value.")

    public static let notSelectedAccessibility = OBALoc("surveys.accessibility_not_selected_value", value: "Not Selected", comment: "Accessibility label for a value that is not selected.")

    public static let toggleSelectionAccessibility = OBALoc("surveys.accessibility_tap_toggle_selection", value: "Tap to toggle selection", comment: "Accessibility label  that toggles the selection state of a survey option.")

    public static let tapSelectAccessibility = OBALoc("surveys.accessibility_tap_to_select", value: "Tap to select", comment: "Accessibility label that allows selection of a survey option.")

    public static let answerInputAccessibility = OBALoc("surveys.accessibility_answer.input", value: "Answer input", comment: "Accessibility label for an input field in a survey.")

    public static let answerInputQuestionAccessibility = OBALoc("surveys.accessibility.hint_answer.input", value: "Enter your answer to the survey question", comment: "Accessibility hint for an input field in a survey.")

    public static let surveyLabel = OBALoc("surveys.accessibility_survey_label", value: "Survey Label", comment: "Accessibility for survey label")

}
