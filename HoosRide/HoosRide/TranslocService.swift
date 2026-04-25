import Foundation
import CoreLocation
import MapKit
import os.log

enum TranslocError: LocalizedError, Sendable {
    case invalidURL
    case invalidResponse
    case decodingFailed(String)
    case networkError(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid API URL"
        case .invalidResponse:
            return "Invalid response from server"
        case .decodingFailed(let msg):
            return "Failed to decode: \(msg)"
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        }
    }
}

// MARK: - Transloc Models

nonisolated struct TranslocAgency: Codable, Sendable {
    let id: Int
    let name: String
    let position: Position
    let realtimeAgencyId: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case position
        case realtimeAgencyId = "realtime_agency_id"
    }
}

nonisolated struct Position: Codable, Sendable {
    let latitude: Double
    let longitude: Double
}

nonisolated struct TranslocRoute: Identifiable, Sendable {
    let id: Int
    let agencyId: Int
    let shortName: String
    let longName: String
    let color: String
    let isActive: Bool
    let stopIds: [Int]?
    let polylines: [RoutePolyline]?

    // Optional fields that may appear in API response
    let textColor: String?
    let type: String?
    let url: String?
    let description: String?

    // Backwards compatibility alias
    var stops: [Int] { stopIds ?? [] }
    var segments: [RouteSegment]? {
        polylines?.map { RouteSegment(id: $0.id, points: $0.points) }
    }

    // MARK: - Memberwise init (used by master-data conversion)

    init(id: Int, agencyId: Int, shortName: String, longName: String,
         color: String, isActive: Bool, stopIds: [Int]?,
         polylines: [RoutePolyline]?, textColor: String?,
         type: String?, url: String?, description: String?) {
        self.id = id; self.agencyId = agencyId
        self.shortName = shortName; self.longName = longName
        self.color = color; self.isActive = isActive
        self.stopIds = stopIds; self.polylines = polylines
        self.textColor = textColor; self.type = type
        self.url = url; self.description = description
    }
}

// MARK: - TranslocRoute Codable (tolerant of field-type variations)
//
// The TransLoc API returns routes from multiple agencies (UVA, JAUNT, etc.)
// in a single array.  Different agencies use different types for the same
// field (e.g. `color` can be a String or Int, `polylines` can be an array,
// string, or object).  A hand-written Decodable init handles this gracefully.

nonisolated extension TranslocRoute: Codable {
    enum CodingKeys: String, CodingKey {
        case id
        case agencyId = "agency_id"
        case shortName = "short_name"
        case longName = "long_name"
        case color
        case isActive = "is_active"
        case stopIds = "stop_ids"
        case polylines
        case textColor = "text_color"
        case type, url, description
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        id        = try c.decode(Int.self, forKey: .id)
        agencyId  = try c.decode(Int.self, forKey: .agencyId)
        shortName = try c.decode(String.self, forKey: .shortName)
        longName  = try c.decode(String.self, forKey: .longName)
        isActive  = try c.decode(Bool.self, forKey: .isActive)

        // color — API sometimes sends a number instead of a hex string
        if let s = try? c.decode(String.self, forKey: .color) {
            color = s
        } else if let n = try? c.decode(Int.self, forKey: .color) {
            color = String(n, radix: 16)
        } else {
            color = "888888"
        }

        // stop_ids — may be [Int], [String], or absent
        if let ints = try? c.decode([Int].self, forKey: .stopIds) {
            stopIds = ints
        } else if let strs = try? c.decode([String].self, forKey: .stopIds) {
            stopIds = strs.compactMap(Int.init)
        } else {
            stopIds = nil
        }

        // polylines — may be [RoutePolyline], a string, an object, or absent
        polylines = try? c.decode([RoutePolyline].self, forKey: .polylines)

        textColor   = try? c.decode(String.self, forKey: .textColor)
        type        = try? c.decode(String.self, forKey: .type)
        url         = try? c.decode(String.self, forKey: .url)
        description = try? c.decode(String.self, forKey: .description)
    }
}

