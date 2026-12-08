//
//  Stored.swift
//  Transi
//
//  Created by magic_sk on 17/12/2023.
//

import Foundation

struct Stored {
    static let stops = "stops"
    static let stopsVersion = "stopsVersion"
    static let trip = "trip"
    static let tripRecentSearches = "trip_recent_searches"
    /// When each recent search removed on the iPhone was removed, by its id, so the watch drops its copy too.
    static let tripRemovedSearches = "trip_removed_searches"
    static let tripSearchID = "trip_search_id"
    static let tripSearchTimestamp = "trip_timestamp"
    static let tripSaveDuration = "trip_save_duration"
    static let tripMaxWalkDuration = "trip_max_walk_duration"
    static let tripMaxTransfers = "trip_max_transfers"
    static let tripMinChangeDuration = "trip_min_change_duration"
    /// The favorite stop new trips start from; any other id starts them from the current location.
    static let tripStartStopId = "trip_start_stop_id"
    static let displaySocketStatus = "display_socket_status"
    static let displayClockOnTable = "display_table_clock"
    static let liveActivitiesSounds = "live_activities_sounds"
    static let offlineTimetables = "offline_timetables"
    static let timetableBaseDbSha = "timetable_base_db_sha"
    static let timetableScheduleDbSha = "timetable_schedule_db_sha"
    static let defaultStopId = "default_stop_id"
    static let favoriteStopIds = "favorite_stop_ids"
    /// When the favorites last changed here or came from the paired iPhone or watch; 0 before either.
    static let favoriteStopIdsUpdatedAt = "favorite_stop_ids_updated_at"
    /// Whether favorites were ever exchanged with the paired iPhone or watch.
    static let favoriteStopIdsSynced = "favorite_stop_ids_synced"
    static let liveActivityThreshold = "live_activity_threshold"
    static let notifyOnTimeChange = "notify_on_time_change"
    static let notifyOnDelayChange = "notify_on_delay_change"
    static let notifyOnPositionChange = "notify_on_position_change"
    static let offlineTripPlanner = "offline_trip_planner"
    static let magicApiUrlOverride = "magic_api_url_override"
    static let developerSettings = "developer_settings"
    static let changelogVersion = "changelog_version"
    /// Whether the first-launch offline setup was shown, or not needed as offline mode was already on.
    static let offlineSetupDone = "offline_setup_done"
    static let passDays = "pass_days"
    static let passValidFrom = "pass_valid_from"
    static let passZones = "pass_zones"
    static let passNetworkWide = "pass_network_wide"
    static let passBankCard = "pass_bank_card"
    /// The followed trip Live Activity's journey, keyed by activity id.
    static let tripLiveActivities = "trip_live_activities"
    static let scheduledTrips = "scheduled_trips"
    /// Minutes before a scheduled trip's departure; 0 turns the reminder off.
    static let tripReminderMinutes = "trip_reminder_minutes"
    /// Minutes before a scheduled trip's departure that its Live Activity starts.
    static let tripStartMinutes = "trip_start_minutes"
    static let timetableLastCheckTimestamp = "timetable_last_check_timestamp"
    /// Base and schedule sha256 ("base:schedule") from the newest timetable manifest seen.
    static let timetableLatestShas = "timetable_latest_shas"
    static let timetableAllowCellularUpdates = "timetable_allow_cellular_updates"
}
