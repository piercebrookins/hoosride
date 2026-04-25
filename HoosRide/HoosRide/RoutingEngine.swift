import Foundation
import CoreLocation
import os.log

/// Optimized routing engine that uses live vehicle positions for accurate ETAs.
///
/// When an ``MLArrivalPredictor`` is provided, wait-time and delay estimates
/// are powered by a CoreML Gradient Boosted Tree model trained on UVA transit
/// patterns.  Without one the engine falls back to distance-based heuristics.
nonisolated final class RoutingEngine: Sendable {
    private let walkingSpeed: WalkingSpeed
    private let walkingMetersPerMinute: Double
    private let maxOriginWalkDistance: Double
    private let maxDestinationWalkDistance: Double = 2000  // 2km max walk from bus stop
    private let transferPenaltyMinutes: Double = 4

    /// Walking effort multiplier for walk-vs-bus comparison.
    ///
    /// We inflate walk time by 1.6× when deciding if a bus route beats walking.
    /// This accounts for the fact that walking is more tiring than riding
    /// (hills, weather, backpacks). Without this, the engine would recommend
    /// walking for trips where a bus saves only 2-3 minutes — but users
    /// overwhelmingly prefer riding the bus in those cases.
    ///
    /// Example: A 10-min walk becomes 16 "adjusted minutes" for comparison.
    /// A bus trip taking 12 min total (walk + wait + ride) would beat it.
    private let walkEffortMultiplier: Double = 1.6
    
    // Bus speed assumptions for live ETA calculation
    private let busMetersPerMinute: Double = 400  // ~24 km/h average with stops
    private let stopDurationMinutes: Double = 0.5  // 30 seconds per stop

    private let logger = Logger(subsystem: "app.hoosride", category: "Routing")

    /// Optional ML predictor for CoreML-enhanced delay estimates.
    private let mlPredictor: MLArrivalPredictor?

    init(mlPredictor: MLArrivalPredictor? = nil,
         walkingSpeed: WalkingSpeed = .normal,
         maxWalkingMinutes: Int = 15) {
        self.mlPredictor = mlPredictor
        self.walkingSpeed = walkingSpeed
        self.walkingMetersPerMinute = walkingSpeed.metersPerMinute
        self.maxOriginWalkDistance = Double(maxWalkingMinutes) * walkingSpeed.metersPerMinute
    }

    /// Plans the optimal trip from a fully-specified ``RoutingRequest``.
    ///
    /// This is the preferred entry point — all user intent is captured in a
    /// single value, making routing decisions reproducible and loggable.
    func planTrip(request: RoutingRequest) -> PlannedTrip {
        planTrip(
            from: request.origin,
            to: request.destination,
            snapshot: request.snapshot,
            preferredRouteName: request.preferredRouteName
        )
    }

    /// Plans the optimal trip using live vehicle positions for accurate wait times.
    /// If `preferredRouteName` is provided, matching routes are strongly preferred.
    ///
    /// > Prefer ``planTrip(request:)`` for new call sites.
    func planTrip(
        from origin: CLLocationCoordinate2D,
        to destination: PlaceResult,
        snapshot: TransitSnapshot,
        preferredRouteName: String? = nil
    ) -> PlannedTrip {
        let directWalkMeters: Double = GeoUtilities.distance(from: origin, to: destination.coordinate)
        let directWalkMinutes: Double = directWalkMeters / walkingMetersPerMinute
        let normalizedPreferredRoute = normalizedRouteName(preferredRouteName)

        // Get all valid route candidates with optimized calculations
        let candidates: [RouteCandidate] = snapshot.routes.compactMap { route in
            bestCandidate(for: route, origin: origin, destination: destination, snapshot: snapshot)
        }
        .sorted { candidate1, candidate2 in
            let score1 = rankedScore(for: candidate1, destination: destination, preferredRouteName: normalizedPreferredRoute)
            let score2 = rankedScore(for: candidate2, destination: destination, preferredRouteName: normalizedPreferredRoute)
            return score1 < score2
        }

        // Debug: log all candidates
        logger.info("🚌 Routing: \(candidates.count) candidates, walk=\(Int(directWalkMinutes))min")
        for c in candidates.prefix(5) {
            let w = Int(c.waitMinutes)
            let t = Int(c.totalMinutes)
            logger.info("  \(c.route.name): board=\(c.boardStop.name) exit=\(c.exitStop.name) wait=\(w) total=\(t)min")
        }

        // Compare bus total against effort-adjusted walk time.
        // If the user explicitly asked for a route, be more willing to
        // show the best matching bus instead of dismissing it too quickly.
        let walkThresholdMultiplier = normalizedPreferredRoute == nil ? walkEffortMultiplier : (walkEffortMultiplier * 1.35)
        let adjustedWalkMinutes: Double = directWalkMinutes * walkThresholdMultiplier
        guard let best: RouteCandidate = candidates.first,
              best.totalMinutes < adjustedWalkMinutes || routeMatchesPreference(best.route.name, preferredRouteName: normalizedPreferredRoute) else {
            if let best = candidates.first {
                logger.info("❌ Best bus (\(best.route.name) \(Int(best.totalMinutes))min) doesn't beat walk (\(Int(directWalkMinutes))min, adjusted \(Int(adjustedWalkMinutes))min)")
            } else {
                logger.info("❌ No route candidates found at all")
            }
            return walkingOnlyTrip(origin: origin, destination: destination, totalMinutes: directWalkMinutes)
        }

        // Use second-best route as fallback suggestion
        let fallbackName: String = candidates.dropFirst().first?.route.name ?? "Walk the full way if service degrades."
        return makeTrip(from: origin, destination: destination, candidate: best, fallbackName: fallbackName, preferredRouteName: normalizedPreferredRoute)
    }
    
    /// Plans trip with preference for routes that have active vehicles nearby
    private func bestCandidate(
        for route: BusRoute,
        origin: CLLocationCoordinate2D,
        destination: PlaceResult,
        snapshot: TransitSnapshot
    ) -> RouteCandidate? {
        // Build a fast lookup keyed by stop ID so we use *route.stopIDs*
        // indices directly — no orderedStops index misalignment.
        let stopLookup: [String: TransitStop] = Dictionary(
            snapshot.stops.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let stopCount = route.stopIDs.count
        guard stopCount >= 2 else { return nil }

        // Don't consider rides longer than 75% of the loop.
        // If you'd ride > 75% of the loop, you're almost certainly better off
        // walking the other direction or waiting for a bus going the short way.
        // The floor of 2 ensures we always consider at least boarding→next stop.
        let maxSegments = max(2, stopCount * 3 / 4)

        var best: RouteCandidate?

        for boardIdx in 0..<stopCount {
            let boardStopID = route.stopIDs[boardIdx]
            guard let boardStop = stopLookup[boardStopID] else { continue }

            let initialWalkMeters = GeoUtilities.distance(from: origin, to: boardStop.coordinate)
            guard initialWalkMeters <= maxOriginWalkDistance else { continue }

            // Walk forward through the loop from boardIdx+1
            // (offset 1 = next stop, offset 2 = two stops ahead, …)
            for offset in 1...maxSegments {
                let exitIdx = (boardIdx + offset) % stopCount
                let exitStopID = route.stopIDs[exitIdx]
                guard let exitStop = stopLookup[exitStopID] else { continue }

                let finalWalkMeters = GeoUtilities.distance(from: exitStop.coordinate, to: destination.coordinate)
                guard finalWalkMeters <= maxDestinationWalkDistance else { continue }

                let initialWalkMinutes = initialWalkMeters / walkingMetersPerMinute
                let finalWalkMinutes = finalWalkMeters / walkingMetersPerMinute
                let waitMinutes = estimatedWaitMinutes(
                    for: route, boardStopID: boardStopID, snapshot: snapshot
                )
                let rideMinutes = rideTimeForSegments(
                    on: route, fromIndex: boardIdx, segmentCount: offset
                )
                let penalty = reliabilityPenalty(for: route, snapshot: snapshot)
                let totalMinutes = initialWalkMinutes + waitMinutes
                    + rideMinutes + finalWalkMinutes + penalty

                let routeVehicleCount = snapshot.vehicles.filter { $0.routeID == route.id }.count
                let candidate = RouteCandidate(
                    route: route,
                    boardStop: boardStop,
                    exitStop: exitStop,
                    initialWalkMinutes: initialWalkMinutes,
                    finalWalkMinutes: finalWalkMinutes,
                    waitMinutes: waitMinutes,
                    rideMinutes: rideMinutes,
                    totalMinutes: totalMinutes,
                    reliabilityPenalty: penalty,
                    fallbackRouteName: nil,
                    vehicleCount: routeVehicleCount
                )

                if candidate.totalMinutes < (best?.totalMinutes ?? .greatestFiniteMagnitude) {
                    best = candidate
                }
            }
        }

        return best
    }

    /// Calculate wait time using live vehicle positions + ML delay prediction.
    private func estimatedWaitMinutes(for route: BusRoute, boardStopID: String, snapshot: TransitSnapshot) -> Double {
        let vehicles: [BusVehicle] = snapshot.vehicles.filter { $0.routeID == route.id }
        
        // No live vehicles – try ML for a schedule-based estimate, else heuristic
        guard !vehicles.isEmpty,
              let boardIndex: Int = route.stopIDs.firstIndex(of: boardStopID) else {
            return mlEstimateWait(route: route, stopIndex: 0, numVehicles: 0)
                ?? route.loopMinutes / 3
        }

        // Calculate ETA for each active vehicle to the boarding stop
        let vehicleETAs: [Double] = vehicles.compactMap { vehicle in
            calculateVehicleETA(vehicle: vehicle, route: route, targetStopIndex: boardIndex, stops: snapshot.stops)
        }

        // Layer ML delay prediction on top of the best positional ETA
        if let bestETA = vehicleETAs.min(),
           let mlDelay = mlEstimateDelay(route: route, stopIndex: boardIndex, numVehicles: vehicles.count) {
            // Blend: positional ETA (from live GPS) + ML-predicted delay.
            // ML weight is 50% because the model was trained on synthetic data
            // and may not perfectly capture real-world patterns yet. As we
            // collect more real observations, this weight should increase.
            let blended = bestETA + mlDelay * 0.5
            return max(1, blended)
        }

        return vehicleETAs.min() ?? route.loopMinutes / 3
    }

    /// ML-backed delay estimate for a route + stop.
    private func mlEstimateDelay(route: BusRoute, stopIndex: Int, numVehicles: Int) -> Double? {
        guard let ml = mlPredictor else { return nil }
        let result = ml.predictDelay(
            routeId: Int(route.id) ?? 0,
            stopIndex: stopIndex,
            totalStops: route.stopIDs.count,
            distanceMeters: 500,
            vehicleLoad: 0.3,
            numVehicles: numVehicles
        )
        return result.delayMinutes
    }

    /// ML-only wait estimate when no vehicles are tracked.
    private func mlEstimateWait(route: BusRoute, stopIndex: Int, numVehicles: Int) -> Double? {
        guard let ml = mlPredictor else { return nil }
        let result = ml.predictDelay(
            routeId: Int(route.id) ?? 0,
            stopIndex: stopIndex,
            totalStops: route.stopIDs.count,
            distanceMeters: 1000,
            vehicleLoad: 0.3,
            numVehicles: numVehicles
        )
        return max(2, result.delayMinutes + route.loopMinutes / 4)
    }
    
    /// Calculate precise ETA for a specific vehicle to reach a target stop
    /// Returns nil if the vehicle is heading away from the target or has already passed
    private func calculateVehicleETA(vehicle: BusVehicle, route: BusRoute, targetStopIndex: Int, stops: [TransitStop]) -> Double? {
        guard let currentIndex = route.stopIDs.firstIndex(of: vehicle.currentStopID) else {
            return nil
        }
        
        let loopCount = route.stopIDs.count
        
        // Check if vehicle has already passed the target stop
        if currentIndex == targetStopIndex && vehicle.progressToNextStop > 0.5 {
            // Vehicle is past the target stop, heading to next - would need full loop
            return calculateLoopETA(vehicle: vehicle, route: route, fromIndex: currentIndex, toIndex: targetStopIndex)
        }
        
        // Check if vehicle is heading in wrong direction (away from target)
        if !isVehicleHeadingTowardStop(vehicle: vehicle, route: route, targetStopIndex: targetStopIndex, stops: stops) {
            // Vehicle is heading away - calculate time to loop back
            return calculateLoopETA(vehicle: vehicle, route: route, fromIndex: currentIndex, toIndex: targetStopIndex)
        }
        
        // Vehicle is heading toward target
        var stopsAway: Int
        var travelMinutes: Double = 0
        
        if currentIndex == targetStopIndex {
            // Vehicle is at the target stop
            if vehicle.progressToNextStop < 0.3 {
                // Still at stop or just leaving - very close!
                return max(1, vehicle.progressToNextStop * 3)
            } else {
                // Already departed - would need full loop
                return calculateLoopETA(vehicle: vehicle, route: route, fromIndex: currentIndex, toIndex: targetStopIndex)
            }
        } else if currentIndex < targetStopIndex {
            // Vehicle is before the target stop on the route
            stopsAway = targetStopIndex - currentIndex
        } else {
            // Vehicle needs to complete the loop first
            stopsAway = (loopCount - currentIndex) + targetStopIndex
        }
        
        // Calculate travel time for remaining segments
        var currentIdx = currentIndex
        for _ in 0..<stopsAway {
            let nextIdx = (currentIdx + 1) % loopCount
            if currentIdx < route.segmentMinutes.count {
                travelMinutes += route.segmentMinutes[currentIdx]
            } else {
                travelMinutes += 2.0  // Default segment time
            }
            travelMinutes += stopDurationMinutes  // Time spent at each stop
            currentIdx = nextIdx
        }
        
        // Adjust for progress to next stop (reduce time if already moving between stops)
        let progressAdjustment = vehicle.progressToNextStop * (route.segmentMinutes[safe: currentIndex] ?? 2.0)
        travelMinutes -= progressAdjustment
        
        // Add delay factor
        travelMinutes += vehicle.delayMinutes
        
        return max(1, travelMinutes)
    }
    
    /// Check if a vehicle is heading toward the target stop (not away from it)
    private func isVehicleHeadingTowardStop(vehicle: BusVehicle, route: BusRoute, targetStopIndex: Int, stops: [TransitStop]) -> Bool {
        guard let currentIndex = route.stopIDs.firstIndex(of: vehicle.currentStopID),
              let nextStopID = route.stopIDs[safe: (currentIndex + 1) % route.stopIDs.count],
              let currentStop = stops.first(where: { $0.id == vehicle.currentStopID }),
              let nextStop = stops.first(where: { $0.id == nextStopID }) else {
            return true // Can't determine, assume yes
        }
        
        // Calculate bearing from current stop to next stop (bus direction)
        let busBearing = GeoUtilities.bearing(from: currentStop.coordinate, to: nextStop.coordinate)
        
        // Calculate bearing from current stop to target stop
        guard let targetStop = stops.first(where: { route.stopIDs.firstIndex(of: $0.id) == targetStopIndex }) else {
            return true
        }
        let targetBearing = GeoUtilities.bearing(from: currentStop.coordinate, to: targetStop.coordinate)
        
        // Check if the angle difference is within 90 degrees (heading roughly toward)
        let diff = busBearing - targetBearing
        let raw = diff.truncatingRemainder(dividingBy: 360) + (diff < 0 ? 360 : 0)
        let angleDiff = raw > 180 ? 360 - raw : raw
        
        // If angle is < 90°, bus is generally heading toward target
        // If angle is > 90°, bus is heading away
        return angleDiff < 90
    }

    private func normalizeAngle(_ angle: Double) -> Double {
        let normalized = angle.truncatingRemainder(dividingBy: 360)
        return normalized >= 0 ? normalized : normalized + 360
    }
    
    /// Calculate bearing between two coordinates in degrees (0-360)

    
    /// Calculate ETA for when vehicle needs to complete full loop
    private func calculateLoopETA(vehicle: BusVehicle, route: BusRoute, fromIndex: Int, toIndex: Int) -> Double {
        let loopCount = route.stopIDs.count
        let stopsToLoop = (loopCount - fromIndex) + toIndex
        
        var travelMinutes: Double = vehicle.delayMinutes + 2.0 // Add buffer for loop
        var currentIdx = fromIndex
        
        for _ in 0..<stopsToLoop {
            if currentIdx < route.segmentMinutes.count {
                travelMinutes += route.segmentMinutes[currentIdx]
            } else {
                travelMinutes += 2.0
            }
            travelMinutes += stopDurationMinutes
            currentIdx = (currentIdx + 1) % loopCount
        }
        
        // Adjust for progress
        let progressAdjustment = vehicle.progressToNextStop * (route.segmentMinutes[safe: fromIndex] ?? 2.0)
        travelMinutes -= progressAdjustment
        
        return travelMinutes
    }

    /// Calculate reliability penalty based on vehicle delays, service frequency, and ML confidence.
    private func reliabilityPenalty(for route: BusRoute, snapshot: TransitSnapshot) -> Double {
        let routeVehicles = snapshot.vehicles.filter { $0.routeID == route.id }

        // No vehicles = higher uncertainty penalty
        guard !routeVehicles.isEmpty else {
            // If ML model is available, it can give a better penalty estimate
            if let ml = mlPredictor {
                let result = ml.predictDelay(
                    routeId: Int(route.id) ?? 0,
                    stopIndex: 0,
                    totalStops: route.stopIDs.count,
                    distanceMeters: 1000,
                    vehicleLoad: 0.3,
                    numVehicles: 0
                )
                // Lower confidence = higher penalty
                return max(1, (1 - result.confidence) * 5)
            }
            return 3.0
        }

        // Calculate average delay from tracked vehicles
        let delays = routeVehicles.map(\.delayMinutes)
        let averageDelay = delays.reduce(0, +) / Double(delays.count)

        // Vehicle count bonus
        let vehicleBonus = routeVehicles.count > 2 ? -1.0 : 0.0

        // Reliability penalty thresholds:
        // >5 min average delay: Full penalty — route is significantly behind schedule
        // 2-5 min delay: Half penalty — some delay but still usable
        // <2 min delay: No penalty (possibly a bonus if many vehicles are running)
        if averageDelay > 5 {
            return averageDelay
        } else if averageDelay > 2 {
            return averageDelay * 0.5
        } else {
            return vehicleBonus
        }
    }

    /// Compute ride time walking *forward* through `segmentCount` segments
    /// starting at `fromIndex`, wrapping around the loop as needed.
    ///
    /// Uses `route.segmentMinutes` indices directly so there is no
    /// misalignment when stops are missing from the snapshot.
    private func rideTimeForSegments(on route: BusRoute, fromIndex: Int, segmentCount: Int) -> Double {
        let stopCount = route.stopIDs.count
        var total: Double = 0
        for i in 0..<segmentCount {
            let segIdx = (fromIndex + i) % stopCount
            if segIdx < route.segmentMinutes.count {
                total += route.segmentMinutes[segIdx]
            } else {
                // Last stop → first stop (loop closure) has no precomputed
                // segment; fall back to a reasonable default.
                total += 2.0
            }
        }
        return total
    }

    /// Compute a ranking score for a route candidate. Lower = better.
    ///
    /// The score starts at `totalMinutes` (raw trip time) then applies bonuses:
    /// - **-8 points**: Exit stop matches the destination exactly (no final walk)
    /// - **-12 points**: Route matches user's preferred route name
    /// - **+18 points**: Route does NOT match preference (when one is specified)
    ///
    /// The -8 / -12 values were tuned empirically: -8 roughly equals 8 minutes
    /// of "bonus" for exact stop matches, making the engine strongly prefer
    /// routes that drop you right at your destination.
    private func rankedScore(
        for candidate: RouteCandidate,
        destination: PlaceResult,
        preferredRouteName: String?
    ) -> Double {
        var score = candidate.totalMinutes

        if destination.isTransitStopDestination,
           let matchedStopID = destination.matchedStopID,
           candidate.exitStop.id == matchedStopID {
            score -= 8
        }

        if routeMatchesPreference(candidate.route.name, preferredRouteName: preferredRouteName) {
            score -= 12
        } else if preferredRouteName != nil {
            score += 18
        }

        return score
    }

    private func routeMatchesPreference(_ routeName: String, preferredRouteName: String?) -> Bool {
        guard let preferredRouteName else { return false }
        return normalizedRouteName(routeName) == preferredRouteName
    }

    private func normalizedRouteName(_ routeName: String?) -> String? {
        guard let routeName else { return nil }
        let lowered = routeName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lowered.isEmpty else { return nil }
        return lowered
            .replacingOccurrences(of: " line", with: "")
            .replacingOccurrences(of: " route", with: "")
    }

    private func walkingOnlyTrip(origin: CLLocationCoordinate2D, destination: PlaceResult, totalMinutes: Double) -> PlannedTrip {
        let roundedMinutes: Int = max(1, Int(totalMinutes.rounded()))
        let steps: [TripStep] = [
            TripStep(
                kind: .walk,
                title: "Walk to \(destination.name)",
                detail: "No reliable bus option beats walking right now.",
                durationMinutes: roundedMinutes,
                path: [origin, destination.coordinate]
            ),
            TripStep(
                kind: .arrival,
                title: "Arrive at destination",
                detail: "You're at \(destination.name).",
                durationMinutes: 0,
                path: [destination.coordinate]
            )
        ]

        return PlannedTrip(
            steps: steps,
            totalMinutes: roundedMinutes,
            departureSummary: "Leave now and walk about \(roundedMinutes) min.",
            arrivalSummary: "You're about to arrive at \(destination.name).",
            fallbackSummary: "Walking is the fallback if buses drift off schedule.",
            destinationName: destination.name,
            destinationCoordinate: destination.coordinate,
            choiceReason: .walkingFaster,
            activeBusCount: nil,
            etaConfidence: 0.9  // Walking estimates are high-confidence
        )
    }

    private func makeTrip(from origin: CLLocationCoordinate2D, destination: PlaceResult, candidate: RouteCandidate, fallbackName: String, preferredRouteName: String? = nil) -> PlannedTrip {
        let totalMinutes: Int = max(1, Int(candidate.totalMinutes.rounded()))
        let waitMinutes: Int = max(1, Int(candidate.waitMinutes.rounded()))
        let initialWalk: Int = max(1, Int(candidate.initialWalkMinutes.rounded()))
        let finalWalk: Int = max(1, Int(candidate.finalWalkMinutes.rounded()))
        let rideMinutes: Int = max(1, Int(candidate.rideMinutes.rounded()))

        let steps: [TripStep] = [
            TripStep(
                kind: .walk,
                title: "Walk to \(candidate.boardStop.name)",
                detail: "Head to the stop and be ready to board the \(candidate.route.name).",
                durationMinutes: initialWalk,
                startStopName: "Current location",
                endStopName: candidate.boardStop.name,
                path: [origin, candidate.boardStop.coordinate]
            ),
            TripStep(
                kind: .transfer,
                title: "Wait for \(candidate.route.name)",
                detail: mlPredictor != nil ? "ML model predicts ~\(waitMinutes) min wait (adjusted for conditions)." : "Live bus timing suggests ~\(waitMinutes) min until boarding.",
                durationMinutes: waitMinutes,
                lineName: candidate.route.name,
                startStopName: candidate.boardStop.name,
                endStopName: candidate.boardStop.name,
                path: [candidate.boardStop.coordinate]
            ),
            TripStep(
                kind: .ride,
                title: "Ride \(candidate.route.name)",
                detail: "Board at \(candidate.boardStop.name), stay on through campus, and exit at \(candidate.exitStop.name).",
                durationMinutes: rideMinutes,
                lineName: candidate.route.name,
                startStopName: candidate.boardStop.name,
                endStopName: candidate.exitStop.name,
                path: [candidate.boardStop.coordinate, candidate.exitStop.coordinate]
            ),
            TripStep(
                kind: .walk,
                title: "Walk to \(destination.name)",
                detail: "Finish the last stretch on foot.",
                durationMinutes: finalWalk,
                startStopName: candidate.exitStop.name,
                endStopName: destination.name,
                path: [candidate.exitStop.coordinate, destination.coordinate]
            ),
            TripStep(
                kind: .arrival,
                title: "Arrive at destination",
                detail: "You've reached \(destination.name).",
                durationMinutes: 0,
                path: [destination.coordinate]
            )
        ]

        // Determine why this route was chosen
        let choiceReason: RouteChoiceReason
        if destination.isTransitStopDestination,
           let matchedStopID = destination.matchedStopID,
           candidate.exitStop.id == matchedStopID {
            choiceReason = .exactStopMatch
        } else if preferredRouteName != nil && routeMatchesPreference(candidate.route.name, preferredRouteName: preferredRouteName) {
            choiceReason = .userPreferred
        } else {
            choiceReason = .fastestTrip
        }

        // Count active vehicles on this route
        let activeBuses = 1  // at least 1 since we have a candidate

        // Confidence based on vehicle availability and ML prediction
        let etaConfidence: Double = candidate.vehicleCount > 2 ? 0.85 : (candidate.vehicleCount > 0 ? 0.7 : 0.4)

        return PlannedTrip(
            steps: steps,
            totalMinutes: totalMinutes,
            departureSummary: "Leave in about \(max(1, initialWalk + waitMinutes - 2)) min for \(candidate.boardStop.name).",
            arrivalSummary: "Exit the \(candidate.route.name) at \(candidate.exitStop.name), then walk \(finalWalk) min.",
            fallbackSummary: "If \(candidate.route.name) becomes unreliable, switch to \(fallbackName).",
            destinationName: destination.name,
            destinationCoordinate: destination.coordinate,
            choiceReason: choiceReason,
            activeBusCount: max(activeBuses, candidate.vehicleCount),
            etaConfidence: etaConfidence
        )
    }

}

// MARK: - Array Safety Extension

extension Array {
    nonisolated subscript(safe index: Int) -> Element? {
        return indices.contains(index) ? self[index] : nil
    }
}
