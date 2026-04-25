import Foundation
import CoreLocation

/// Extracts destination resolution logic from `TripPlannerViewModel` for testability.
///
/// Handles:
/// - Matching search queries to transit stops (`matchedStopDestination`)
/// - Snapping geocoded destinations to nearby transit stops (`snappedDestination`)
/// - Fuzzy text matching between stop names and queries (`stopMatchScore`)
/// - Search text normalization (`normalizedSearchText`)
nonisolated enum DestinationResolver {

    // MARK: - Direct Stop Match

    /// Try to match a search query directly to a transit stop.
    /// Returns a `PlaceResult` with `matchedStopID` if a high-confidence match is found.
    static func matchedStopDestination(
        for query: String,
        stops: [TranslocStop]
    ) -> PlaceResult? {
        let normalizedQuery = normalizedSearchText(query)
        guard !normalizedQuery.isEmpty else { return nil }

        let stopMatches = stops
            .map { stop in
                (stop: stop, score: stopMatchScore(stop.name, query: normalizedQuery))
            }
            .filter { $0.score >= 0.72 }

        guard let match = stopMatches.max(by: { $0.score < $1.score }) else {
            return nil
        }

        return PlaceResult(
            name: match.stop.name,
            subtitle: "Transit stop",
            coordinate: match.stop.coordinate,
            matchedStopID: String(match.stop.id)
        )
    }

    // MARK: - Snap to Stop

    /// Try to snap a geocoded destination to a nearby transit stop.
    /// If the destination is close to a stop AND the query/name match, snap to it.
    static func snappedDestination(
        for destination: PlaceResult,
        originalQuery: String,
        stops: [TranslocStop]
    ) -> PlaceResult {
        let normalizedQuery = normalizedSearchText(originalQuery)
        let normalizedName = normalizedSearchText(destination.name)
        let normalizedSubtitle = normalizedSearchText(destination.subtitle)

        let stopCandidates = stops
            .map { stop in
                let stopName = normalizedSearchText(stop.name)
                let queryScore = stopMatchScore(stop.name, query: normalizedQuery)
                let nameScore = stopName.contains(normalizedName) || normalizedName.contains(stopName) ? 0.85 : 0.0
                let subtitleScore = normalizedSubtitle.isEmpty ? 0.0 : (stopName.contains(normalizedSubtitle) ? 0.2 : 0.0)
                let distanceMeters = GeoUtilities.distance(from: destination.coordinate, to: stop.coordinate)
                let distanceScore = max(0, 1 - (distanceMeters / 400))
                let totalScore = max(queryScore, nameScore) + subtitleScore + (distanceScore * 0.35)
                return (stop: stop, score: totalScore)
            }
            .filter { $0.score >= 0.95 }

        guard let match = stopCandidates.max(by: { $0.score < $1.score }) else {
            return destination
        }

        return PlaceResult(
            name: match.stop.name,
            subtitle: destination.subtitle.isEmpty ? "Transit stop" : destination.subtitle,
            coordinate: match.stop.coordinate,
            matchedStopID: String(match.stop.id)
        )
    }

    // MARK: - Scoring

    /// Score how well a stop name matches a search query (0-1).
    static func stopMatchScore(_ stopName: String, query: String) -> Double {
        let normalizedStop = normalizedSearchText(stopName)
        guard !normalizedStop.isEmpty, !query.isEmpty else { return 0 }

        // Exact match
        if normalizedStop == query { return 1 }

        // Containment (either direction)
        if normalizedStop.contains(query) || query.contains(normalizedStop) { return 0.92 }

        // Token overlap
        let queryTokens = Set(query.split(separator: " ").map(String.init))
        let stopTokens = Set(normalizedStop.split(separator: " ").map(String.init))
        guard !queryTokens.isEmpty else { return 0 }

        let overlap = queryTokens.intersection(stopTokens).count
        return Double(overlap) / Double(queryTokens.count)
    }

    // MARK: - Normalization

    /// Normalize a search text for fuzzy matching.
    /// Strips common transit noise words, lowercases, normalizes whitespace.
    static func normalizedSearchText(_ text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: "shopping center", with: "")
            .replacingOccurrences(of: "bus stop", with: "")
            .replacingOccurrences(of: "station", with: "")
            .replacingOccurrences(of: "line", with: "")
            .replacingOccurrences(of: "route", with: "")
            .replacingOccurrences(of: "&", with: " ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
