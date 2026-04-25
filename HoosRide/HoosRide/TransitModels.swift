import Foundation
import CoreLocation

nonisolated struct PlaceResult: Identifiable, Sendable {
    let id: UUID
    let name: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
    let matchedStopID: String?

    var isTransitStopDestination: Bool {
        matchedStopID != nil
    }

    init(
        id: UUID = UUID(),
        name: String,
        subtitle: String,
        coordinate: CLLocationCoordinate2D,
        matchedStopID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.coordinate = coordinate
        self.matchedStopID = matchedStopID
    }
}

nonisolated struct BusRoute: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let stopIDs: [String]
    let segmentMinutes: [Double]
    let loopMinutes: Double

    init(
        id: String,
        name: String,
        stopIDs: [String],
        segmentMinutes: [Double],
        loopMinutes: Double
    ) {
        self.id = id
        self.name = name
        self.stopIDs = stopIDs
        self.segmentMinutes = segmentMinutes
        self.loopMinutes = loopMinutes
    }
}

nonisolated struct RouteCandidate: Sendable {
    let route: BusRoute
    let boardStop: TransitStop
    let exitStop: TransitStop
    let initialWalkMinutes: Double
    let finalWalkMinutes: Double
    let waitMinutes: Double
    let rideMinutes: Double
    let totalMinutes: Double
    let reliabilityPenalty: Double
    let fallbackRouteName: String?
    /// Number of active vehicles on this route (for confidence scoring)
    let vehicleCount: Int
}

/// Encapsulates all user intent for a trip planning request.
///
/// Consolidates the loose parameters previously passed to `RoutingEngine.planTrip()`:
/// origin, destination, snapshot, preferredRouteName. Also carries walking preferences
/// so that routing decisions are fully reproducible from a single value.
nonisolated struct RoutingRequest: Sendable {
    /// User's starting coordinate (GPS or default campus location)
    let origin: CLLocationCoordinate2D

    /// Resolved destination (may have been snapped to a transit stop)
    let destination: PlaceResult

    /// Live transit state: routes, stops, vehicles
    let snapshot: TransitSnapshot

    /// Optional route name preference extracted from the search query
    /// (e.g., "orange" from "orange barracks")
    let preferredRouteName: String?

    /// If true, include a "walk only" option even when a bus is recommended
    let includeWalkAlternative: Bool

    init(
        origin: CLLocationCoordinate2D,
        destination: PlaceResult,
        snapshot: TransitSnapshot,
        preferredRouteName: String? = nil,
        includeWalkAlternative: Bool = false
    ) {
        self.origin = origin
        self.destination = destination
        self.snapshot = snapshot
        self.preferredRouteName = preferredRouteName
        self.includeWalkAlternative = includeWalkAlternative
    }
}
