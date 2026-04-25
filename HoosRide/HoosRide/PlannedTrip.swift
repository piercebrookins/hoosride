import Foundation
import CoreLocation

/// Why this route was chosen over alternatives.
enum RouteChoiceReason: Sendable {
    /// Fastest total trip time
    case fastestTrip
    /// User explicitly asked for this route
    case userPreferred
    /// Destination is a known transit stop on this route
    case exactStopMatch
    /// Walking was faster/simpler than any bus option
    case walkingFaster
    /// No buses available; walking is the only option
    case noBusesAvailable
    /// An external transit option (CAT, JAUNT, etc.) is faster
    case externalTransitFaster

    var icon: String {
        switch self {
        case .fastestTrip: return "clock.badge.checkmark"
        case .userPreferred: return "hand.thumbsup.fill"
        case .exactStopMatch: return "mappin.and.ellipse"
        case .walkingFaster: return "figure.walk"
        case .noBusesAvailable: return "bus.fill"
        case .externalTransitFaster: return "arrow.triangle.branch"
        }
    }

    var explanation: String {
        switch self {
        case .fastestTrip:
            return "This is the fastest route based on live bus positions."
        case .userPreferred:
            return "Showing your preferred route."
        case .exactStopMatch:
            return "This route stops directly at your destination."
        case .walkingFaster:
            return "Walking is faster than waiting for a bus right now."
        case .noBusesAvailable:
            return "No active buses found — walking directions shown."
        case .externalTransitFaster:
            return "A non-UVA transit option may be faster — check alternatives below."
        }
    }
}

nonisolated struct PlannedTrip: Identifiable, Sendable {
    let id: UUID
    let steps: [TripStep]
    let totalMinutes: Int
    let departureSummary: String
    let arrivalSummary: String
    let fallbackSummary: String
    let destinationName: String
    let destinationCoordinate: CLLocationCoordinate2D

    /// Why this particular route was chosen
    let choiceReason: RouteChoiceReason

    /// Number of active buses on the chosen route (nil for walk-only trips)
    let activeBusCount: Int?

    /// Confidence level 0-1 for the ETA estimate
    let etaConfidence: Double

    /// Alternative transit options from Apple MapKit (CAT, JAUNT, walking, etc.)
    let transitAlternatives: [TransitAlternative]

    init(
        id: UUID = UUID(),
        steps: [TripStep],
        totalMinutes: Int,
        departureSummary: String,
        arrivalSummary: String,
        fallbackSummary: String,
        destinationName: String,
        destinationCoordinate: CLLocationCoordinate2D,
        choiceReason: RouteChoiceReason = .fastestTrip,
        activeBusCount: Int? = nil,
        etaConfidence: Double = 0.7,
        transitAlternatives: [TransitAlternative] = []
    ) {
        self.id = id
        self.steps = steps
        self.totalMinutes = totalMinutes
        self.departureSummary = departureSummary
        self.arrivalSummary = arrivalSummary
        self.fallbackSummary = fallbackSummary
        self.destinationName = destinationName
        self.destinationCoordinate = destinationCoordinate
        self.choiceReason = choiceReason
        self.activeBusCount = activeBusCount
        self.etaConfidence = etaConfidence
        self.transitAlternatives = transitAlternatives
    }
}