nonisolated struct RoutePolyline: Codable, Sendable {
    let id: Int
    let points: [[Double]]
}

nonisolated struct RouteSegment: Codable, Sendable {
    let id: Int
    let points: [[Double]]
}

nonisolated struct TranslocVehicle: Codable, Identifiable, Sendable {
    let id: Int
    let agencyId: Int
    let routeId: Int
    let callName: String
    let heading: Int
    let load: Double
    let position: [Double]

    enum CodingKeys: String, CodingKey {
        case id
        case agencyId = "agency_id"
        case routeId = "route_id"
        case callName = "call_name"
        case heading
        case load
        case position
    }

    nonisolated var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: position[0], longitude: position[1])
    }
}

nonisolated struct TranslocStop: Codable, Identifiable, Sendable {
    let id: Int
    let name: String
    let position: Position
    let routeIds: [Int]?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case position
        case routeIds = "route_ids"
    }

    nonisolated var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: position.latitude, longitude: position.longitude)
    }
}

nonisolated struct TranslocArrival: Codable, Sendable {
    let vehicleId: Int
    let routeId: Int
    let routeName: String
    let stopId: Int
    let stopName: String
    let timestamp: Int

    enum CodingKeys: String, CodingKey {
        case vehicleId = "vehicle_id"
        case routeId = "route_id"
        case routeName = "route_name"
        case stopId = "stop_id"
        case stopName = "stop_name"
        case timestamp
    }

    var arrivalDate: Date {
        Date(timeIntervalSince1970: TimeInterval(timestamp))
    }

    var minutesUntilArrival: Int {
        let now = Date()
        let interval = arrivalDate.timeIntervalSince(now)
        return max(0, Int(interval / 60))
    }
}

// MARK: - Service

