import Foundation
import MapKit

/// Which transit system provided this alternative.
enum TransitProvider: String, Sendable, CaseIterable {
    case cat = "CAT"
    case jaunt = "JAUNT"
    case uvaBus = "UVA Bus"
    case trolley = "Trolley"
    case otherTransit = "Transit"
    case walking = "Walking"

    var displayName: String { rawValue }

    var icon: String {
        switch self {
        case .cat:           return "bus.fill"
        case .jaunt:         return "bus.doubledecker"
        case .uvaBus:        return "bus.fill"
        case .trolley:       return "tram.fill"
        case .otherTransit:  return "tram"
        case .walking:       return "figure.walk"
        }
    }

    var tintColor: String {
        switch self {
        case .cat:           return "blue"
        case .jaunt:         return "purple"
        case .uvaBus:        return "orange"
        case .trolley:       return "green"
        case .otherTransit:  return "teal"
        case .walking:       return "gray"
        }
    }
}

/// A single step within a transit alternative (walk segment, bus ride, etc.).
struct TransitAlternativeStep: Identifiable, Sendable {
    enum TransportKind: String, Sendable {
        case walking
        case transit
        case other
    }

    let id = UUID()
    let instruction: String
    let distanceMeters: Double
    let transportType: TransportKind
    let lineName: String?
}

/// One alternative route sourced from Apple MapKit Directions.
///
/// This represents a complete trip option — e.g., "Walk 4 min → CAT 7 → Walk 3 min"
/// that can be compared against the UVA bus result from `RoutingEngine`.
struct TransitAlternative: Identifiable, @unchecked Sendable {
    let id: UUID
    let provider: TransitProvider
    let lineName: String?
    let totalMinutes: Int
    let departureTime: Date?
    let arrivalTime: Date?
    let steps: [TransitAlternativeStep]
    let isFasterThanUVABus: Bool
    /// The MapKit polyline for rendering on a map (if needed later).
    let polyline: MKPolyline?

    /// Human-readable summary like "CAT 7 • 16 min" or "Walk • 22 min".
    var summary: String {
        if let lineName {
            return "\(provider.displayName) \(lineName) • \(totalMinutes) min"
        }
        return "\(provider.displayName) • \(totalMinutes) min"
    }

    /// Formatted arrival time like "10:48 AM".
    var arrivalTimeString: String? {
        guard let arrivalTime else { return nil }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: arrivalTime)
    }

    /// Short description of the route segments, e.g. "🚶 4 min → 🚌 7 → 🚶 3 min".
    var segmentSummary: String {
        steps.compactMap { step in
            switch step.transportType {
            case .walking:
                let mins = max(1, Int(ceil(step.distanceMeters / 80))) // ~80m/min walking
                return "🚶 \(mins) min"
            case .transit:
                if let line = step.lineName {
                    return "🚌 \(line)"
                }
                return "🚌"
            case .other:
                return nil
            }
        }.joined(separator: " → ")
    }
}
