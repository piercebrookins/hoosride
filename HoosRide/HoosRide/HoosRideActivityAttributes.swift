import ActivityKit
import Foundation

/// Shared data model for HoosRide Live Activities.
///
/// **Static attributes** (set once when the activity starts):
/// - `tripID`, `startedAt`, `destinationName`, `routeName`, `routeColorHex`
/// - `boardStopName`, `exitStopName`, `totalMinutes`
///
/// **Dynamic content state** (updated as the trip progresses):
/// - `phase`, `etaMinutes`, `waitMinutes`, `stopsRemaining`, `nextStopName`
/// - `progressFraction`, `activeBusCount`, `confidence`, `isDataStale`
struct HoosRideActivityAttributes: ActivityAttributes {

    // MARK: - Dynamic Content

    struct ContentState: Codable, Hashable {
        /// Which phase of the trip the user is in.
        var phase: TripPhase

        /// Minutes until arrival at final destination.
        var etaMinutes: Int

        /// Minutes until the bus arrives at the boarding stop (walking/waiting phases).
        var busArrivesInMinutes: Int

        /// How many stops remain until the exit stop (riding phase).
        var stopsRemaining: Int

        /// Name of the next stop the bus will reach (riding phase).
        var nextStopName: String

        /// Overall trip progress 0.0–1.0.
        var progressFraction: Double

        /// Number of active buses on the route right now.
        var activeBusCount: Int

        /// 0–1 confidence in the ETA.
        var confidence: Double

        /// True when live data is stale / unavailable.
        var isDataStale: Bool
    }

    /// The phases a trip passes through, in order.
    enum TripPhase: String, Codable, Hashable, CaseIterable {
        case walking   // Walking to the bus stop
        case waiting   // At the stop, waiting for the bus
        case riding    // On the bus
        case alighting // Get off now!
        case arriving  // Final walk to destination
        case arrived   // Trip complete

        /// Sort index for progress calculation.
        var index: Int {
            switch self {
            case .walking:   return 0
            case .waiting:   return 1
            case .riding:    return 2
            case .alighting: return 3
            case .arriving:  return 4
            case .arrived:   return 5
            }
        }
    }

    // MARK: - Static Attributes (set once)

    /// Unique trip identifier.
    var tripID: String
    /// When the trip started.
    var startedAt: Date
    /// Final destination name.
    var destinationName: String
    /// Bus route name (e.g. "Orange", "Gold").
    var routeName: String
    /// Hex color of the route (e.g. "ff7300").
    var routeColorHex: String
    /// Stop where the user boards the bus.
    var boardStopName: String
    /// Stop where the user exits the bus.
    var exitStopName: String
    /// Total trip duration at plan time (minutes).
    var totalMinutes: Int
    /// Walk time to the boarding stop (minutes).
    var walkToStopMinutes: Int
    /// Ride time on the bus (minutes).
    var rideMinutes: Int
}


// MARK: - TripPhase UI Helpers (main app target)

extension HoosRideActivityAttributes.TripPhase {
    var sfSymbol: String {
        switch self {
        case .walking:   return "figure.walk"
        case .waiting:   return "clock.badge"
        case .riding:    return "bus.fill"
        case .alighting: return "bell.badge.fill"
        case .arriving:  return "flag.fill"
        case .arrived:   return "checkmark.circle.fill"
        }
    }

    var label: String {
        switch self {
        case .walking:   return "WALKING TO STOP"
        case .waiting:   return "WAITING FOR BUS"
        case .riding:    return "ON THE BUS"
        case .alighting: return "GET OFF SOON"
        case .arriving:  return "ALMOST THERE"
        case .arrived:   return "ARRIVED"
        }
    }
}
