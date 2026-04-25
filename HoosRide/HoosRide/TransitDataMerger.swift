import Foundation
import os.log

/// Merges live TransLoc API data with offline master data.
///
/// **API-first philosophy**: Every active route from the API is included,
/// even if master data doesn't know about it. Master data enriches
/// (better names, verified coordinates) but never gates.
nonisolated enum TransitDataMerger {

    private static let logger = Logger(subsystem: "app.hoosride", category: "DataMerger")

    // MARK: - API-First Route Merging

    /// Merge API routes with master data. API routes are **never dropped** —
    /// master data only enriches them with verified names/colors.
    ///
    /// Old behavior: unknown routes were discarded.
    /// New behavior: unknown routes pass through with API-provided data.
    static func mergeRoutes(
        apiRoutes: [TranslocRoute],
        masterRoutes: [MasterRoute],
        agencyIDs: Set<Int> = [TranslocService.uvaAgencyId, TranslocService.uvaHealthAgencyId]
    ) -> [TranslocRoute] {
        let masterMap = Dictionary(masterRoutes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })

        let merged = apiRoutes.compactMap { apiRoute -> TranslocRoute? in
            // Only include routes from our target agencies
            guard agencyIDs.contains(apiRoute.agencyId) else { return nil }

            // If we have master data, use its verified names/stops
            if let master = masterMap[apiRoute.id] {
                return TranslocRoute(
                    id: apiRoute.id,
                    agencyId: apiRoute.agencyId,
                    shortName: master.shortName,
                    longName: master.name,
                    color: master.color.replacingOccurrences(of: "#", with: ""),
                    isActive: apiRoute.isActive,
                    stopIds: apiRoute.stopIds ?? master.stops.map { $0.id },
                    polylines: apiRoute.polylines,
                    textColor: apiRoute.textColor,
                    type: apiRoute.type,
                    url: apiRoute.url,
                    description: apiRoute.description
                )
            }

            // No master data — use the API route as-is!
            // This is how Night Pilot and other dynamic routes get through.
            logger.info("Route \(apiRoute.shortName) (ID=\(apiRoute.id)) has no master data — using API data directly")
            return apiRoute
        }

        logger.info("Merged \(merged.count) routes (\(merged.filter { masterMap[$0.id] != nil }.count) enriched, \(merged.filter { masterMap[$0.id] == nil }.count) API-only)")
        return merged
    }

    // MARK: - API-First Stop Merging

    /// Build a deduplicated stop list from API stops + master data.
    ///
    /// API stops are the primary source (they come with coordinates).
    /// Master data fills in any gaps (stops referenced by master routes
    /// but not returned by the API).
    static func mergeStops(
        apiStops: [TranslocStop],
        masterRoutes: [MasterRoute]
    ) -> [TranslocStop] {
        // Start with all API stops (keyed by ID for dedup)
        var stopsMap: [Int: TranslocStop] = [:]
        for stop in apiStops {
            stopsMap[stop.id] = stop
        }

        // Fill in gaps from master data
        var masterFilled = 0
        for route in masterRoutes {
            for masterStop in route.stops {
                if stopsMap[masterStop.id] == nil {
                    stopsMap[masterStop.id] = masterStop.toTranslocStop()
                    masterFilled += 1
                }
            }
        }

        if masterFilled > 0 {
            logger.info("Stop merge: \(apiStops.count) from API + \(masterFilled) filled from master data = \(stopsMap.count) total")
        }

        return Array(stopsMap.values)
    }

    // MARK: - Legacy (kept for backward compat)

    /// Build stops from merged routes + master data (old method).
    static func buildStops(from routes: [TranslocRoute], masterRoutes: [MasterRoute]) -> [TranslocStop] {
        let masterMap = Dictionary(masterRoutes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var stopsMap: [Int: TranslocStop] = [:]

        for route in routes {
            guard let master = masterMap[route.id],
                  let stopIds = route.stopIds else { continue }

            for stopId in stopIds {
                if let masterStop = master.stops.first(where: { $0.id == stopId }) {
                    stopsMap[stopId] = masterStop.toTranslocStop()
                }
            }
        }

        return Array(stopsMap.values)
    }
}
