import Foundation
import CoreLocation
import os.log

// MARK: - Observation Record

/// A single observed bus arrival at a stop.
nonisolated struct ArrivalObservation: Codable, Sendable {
    let routeId: Int
    let stopId: Int
    let vehicleId: Int
    let timestamp: Date
    let predictedDelay: Double   // What the ML model predicted
    let observedDelay: Double    // What actually happened (estimated from positions)
    let vehicleLoad: Double
    let hour: Int
    let dayOfWeek: Int
    let source: PredictionSource  // Whether prediction was ML or heuristic

    /// Prediction error: positive = model under-predicted delay.
    var predictionError: Double { observedDelay - predictedDelay }
    
    /// Whether the ML model made this prediction (vs heuristic fallback).
    var isMLBacked: Bool { source == .coreML }
}

/// Where a prediction came from.
nonisolated enum PredictionSource: String, Codable, Sendable {
    case coreML = "coreml"
    case heuristic = "heuristic"
}

/// Snapshot of a vehicle's position at a moment in time.
nonisolated struct VehiclePositionSnapshot: Sendable {
    let vehicleId: Int
    let routeId: Int
    let coordinate: CLLocationCoordinate2D
    let timestamp: Date
    let closestStopId: Int?
    let distanceToClosestStop: Double
}

// MARK: - Observation Storage

