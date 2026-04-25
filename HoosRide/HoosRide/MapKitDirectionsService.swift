import Foundation
import MapKit
import os.log

/// Fetches transit, walking, and driving directions from Apple MapKit.
///
/// This complements the TransLoc-powered `RoutingEngine` by surfacing
/// public transit options that UVA buses don't cover — most notably
/// Charlottesville Area Transit (CAT) routes.
///
/// All methods are `@MainActor`-isolated because `MKDirections` expects
/// main-thread usage for its completion-based API (we use the async wrappers).
@MainActor
final class MapKitDirectionsService {
    static let shared = MapKitDirectionsService()

    private let logger = Logger(subsystem: "app.hoosride", category: "MapKitDirections")

    /// How long we wait for Apple's servers before giving up.
    private let requestTimeout: TimeInterval = 12

    // MARK: - Public API

    /// Fetch transit alternatives for a trip.
    ///
    /// Fires off transit + walking requests in parallel so we can
    /// compare them with the UVA bus result from `RoutingEngine`.
    ///
    /// - Parameters:
    ///   - origin: User's starting coordinate
    ///   - destination: Where they're headed
    ///   - uvaBusMinutes: The UVA bus ETA from RoutingEngine (used to flag faster alternatives)
    /// - Returns: Array of `TransitAlternative` sorted by travel time, fastest first.
    func fetchAlternatives(
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D,
        uvaBusMinutes: Int?
    ) async -> [TransitAlternative] {
        let originItem = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        let destItem = MKMapItem(placemark: MKPlacemark(coordinate: destination))

        async let transitResult = fetchDirections(
            from: originItem,
            to: destItem,
            transportType: .transit
        )
        async let walkingResult = fetchDirections(
            from: originItem,
            to: destItem,
            transportType: .walking
        )

        let transitRoutes = await transitResult
        let walkingRoutes = await walkingResult

        var alternatives: [TransitAlternative] = []

        // Parse transit routes (CAT, Amtrak, etc.)
        for route in transitRoutes {
            if let alt = parseTransitRoute(route, uvaBusMinutes: uvaBusMinutes) {
                alternatives.append(alt)
            }
        }

        // Parse best walking route as a baseline
        if let bestWalk = walkingRoutes.first {
            let walkMinutes = Int(ceil(bestWalk.expectedTravelTime / 60))
            let isFaster = uvaBusMinutes.map { walkMinutes < $0 } ?? false
            alternatives.append(TransitAlternative(
                id: UUID(),
                provider: .walking,
                lineName: nil,
                totalMinutes: walkMinutes,
                departureTime: nil,
                arrivalTime: Date().addingTimeInterval(bestWalk.expectedTravelTime),
                steps: bestWalk.steps.map { step in
                    TransitAlternativeStep(
                        instruction: step.instructions,
                        distanceMeters: step.distance,
                        transportType: .walking,
                        lineName: nil
                    )
                },
                isFasterThanUVABus: isFaster,
                polyline: bestWalk.polyline
            ))
        }

        let sorted = alternatives.sorted { $0.totalMinutes < $1.totalMinutes }
        logger.info("Found \(sorted.count) alternatives (transit: \(transitRoutes.count), walk: \(walkingRoutes.count))")
        return sorted
    }

