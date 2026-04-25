import Foundation
@preconcurrency import CoreLocation

nonisolated enum GeocodingError: LocalizedError, Sendable {
    case noMatch

    var errorDescription: String? {
        switch self {
        case .noMatch:
            return "We couldn't find that destination in Charlottesville."
        }
    }
}

nonisolated final class GeocodingService {
    private let geocoder: CLGeocoder = CLGeocoder()

    func geocodeDestination(_ query: String) async throws -> PlaceResult {
        let trimmedQuery: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates: [CLPlacemark] = try await geocoder.geocodeAddressString("\(trimmedQuery), Charlottesville, VA")

        guard let match: CLPlacemark = candidates.first, let coordinate: CLLocationCoordinate2D = match.location?.coordinate else {
            throw GeocodingError.noMatch
        }

        let title: String = match.name ?? trimmedQuery
        let subtitleParts: [String] = [match.locality, match.administrativeArea].compactMap { $0 }
        return PlaceResult(name: title, subtitle: subtitleParts.joined(separator: ", "), coordinate: coordinate)
    }
}
