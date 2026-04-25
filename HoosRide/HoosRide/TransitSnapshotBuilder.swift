import Foundation
import CoreLocation

/// Converts raw TransLoc API models into domain-layer `TransitSnapshot`.
///
/// Extracted from `TripPlannerViewModel.buildTransitSnapshot()` for testability.
/// All methods are pure functions with no side effects.
enum TransitSnapshotBuilder {

    /// Build a complete `TransitSnapshot` from TransLoc API models.
    ///
    /// - Parameters:
    ///   - stops: Raw stops from TransLoc API
    ///   - routes: Raw routes from TransLoc API (only active routes with stop IDs are kept)
    ///   - vehicles: Raw vehicles from TransLoc API
    /// - Returns: A domain-layer `TransitSnapshot` with computed segment times and vehicle assignments
    static func build(
        stops: [TranslocStop],
        routes: [TranslocRoute],
        vehicles: [TranslocVehicle]
    ) -> TransitSnapshot {
        let transitStops = stops.map { stop in
            TransitStop(
                id: String(stop.id),
                name: stop.name,
                coordinate: stop.coordinate
            )
        }
        let transitStopsByID = Dictionary(transitStops.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })

        let busRoutes = routes
            .filter { $0.isActive }
            .compactMap { route -> BusRoute? in
                guard let stopIds = route.stopIds else { return nil }
                let stopIDs = stopIds.map(String.init)
                // Build N segments for N stops (including loop-closure: last → first)
                var segmentMinutes: [Double] = []
                for i in 0..<stopIDs.count {
                    let startID = stopIDs[i]
                    let endID = stopIDs[(i + 1) % stopIDs.count]
                    guard let start = transitStopsByID[startID],
                          let end = transitStopsByID[endID] else {
                        segmentMinutes.append(2.0)
                        continue
                    }
                    let dist = GeoUtilities.distance(from: start.coordinate, to: end.coordinate)
                    segmentMinutes.append(max(0.1, dist / 400))
                }
                // Loop time = sum of segments × 1.3 (30% overhead for dwell time, traffic, etc.)
                let loopMinutes = max(1, segmentMinutes.reduce(0, +) * 1.3)

                return BusRoute(
                    id: String(route.id),
                    name: route.shortName,
                    stopIDs: stopIDs,
                    segmentMinutes: segmentMinutes,
                    loopMinutes: loopMinutes
                )
            }

        // Convert vehicles with enhanced live position data
        let busVehicles = vehicles.compactMap { vehicle -> BusVehicle? in
            let vehicleCoord = vehicle.coordinate
            var closestStopID: String?
            var minDistance = Double.infinity

            // Find closest stop on this vehicle's route
            if let route = routes.first(where: { $0.id == vehicle.routeId }),
               let stopIds = route.stopIds {
                for stopId in stopIds {
                    if let stop = transitStopsByID[String(stopId)] {
                        let distance = GeoUtilities.distance(from: vehicleCoord, to: stop.coordinate)
                        if distance < minDistance {
                            minDistance = distance
                            closestStopID = String(stopId)
                        }
                    }
                }
            }

            let progressToNext: Double
            let currentStop = closestStopID ?? String(vehicle.id)
            let nextStop: String

            // Progress: <50m = at stop, >500m = nearly at next, else linear
            if minDistance < 50 {
                progressToNext = 0.0
            } else if minDistance > 500 {
                progressToNext = 0.9
            } else {
                progressToNext = minDistance / 500.0
            }

            // Estimate next stop in sequence
            if let route = routes.first(where: { $0.id == vehicle.routeId }),
               let stopIds = route.stopIds,
               let currentIdx = stopIds.firstIndex(where: { String($0) == currentStop }) {
                let nextIdx = (currentIdx + 1) % stopIds.count
                nextStop = String(stopIds[nextIdx])
            } else {
                nextStop = currentStop
            }

            // Load-based delay: full buses move slower due to more boarding/alighting
            let loadDelay = vehicle.load > 0.7 ? 2.0 : 0.0

            return BusVehicle(
                id: String(vehicle.id),
                routeID: String(vehicle.routeId),
                currentStopID: currentStop,
                nextStopID: nextStop,
                progressToNextStop: progressToNext,
                delayMinutes: loadDelay
            )
        }

        return TransitSnapshot(
            stops: transitStops,
            routes: busRoutes,
            vehicles: busVehicles
        )
    }
}
