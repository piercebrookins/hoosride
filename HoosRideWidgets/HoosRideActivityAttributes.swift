import ActivityKit
import Foundation

/// Shared data model for HoosRide Live Activities.
/// ⚠️ This file MUST be kept in sync with HoosRide/HoosRide/HoosRideActivityAttributes.swift
struct HoosRideActivityAttributes: ActivityAttributes {

    struct ContentState: Codable, Hashable {
        var phase: TripPhase
        var etaMinutes: Int
        var busArrivesInMinutes: Int
        var stopsRemaining: Int
        var nextStopName: String
        var progressFraction: Double
        var activeBusCount: Int
        var confidence: Double
        var isDataStale: Bool
    }

    enum TripPhase: String, Codable, Hashable, CaseIterable {
        case walking
        case waiting
        case riding
        case alighting
        case arriving
        case arrived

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

    var tripID: String
    var startedAt: Date
    var destinationName: String
    var routeName: String
    var routeColorHex: String
    var boardStopName: String
    var exitStopName: String
    var totalMinutes: Int
    var walkToStopMinutes: Int
    var rideMinutes: Int
}