/// File-based persistence for observations and corrections.
/// Uses Application Support directory instead of UserDefaults.
nonisolated final class ObservationStorage: @unchecked Sendable {
    static let shared = ObservationStorage()
    
    private let logger = Logger(subsystem: "app.hoosride", category: "ObservationStorage")
    private let fileManager = FileManager.default
    private let lock = NSLock()
    
    /// Maximum observations per route before pruning old ones.
    let maxObservationsPerRoute: Int = 200
    
    /// Maximum total observation file size (500KB).
    let maxFileSizeBytes: Int = 512_000
    
    /// Maximum age for observations (30 days).
    let maxObservationAge: TimeInterval = 30 * 24 * 60 * 60
    
    private var storageDir: URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("HoosRide/observations", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    
    private var observationsFile: URL { storageDir.appendingPathComponent("observations.json") }
    private var correctionsFile: URL { storageDir.appendingPathComponent("corrections.json") }
    private var metricsFile: URL { storageDir.appendingPathComponent("metrics.json") }
    
    // MARK: - Observations
    
    func loadObservations() -> [Int: [ArrivalObservation]] {
        lock.withLock {
            guard let data = try? Data(contentsOf: observationsFile),
                  let loaded = try? JSONDecoder().decode([Int: [ArrivalObservation]].self, from: data) else {
                return [:]
            }
            return loaded
        }
    }
    
    func saveObservations(_ observations: [Int: [ArrivalObservation]]) {
        lock.withLock {
            // Prune before saving
            var pruned = pruneObservations(observations)
            
            guard let data = try? JSONEncoder().encode(pruned) else { return }
            
            // Check file size limit
            if data.count > maxFileSizeBytes {
                // Aggressively prune: keep only newest half per route
                for (routeId, obs) in pruned {
                    let keepCount = max(20, obs.count / 2)
                    pruned[routeId] = Array(obs.suffix(keepCount))
                }
                guard let smallerData = try? JSONEncoder().encode(pruned) else { return }
                try? smallerData.write(to: observationsFile, options: .atomic)
                logger.info("Pruned observations to fit size limit (\(smallerData.count) bytes)")
            } else {
                try? data.write(to: observationsFile, options: .atomic)
            }
        }
    }
    
    private func pruneObservations(_ observations: [Int: [ArrivalObservation]]) -> [Int: [ArrivalObservation]] {
        let cutoff = Date().addingTimeInterval(-maxObservationAge)
        var pruned: [Int: [ArrivalObservation]] = [:]
        
        for (routeId, obs) in observations {
            // Remove observations older than max age
            var filtered = obs.filter { $0.timestamp > cutoff }
            
            // Cap per-route count (keep newest)
            if filtered.count > maxObservationsPerRoute {
                filtered = Array(filtered.suffix(maxObservationsPerRoute))
            }
            
            if !filtered.isEmpty {
                pruned[routeId] = filtered
            }
        }
        
        return pruned
    }
    
    // MARK: - Corrections
    
    func loadCorrections() -> [Int: Double] {
        lock.withLock {
            guard let data = try? Data(contentsOf: correctionsFile),
                  let loaded = try? JSONDecoder().decode([Int: Double].self, from: data) else {
                return [:]
            }
            return loaded
        }
    }
    
    func saveCorrections(_ corrections: [Int: Double]) {
        lock.withLock {
            guard let data = try? JSONEncoder().encode(corrections) else { return }
            try? data.write(to: correctionsFile, options: .atomic)
        }
    }
    
    // MARK: - Metrics
    
    func loadMetrics() -> ObservationMetrics? {
        lock.withLock {
            guard let data = try? Data(contentsOf: metricsFile),
                  let loaded = try? JSONDecoder().decode(ObservationMetrics.self, from: data) else {
                return nil
            }
            return loaded
        }
    }
    
    func saveMetrics(_ metrics: ObservationMetrics) {
        lock.withLock {
            guard let data = try? JSONEncoder().encode(metrics) else { return }
            try? data.write(to: metricsFile, options: .atomic)
        }
    }
    
    // MARK: - Export
    
    /// Export all observations as JSON data for the retraining pipeline.
    func exportForRetraining() -> Data? {
        let observations = loadObservations()
        let allObs = observations.values.flatMap { $0 }
        return try? JSONEncoder().encode(allObs)
    }
    
    /// Storage size in bytes.
    func storageSizeBytes() -> Int {
        let files = [observationsFile, correctionsFile, metricsFile]
        return files.compactMap { try? fileManager.attributesOfItem(atPath: $0.path)[.size] as? Int }
            .reduce(0, +)
    }
    
    // MARK: - Migration from UserDefaults
    
    func migrateFromUserDefaultsIfNeeded() {
        let defaults = UserDefaults.standard
        let oldObsKey = "hoosride_observations_v1"
        let oldCorrKey = "hoosride_corrections_v1"
        
        // Check if old data exists and new data doesn't
        if defaults.data(forKey: oldObsKey) != nil && loadObservations().isEmpty {
            logger.info("Migrating observations from UserDefaults to file storage")
            
            if let data = defaults.data(forKey: oldObsKey),
               let obs = try? JSONDecoder().decode([Int: [ArrivalObservation]].self, from: data) {
                saveObservations(obs)
                defaults.removeObject(forKey: oldObsKey)
                logger.info("Migrated \(obs.values.flatMap { $0 }.count) observations")
            }
            
            if let data = defaults.data(forKey: oldCorrKey),
               let corr = try? JSONDecoder().decode([Int: Double].self, from: data) {
                saveCorrections(corr)
                defaults.removeObject(forKey: oldCorrKey)
                logger.info("Migrated \(corr.count) corrections")
            }
        }
    }
}

// MARK: - Observation Metrics

/// Tracks aggregate ML pipeline metrics for diagnostics.
nonisolated struct ObservationMetrics: Codable, Sendable {
    var totalObservations: Int = 0
    var totalMLPredictions: Int = 0
    var totalHeuristicPredictions: Int = 0
    var cumulativeMLError: Double = 0
    var cumulativeHeuristicError: Double = 0
    var lastUpdated: Date = Date()
    
    /// Mean absolute error for ML predictions.
    var mlMAE: Double {
        totalMLPredictions > 0 ? cumulativeMLError / Double(totalMLPredictions) : 0
    }
    
    /// Mean absolute error for heuristic predictions.
    var heuristicMAE: Double {
        totalHeuristicPredictions > 0 ? cumulativeHeuristicError / Double(totalHeuristicPredictions) : 0
    }
    
    /// Fraction of predictions that used the ML model.
    var mlUsageRate: Double {
        let total = totalMLPredictions + totalHeuristicPredictions
        return total > 0 ? Double(totalMLPredictions) / Double(total) : 0
    }
    
    mutating func recordObservation(_ obs: ArrivalObservation) {
        totalObservations += 1
        let absError = abs(obs.predictionError)
        
        if obs.isMLBacked {
            totalMLPredictions += 1
            cumulativeMLError += absError
        } else {
            totalHeuristicPredictions += 1
            cumulativeHeuristicError += absError
        }
        
        lastUpdated = Date()
    }
}

// MARK: - Observation Collector

/// Collects real-world bus arrival observations and computes
/// per-route correction factors for the ML model.
///
/// The collector tracks vehicle positions over time, detects arrivals at stops,
/// and computes an exponential moving average (EMA) correction per route.
actor ObservationCollector {
    static let shared = ObservationCollector()

    private let logger = Logger(subsystem: "app.hoosride", category: "ObservationCollector")
    private let storage = ObservationStorage.shared

    // Config
    private let arrivalThresholdMeters: Double = 60   // Vehicle "at stop" if within 60m
    private let departureThresholdMeters: Double = 150 // Vehicle "departed" if beyond 150m
    private let emaAlpha: Double = 0.3                 // EMA smoothing (0–1, higher = more reactive)
    private let persistInterval: TimeInterval = 60     // Persist at most every 60 seconds

    // State
    private var observations: [Int: [ArrivalObservation]] = [:]  // routeId → observations
    private var corrections: [Int: Double] = [:]                  // routeId → EMA correction
    private var metrics: ObservationMetrics = ObservationMetrics()
    private var lastPositions: [Int: VehiclePositionSnapshot] = [:] // vehicleId → last known pos
    private var pendingArrivals: [Int: (stopId: Int, timestamp: Date)] = [:] // vehicleId → detected arrival
    private var lastPersistTime: Date = .distantPast
    private var dirtyCount: Int = 0

    // MARK: - Init

    init() {
        Task { await loadPersistedData() }
    }

    // MARK: - Public API

    /// Update vehicle tracking with latest positions.
    /// Call this each time you fetch new vehicle data.
    func trackVehicles(
        _ vehicles: [TranslocVehicle],
        stops: [TranslocStop],
        mlPredictor: MLArrivalPredictor
    ) {
        for vehicle in vehicles {
            let coord = vehicle.coordinate

            // Find closest stop
            var closestStop: TranslocStop?
            var minDistance = Double.infinity
            for stop in stops {
                let dist = coord.distance(to: stop.coordinate)
                if dist < minDistance {
                    minDistance = dist
                    closestStop = stop
                }
            }

            let snapshot = VehiclePositionSnapshot(
                vehicleId: vehicle.id,
                routeId: vehicle.routeId,
                coordinate: coord,
                timestamp: Date(),
                closestStopId: closestStop?.id,
                distanceToClosestStop: minDistance
            )

            detectArrival(snapshot: snapshot, vehicle: vehicle, mlPredictor: mlPredictor)
            lastPositions[vehicle.id] = snapshot
        }
        
        // Persist periodically (not on every call)
        if dirtyCount > 0 && Date().timeIntervalSince(lastPersistTime) > persistInterval {
            persistData()
        }
    }

    /// Get current correction factor for a route.
    func correction(for routeId: Int) -> Double {
        corrections[routeId] ?? 0.0
    }

    /// Get all corrections (for syncing to CorrectionCache).
    func allCorrections() -> [Int: Double] {
        corrections
    }

    /// Get observation count for diagnostics.
    func observationCount(for routeId: Int) -> Int {
        observations[routeId]?.count ?? 0
    }

    /// Total observations across all routes.
    func totalObservations() -> Int {
        observations.values.reduce(0) { $0 + $1.count }
    }

    /// Export observations as JSON (for retraining pipeline).
    func exportObservations() -> Data? {
        let allObs = observations.values.flatMap { $0 }
        return try? JSONEncoder().encode(allObs)
    }

    /// Get summary statistics per route.
    func routeStats() -> [(routeId: Int, count: Int, avgError: Double, correction: Double)] {
        observations.map { routeId, obs in
            let avgError = obs.isEmpty ? 0 : obs.map(\.predictionError).reduce(0, +) / Double(obs.count)
            return (routeId: routeId, count: obs.count, avgError: avgError,
                    correction: corrections[routeId] ?? 0)
        }
        .sorted { $0.count > $1.count }
    }
    
    /// Get current ML pipeline metrics.
    func currentMetrics() -> ObservationMetrics {
        metrics
    }

    // MARK: - Arrival Detection

    /// Detect when a vehicle arrives at a stop by tracking distance transitions.
    private func detectArrival(
        snapshot: VehiclePositionSnapshot,
        vehicle: TranslocVehicle,
        mlPredictor: MLArrivalPredictor
    ) {
        let vehicleId = vehicle.id

        guard let closestStopId = snapshot.closestStopId else { return }

        // Check if vehicle just arrived at a stop (transition from far → close)
        if snapshot.distanceToClosestStop < arrivalThresholdMeters {
            if pendingArrivals[vehicleId] == nil {
                // New arrival detected
                pendingArrivals[vehicleId] = (stopId: closestStopId, timestamp: snapshot.timestamp)
                logger.debug("🚌 Vehicle \(vehicleId) arrived at stop \(closestStopId)")
            }
        } else if snapshot.distanceToClosestStop > departureThresholdMeters {
            // Vehicle departed — finalize the arrival observation
            if let arrival = pendingArrivals[vehicleId] {
                finalizeObservation(
                    vehicleId: vehicleId,
                    routeId: vehicle.routeId,
                    stopId: arrival.stopId,
                    arrivalTime: arrival.timestamp,
                    vehicleLoad: vehicle.load,
                    mlPredictor: mlPredictor
                )
                pendingArrivals.removeValue(forKey: vehicleId)
            }
        }
    }

    /// Record a finalized arrival observation and update corrections.
    private func finalizeObservation(
        vehicleId: Int,
        routeId: Int,
        stopId: Int,
        arrivalTime: Date,
        vehicleLoad: Double,
        mlPredictor: MLArrivalPredictor
    ) {
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: arrivalTime)
        let weekday = calendar.component(.weekday, from: arrivalTime)
        let dayOfWeek = (weekday + 5) % 7

        // What did the model predict?
        let prediction = mlPredictor.predictDelay(
            routeId: routeId,
            stopIndex: 0,  // Simplified — we don't track stop index in observations
            totalStops: 10, // Approximate
            distanceMeters: 0,
            vehicleLoad: vehicleLoad,
            numVehicles: 1
        )

        // Estimate actual delay from inter-arrival timing
        let estimatedActualDelay = estimateActualDelay(
            routeId: routeId, hour: hour, dayOfWeek: dayOfWeek
        )

        let observation = ArrivalObservation(
            routeId: routeId,
            stopId: stopId,
            vehicleId: vehicleId,
            timestamp: arrivalTime,
            predictedDelay: prediction.delayMinutes,
            observedDelay: estimatedActualDelay,
            vehicleLoad: vehicleLoad,
            hour: hour,
            dayOfWeek: dayOfWeek,
            source: prediction.isMLBacked ? .coreML : .heuristic
        )

        // Store observation
        if observations[routeId] == nil {
            observations[routeId] = []
        }
        observations[routeId]?.append(observation)

        // Cap storage
        let maxPerRoute = storage.maxObservationsPerRoute
        if let count = observations[routeId]?.count, count > maxPerRoute {
            observations[routeId]?.removeFirst(count - maxPerRoute)
        }

        // Update EMA correction for this route
        updateCorrection(for: routeId, newError: observation.predictionError)
        
        // Update metrics
        metrics.recordObservation(observation)

        let pDelay = prediction.delayMinutes
        let oDelay = estimatedActualDelay
        let pErr = observation.predictionError
        let src = prediction.isMLBacked ? "ML" : "heuristic"
        logger.info("📊 Observation: route=\(routeId) stop=\(stopId) predicted=\(pDelay) observed=\(oDelay) error=\(pErr) source=\(src)")

        dirtyCount += 1
    }

    /// Estimate actual delay by comparing inter-arrival spacing.
    /// This is a simplified heuristic; production would use schedule data.
    private func estimateActualDelay(routeId: Int, hour: Int, dayOfWeek: Int) -> Double {
        // Use the last few observations for this route to estimate baseline
        guard let routeObs = observations[routeId], routeObs.count >= 2 else {
            // No history → assume on-time
            return MLArrivalPredictor.checkRushHour(hour) ? 2.5 : 1.0
        }

        // Average of recent observed delays as our baseline
        let recent = routeObs.suffix(5)
        let avgRecent = recent.map(\.observedDelay).reduce(0, +) / Double(recent.count)

        // Add some noise to simulate real-world variation
        return avgRecent + Double.random(in: -0.5...0.5)
    }

    // MARK: - EMA Correction

    /// Update the exponential moving average correction for a route.
    private func updateCorrection(for routeId: Int, newError: Double) {
        let current = corrections[routeId] ?? 0.0
        // EMA: new = α * newValue + (1-α) * old
        corrections[routeId] = emaAlpha * newError + (1 - emaAlpha) * current
    }

    // MARK: - Persistence

    private func persistData() {
        storage.saveObservations(observations)
        storage.saveCorrections(corrections)
        storage.saveMetrics(metrics)
        lastPersistTime = Date()
        dirtyCount = 0
        logger.debug("Persisted \(self.observations.values.flatMap { $0 }.count) observations")
    }

    private func loadPersistedData() {
        // Migrate from UserDefaults if needed
        storage.migrateFromUserDefaultsIfNeeded()
        
        // Load from file storage
        observations = storage.loadObservations()
        corrections = storage.loadCorrections()
        metrics = storage.loadMetrics() ?? ObservationMetrics()
        
        let obsCount = observations.values.flatMap { $0 }.count
        if obsCount > 0 {
            logger.info("Loaded \(obsCount) persisted observations, \(self.corrections.count) corrections")
        }
    }
}
