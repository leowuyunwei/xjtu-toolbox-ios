import ActivityKit
import Foundation

// Shared ActivityKit attributes compiled into both `XJTUToolbox` and `XJTUToolboxWidgets`.
// Keep this file free of UIKit or app-target dependencies (`APPLICATION_EXTENSION_API_ONLY = YES`).

struct CampusAgendaActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// `"upcoming"`, `"ongoing"`, or `"finished"`
        var phase: String
        var startDate: Date
        var endDate: Date
        var nextTitle: String?
        var nextLocation: String?
    }

    /// `"course"`, `"exam"`, or `"custom"`
    var kind: String
    var title: String
    var location: String
    var detailLine: String
    /// `"blue"`, `"teal"`, `"purple"`, `"green"`, `"orange"`, `"pink"`
    var accentKey: String
}

struct CampusFocusActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var startDate: Date
        var endDate: Date
        var isPaused: Bool
        var remainingSecondsWhenPaused: Int
        var soundLabel: String
        var soundIcon: String
    }

    var sessionTitle: String
    var totalSeconds: Int
}

struct CampusLibraryActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var statusText: String
        var needsUrgentAction: Bool
        var updatedAt: Date
    }

    var seatId: String
    var area: String
}
