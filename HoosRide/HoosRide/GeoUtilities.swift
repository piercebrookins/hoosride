import Foundation
import CoreLocation

// MARK: - Coordinate Geometry Utilities

/// Pure, nonisolated geometry helpers for coordinate math.
/// These are shared across the app to avoid duplicating distance/bearing/direction logic.
nonisolated enum GeoUtilities {

    /// Compute the distance in meters between two coordinates.
    static func distance(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// Convert a compass heading (0–360) to a cardinal direction string.
    static func headingToDirection(_ heading: Int) -> String {
        let directions = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int((Double(heading) + 22.5) / 45.0) % 8
        return directions[index]
    }

    /// Compute the bearing (in degrees) from one coordinate to another.
    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let dLon = (b.longitude - a.longitude).degreesToRadians
        let lat1 = a.latitude.degreesToRadians
        let lat2 = b.latitude.degreesToRadians

        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let bearing = atan2(y, x).radiansToDegrees
        return (bearing + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Find the closest item from a collection based on distance to a reference coordinate.
    static func closest<T>(
        to reference: CLLocationCoordinate2D,
        in items: [T],
        coordinate keyPath: KeyPath<T, CLLocationCoordinate2D>
    ) -> (item: T, distance: Double)? {
        var best: T?
        var bestDist = Double.infinity
        for item in items {
            let d = distance(from: reference, to: item[keyPath: keyPath])
            if d < bestDist {
                bestDist = d
                best = item
            }
        }
        guard let result = best else { return nil }
        return (result, bestDist)
    }

    /// Average bus speed in meters per minute (~24 km/h = 400 m/min).
    static let averageBusSpeedMetersPerMin: Double = 400

    /// Estimate travel time in minutes given distance in meters.
    static func estimatedBusTravelMinutes(distanceMeters: Double) -> Double {
        max(1, distanceMeters / averageBusSpeedMetersPerMin)
    }
}

// MARK: - Double Angle Conversions

private nonisolated extension Double {
    nonisolated var degreesToRadians: Double { self * .pi / 180 }
    nonisolated var radiansToDegrees: Double { self * 180 / .pi }
}

// MARK: - String Normalization Utilities

nonisolated enum TextUtilities {

    /// Normalize a search query for fuzzy matching.
    static func normalizeSearchQuery(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "  ", with: " ")
    }

    /// Normalize a route name for comparison.
    static func normalizeRouteName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " line", with: "")
            .replacingOccurrences(of: "line ", with: "")
    }

    /// Format minutes into a human-readable duration string.
    static func formatDuration(minutes: Double) -> String {
        if minutes < 1 {
            return "Less than 1 min"
        } else if minutes < 60 {
            let m = Int(minutes.rounded())
            return "\(m) min"
        } else {
            let h = Int(minutes / 60)
            let m = Int(minutes.truncatingRemainder(dividingBy: 60).rounded())
            if m == 0 {
                return "\(h) hr"
            }
            return "\(h) hr \(m) min"
        }
    }

    /// Format distance in meters to a human-readable string.
    static func formatDistance(meters: Double) -> String {
        if meters < 100 {
            return "\(Int(meters.rounded())) m"
        } else if meters < 1000 {
            return "\(Int((meters / 10).rounded()) * 10) m"
        } else {
            let km = meters / 1000
            return String(format: "%.1f km", km)
        }
    }
}