    /// Quick ETA-only check — lighter weight than full directions.
    ///
    /// Use this when you just want to know "is CAT faster?" without
    /// needing turn-by-turn steps.
    func fetchTransitETA(
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D
    ) async -> TimeInterval? {
        let originItem = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        let destItem = MKMapItem(placemark: MKPlacemark(coordinate: destination))

        let request = MKDirections.Request()
        request.source = originItem
        request.destination = destItem
        request.transportType = .transit

        let directions = MKDirections(request: request)

        do {
            let eta = try await directions.calculateETA()
            logger.debug("Transit ETA: \(eta.expectedTravelTime / 60, privacy: .public) min")
            return eta.expectedTravelTime
        } catch {
            logger.debug("Transit ETA unavailable: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Private Helpers

    private func fetchDirections(
        from source: MKMapItem,
        to destination: MKMapItem,
        transportType: MKDirectionsTransportType
    ) async -> [MKRoute] {
        let request = MKDirections.Request()
        request.source = source
        request.destination = destination
        request.transportType = transportType
        request.requestsAlternateRoutes = true

        let directions = MKDirections(request: request)

        do {
            let response = try await directions.calculate()
            return response.routes
        } catch let error as MKError {
            // .directionsNotFound is expected when transit isn't available
            if error.code == .directionsNotFound {
                logger.info("No \(String(describing: transportType)) directions found (expected in some areas)")
            } else {
                logger.warning("MKDirections error (\(String(describing: transportType))): \(error.localizedDescription)")
            }
            return []
        } catch {
            logger.warning("Directions failed (\(String(describing: transportType))): \(error.localizedDescription)")
            return []
        }
    }

    /// Extract structured transit info from an MKRoute.
    ///
    /// MKRoute steps for transit include instructions like
    /// "Take CAT 7 toward Downtown" — we parse these to identify
    /// the transit provider and line name.
    private func parseTransitRoute(
        _ route: MKRoute,
        uvaBusMinutes: Int?
    ) -> TransitAlternative? {
        let totalMinutes = Int(ceil(route.expectedTravelTime / 60))

        // Parse individual steps to extract transit line info
        var steps: [TransitAlternativeStep] = []
        var detectedLineName: String?
        var detectedProvider: TransitProvider = .otherTransit

        for step in route.steps where !step.instructions.isEmpty {
            let instruction = step.instructions
            let stepTransport = classifyStepTransport(instruction)

            // Try to extract line name from transit steps
            if case .transit = stepTransport {
                let parsed = parseTransitInstruction(instruction)
                if let line = parsed.lineName {
                    detectedLineName = line
                }
                if let provider = parsed.provider {
                    detectedProvider = provider
                }
            }

            steps.append(TransitAlternativeStep(
                instruction: instruction,
                distanceMeters: step.distance,
                transportType: stepTransport,
                lineName: detectedLineName
            ))
        }

        // Skip if no meaningful steps
        guard !steps.isEmpty else { return nil }

        let isFaster = uvaBusMinutes.map { totalMinutes < $0 } ?? false

        return TransitAlternative(
            id: UUID(),
            provider: detectedProvider,
            lineName: detectedLineName,
            totalMinutes: totalMinutes,
            departureTime: nil,
            arrivalTime: Date().addingTimeInterval(route.expectedTravelTime),
            steps: steps,
            isFasterThanUVABus: isFaster,
            polyline: route.polyline
        )
    }

    /// Classify a step instruction as walking, transit, or other.
    private func classifyStepTransport(_ instruction: String) -> TransitAlternativeStep.TransportKind {
        let lower = instruction.lowercased()
        if lower.contains("walk") || lower.contains("head ") || lower.contains("continue ") {
            return .walking
        }
        if lower.contains("bus") || lower.contains("take ") || lower.contains("board ") || lower.contains("ride ") || lower.contains("line") || lower.contains("route") {
            return .transit
        }
        return .other
    }

    /// Parse a transit instruction to extract provider and line name.
    ///
    /// Apple Maps instructions look like:
    /// - "Take CAT 7 toward Downtown"
    /// - "Board Route 7 Charlottesville"
    /// - "Take the Free Trolley"
    private func parseTransitInstruction(_ instruction: String) -> (provider: TransitProvider?, lineName: String?) {
        let lower = instruction.lowercased()

        // Detect CAT (Charlottesville Area Transit)
        if lower.contains("cat ") || lower.contains("charlottesville area transit") || lower.contains("cat-") {
            let lineName = extractLineName(from: instruction)
            return (.cat, lineName)
        }

        // Detect JAUNT
        if lower.contains("jaunt") {
            let lineName = extractLineName(from: instruction)
            return (.jaunt, lineName)
        }

        // Detect UVA (in case MapKit picks it up too)
        if lower.contains("uva") || lower.contains("university transit") {
            let lineName = extractLineName(from: instruction)
            return (.uvaBus, lineName)
        }

        // Detect Trolley
        if lower.contains("trolley") || lower.contains("free trolley") {
            return (.trolley, "Free Trolley")
        }

        // Generic transit — try to get line name
        let lineName = extractLineName(from: instruction)
        return (.otherTransit, lineName)
    }

    /// Pull a route/line number out of an instruction string.
    ///
    /// Handles patterns like "CAT 7", "Route 7", "Line 4", "#7", etc.
    private func extractLineName(from instruction: String) -> String? {
        // Try "Route X", "Line X", "CAT X" patterns
        let patterns = [
            #"(?:Route|Line|CAT|JAUNT)\s+(\w+)"#,
            #"#(\d+)"#,
            #"(?:Take|Board)\s+(?:the\s+)?(.+?)(?:\s+toward|\s+to|\s*$)"#
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: instruction, range: NSRange(instruction.startIndex..., in: instruction)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: instruction) {
                let result = String(instruction[range]).trimmingCharacters(in: .whitespaces)
                if !result.isEmpty { return result }
            }
        }

        return nil
    }
}