actor TranslocService {
    static let shared = TranslocService()

    private let baseURL = "https://hermes.transloc.com/v1"
    private let session: URLSession
    private let logger = Logger(subsystem: "app.hoosride", category: "Transloc")

    private var headers: [String: String] {
        [
            "User-Agent": "TransLoc/4021 CFNetwork/3860.400.51 Darwin/25.3.0",
            "Accept": "application/json",
            "Accept-Language": "en-US,en;q=0.9",
            "app-id": "com.transloc.microtransit",
            "platform": "ios",
            "app-version": "5.3.20"
        ]
    }

    /// Maximum number of retry attempts for transient failures.
    private let maxRetries = 2
    /// Base delay for exponential backoff (seconds). Actual delay = base × 2^attempt + jitter.
    private let retryBaseDelay: TimeInterval = 1.0

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Agencies

    func fetchAgencies() async throws -> [TranslocAgency] {
        let url = try makeURL(path: "/agencies", queryItems: [URLQueryItem(name: "mobile_only", value: "true")])
        let data = try await fetchDecodedData(from: url)
        return try JSONDecoder().decode([TranslocAgency].self, from: data)
    }

    // MARK: - Routes

    func fetchRoutes(agencyId: Int) async throws -> [TranslocRoute] {
        // Try fetching all routes for the agency using route_comparison
        let center = CLLocationCoordinate2D(latitude: 38.035, longitude: -78.50)
        let span = MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
        let region = MKCoordinateRegion(center: center, span: span)

        let southwestLat = region.center.latitude - region.span.latitudeDelta / 2
        let southwestLon = region.center.longitude - region.span.longitudeDelta / 2
        let northeastLat = region.center.latitude + region.span.latitudeDelta / 2
        let northeastLon = region.center.longitude + region.span.longitudeDelta / 2

        let queryItems = [
            URLQueryItem(name: "southwest.latitude", value: String(southwestLat)),
            URLQueryItem(name: "southwest.longitude", value: String(southwestLon)),
            URLQueryItem(name: "northeast.latitude", value: String(northeastLat)),
            URLQueryItem(name: "northeast.longitude", value: String(northeastLon))
        ]

        let url = try makeURL(path: "/route_comparison", queryItems: queryItems)
        logger.info("Fetching routes from: \(url.absoluteString)")

        let data = try await fetchDecodedData(from: url)

        // Log raw response for debugging
        if let jsonString = String(data: data, encoding: .utf8) {
            logger.debug("Routes response: \(jsonString.prefix(500))")
        }

        // The API returns routes from *multiple* agencies (UVA + JAUNT, etc.)
        // in a single array.  Different agencies use different field sets,
        // so a single route that doesn't match our Codable model would kill
        // the entire decode.  We use lenient per-element decoding so that
        // unparseable routes (e.g. JAUNT) are silently skipped.
        let decoded = try TranslocService.lenientDecodeRoutes(from: data)
        let agencyRoutes = decoded.filter { $0.agencyId == agencyId }
        logger.info("Found \(agencyRoutes.count) routes for agency \(agencyId) (decoded \(decoded.count) of total)")
        return agencyRoutes
    }

    // MARK: - Routes + Stops (combined)

    /// Fetch routes AND stops in a single API call from `/route_comparison`.
    ///
    /// The response contains a top-level `stops` array with coordinates
    /// that the old `fetchRoutes` method was ignoring. This method
    /// returns both so we can build a complete `TransitSnapshot`
    /// without relying on hardcoded master data.
    func fetchRoutesAndStops() async throws -> (routes: [TranslocRoute], stops: [TranslocStop]) {
        // Wide bounding box covering all of Charlottesville + UVA
        let queryItems = [
            URLQueryItem(name: "southwest.latitude", value: "37.95"),
            URLQueryItem(name: "southwest.longitude", value: "-78.58"),
            URLQueryItem(name: "northeast.latitude", value: "38.10"),
            URLQueryItem(name: "northeast.longitude", value: "-78.42")
        ]

        let url = try makeURL(path: "/route_comparison", queryItems: queryItems)
        logger.info("Fetching routes+stops from: \(url.absoluteString)")
        let data = try await fetchDecodedData(from: url)

        // Decode routes (lenient — skips unparseable ones)
        let allRoutes = try TranslocService.lenientDecodeRoutes(from: data)

        // Decode stops from the top-level "stops" array
        let stops = TranslocService.lenientDecodeStops(from: data)

        logger.info("Fetched \(allRoutes.count) routes + \(stops.count) stops")
        return (routes: allRoutes, stops: stops)
    }

    // MARK: - Vehicles

    func fetchVehicles(agencyId: Int, routeIds: [Int]) async throws -> [TranslocVehicle] {
        guard !routeIds.isEmpty else {
            logger.warning("No route IDs provided for vehicle fetch")
            return []
        }

        let routeIdsString = routeIds.map(String.init).joined(separator: ",")
        let queryItems = [
            URLQueryItem(name: "agencies", value: String(agencyId)),
            URLQueryItem(name: "routes", value: routeIdsString)
        ]

        let url = try makeURL(path: "/vehicle_statuses", queryItems: queryItems)
        logger.info("Fetching vehicles from: \(url.absoluteString)")

        let data = try await fetchDecodedData(from: url)

        // Log raw response for debugging
        if let jsonString = String(data: data, encoding: .utf8) {
            logger.debug("Vehicles response: \(jsonString)")
        }

        struct Response: Codable {
            let success: Bool
            let vehicles: [TranslocVehicle]
        }

        let response = try JSONDecoder().decode(Response.self, from: data)
        logger.info("Found \(response.vehicles.count) vehicles")
        return response.vehicles
    }

    func fetchAllVehicles(agencyId: Int) async throws -> [TranslocVehicle] {
        // First get all active routes
        let routes = try await fetchRoutes(agencyId: agencyId)
        let activeRouteIds = routes.filter { $0.isActive }.map { $0.id }

        guard !activeRouteIds.isEmpty else {
            logger.warning("No active routes found")
            return []
        }

        logger.info("Found \(activeRouteIds.count) active routes")
        return try await fetchVehicles(agencyId: agencyId, routeIds: activeRouteIds)
    }

    // MARK: - Stops
    // The TransLoc API does not expose a /stops endpoint with coordinates.
    // Stop data comes exclusively from MasterData.swift which has verified
    // coordinates for every stop. Do NOT use this method in production flows
    // — it exists only for potential future API integration.

    @available(*, deprecated, message: "Use MasterDataLoader for stop data. This method cannot provide real coordinates.")
    func fetchStops(agencyId: Int) async throws -> [TranslocStop] {
        logger.warning("fetchStops() called — this returns empty results. Use MasterDataLoader instead.")
        return []
    }

    // MARK: - Arrivals

    func fetchArrivals(routeIds: [Int], stopIds: [Int]? = nil) async throws -> [TranslocArrival] {
        guard !routeIds.isEmpty else { return [] }

        var queryItems = [
            URLQueryItem(name: "routes", value: routeIds.map(String.init).joined(separator: ","))
        ]

        if let stopIds = stopIds, !stopIds.isEmpty {
            queryItems.append(URLQueryItem(name: "stops", value: stopIds.map(String.init).joined(separator: ",")))
        }

        let url = try makeURL(path: "/arrivals", queryItems: queryItems)
        let data = try await fetchDecodedData(from: url)

        struct Response: Codable {
            let success: Bool
            let arrivals: [TranslocArrival]
        }

        let response = try JSONDecoder().decode(Response.self, from: data)
        return response.arrivals
    }

    // MARK: - Private Helpers

    private func makeURL(path: String, queryItems: [URLQueryItem]? = nil) throws -> URL {
        var components = URLComponents(string: baseURL + path)
        components?.queryItems = queryItems?.filter { !$0.value!.isEmpty }

        guard let url = components?.url else {
            throw TranslocError.invalidURL
        }
        return url
    }

    private func fetchDecodedData(from url: URL) async throws -> Data {
        var lastError: Error = TranslocError.networkError(URLError(.unknown))

        for attempt in 0...self.maxRetries {
            if attempt > 0 {
                // Exponential backoff with jitter: base × 2^(attempt-1) + random 0-0.5s
                let delay = retryBaseDelay * pow(2.0, Double(attempt - 1)) + Double.random(in: 0...0.5)
                logger.info("Retry \(attempt)/\(self.maxRetries) after \(String(format: "%.1f", delay))s")
                try await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            }

            var request = URLRequest(url: url)
            request.allHTTPHeaderFields = headers
            request.timeoutInterval = 15

            do {
                let (data, response) = try await session.data(for: request)

                guard let httpResponse = response as? HTTPURLResponse else {
                    throw TranslocError.invalidResponse
                }

                // Server errors (5xx) and rate limits (429) are retryable
                if httpResponse.statusCode == 429 || (500...599).contains(httpResponse.statusCode) {
                    logger.warning("HTTP \(httpResponse.statusCode) — retryable")
                    lastError = TranslocError.invalidResponse
                    continue
                }

                guard (200...299).contains(httpResponse.statusCode) else {
                    let body = String(data: data, encoding: .utf8) ?? "no body"
                    logger.error("HTTP \(httpResponse.statusCode): \(body)")
                    throw TranslocError.invalidResponse
                }

            // Check if it's already valid JSON (starts with { or [)
            if let firstByte = data.first,
               (firstByte == 0x7B || firstByte == 0x5B) { // { or [
                logger.debug("Using raw JSON response")
                return data
            }

            // Try to decode as base64 (old API behavior)
            if let decodedString = String(data: data, encoding: .utf8),
               let decodedData = Data(base64Encoded: decodedString, options: .ignoreUnknownCharacters),
               !decodedData.isEmpty {
                logger.debug("Decoded base64 response")
                return decodedData
            }

            // Return raw data as fallback
            logger.debug("Using raw response (unknown format)")
            return data

        } catch let error as TranslocError {
            throw error  // Non-retryable API errors
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Network errors (timeout, DNS, connection refused) are retryable
            logger.warning("Network error (attempt \(attempt)): \(error.localizedDescription)")
            lastError = TranslocError.networkError(error)
            continue
        }
        }  // end retry loop

        logger.error("All \(self.maxRetries + 1) attempts failed")
        throw lastError
    }
}

// MARK: - Lenient Decoding

extension TranslocService {
    /// Decode a ``{routes: [...]}`` payload, skipping individual routes
    /// that don't conform to ``TranslocRoute`` (e.g. other agencies with
    /// extra / differently-typed fields).
    fileprivate static func lenientDecodeRoutes(from data: Data) throws -> [TranslocRoute] {
        // Step 1: pull out the raw JSON array from under the "routes" key.
        guard let top = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawArray = top["routes"] as? [[String: Any]] else {
            throw TranslocError.invalidResponse
        }

        // Step 2: try to decode each element individually.
        let decoder = JSONDecoder()
        var routes: [TranslocRoute] = []
        var skipped = 0
        for element in rawArray {
            guard let elementData = try? JSONSerialization.data(withJSONObject: element) else {
                skipped += 1
                continue
            }
            do {
                let route = try decoder.decode(TranslocRoute.self, from: elementData)
                routes.append(route)
            } catch {
                skipped += 1
                let name = element["short_name"] as? String ?? "unknown"
                Logger(subsystem: "com.hoosride", category: "TranslocService")
                    .debug("Skipped route '\(name)': \(error.localizedDescription)")
            }
        }
        if skipped > 0 {
            Logger(subsystem: "com.hoosride", category: "TranslocService")
                .info("Lenient decode: \(routes.count) OK, \(skipped) skipped of \(rawArray.count) total")
        }
        return routes
    }

    /// Decode the top-level ``stops`` array from a route_comparison response.
    ///
    /// The API returns stops as ``{id, name, position: [lat, lon], ...}``.
    /// We decode them leniently so a single malformed stop doesn't kill
    /// the entire batch — same philosophy as ``lenientDecodeRoutes``.
    fileprivate static func lenientDecodeStops(from data: Data) -> [TranslocStop] {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawArray = top["stops"] as? [[String: Any]] else {
            return []
        }

        var stops: [TranslocStop] = []
        for element in rawArray {
            guard let id = element["id"] as? Int,
                  let name = element["name"] as? String,
                  let position = element["position"] as? [Double],
                  position.count >= 2 else { continue }

            // Route IDs might be present
            let routeIds = element["route_ids"] as? [Int]

            stops.append(TranslocStop(
                id: id,
                name: name,
                position: Position(latitude: position[0], longitude: position[1]),
                routeIds: routeIds
            ))
        }
        return stops
    }
}

// MARK: - UVA Configuration

extension TranslocService {
    static let uvaAgencyId = 136053671
    static let uvaHealthAgencyId = 140363630

    // Route IDs from newmaster.md
    static let uvaRouteIds = [
        55158,   // Purple Line
        54861,   // Silver Line
        55142,   // Orange Line
        55123,   // Gold Line
        55124,   // Green Line
    ]

    static let uvaHealthRouteIds = [
        52629,   // Fontaine Research Park Shuttle
        52630,   // Medical Research Courtesy Shuttle
        52631,   // Northridge Medical Park Shuttle
        52632,   // UVA Health Employee Shuttle
        52658,   // UVA Health Employee Shuttle (Emmet/Ivy)
    ]
}
