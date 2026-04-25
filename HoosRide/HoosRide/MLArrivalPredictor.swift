import Foundation
import CoreML
import CoreLocation
import os.log

// MARK: - Prediction Result

/// Result from the ML arrival predictor.
nonisolated struct MLPredictionResult: Sendable {
    let delayMinutes: Double
    let confidence: Double  // 0.0–1.0
    let isMLBacked: Bool    // true if CoreML model was used, false if heuristic fallback
    let factors: [String]   // Human-readable explanation of delay factors

    /// Adjusted ETA in minutes from now (base travel time + predicted delay).
    func adjustedETA(baseTravelMinutes: Double) -> Double {
        max(1, baseTravelMinutes + delayMinutes)
    }
}

// MARK: - Correction Cache (thread-safe)

/// Stores per-route correction offsets learned from real observations.
/// Thread-safe via NSLock for use from any isolation context.
nonisolated final class CorrectionCache: @unchecked Sendable {
    private let lock = NSLock()
    private var corrections: [Int: Double] = [:]  // routeId → offset minutes

    func correction(for routeId: Int) -> Double {
        lock.withLock { corrections[routeId] ?? 0.0 }
    }

    func update(routeId: Int, correction: Double) {
        lock.withLock { corrections[routeId] = correction }
    }

    func updateAll(_ newCorrections: [Int: Double]) {
        lock.withLock { corrections = newCorrections }
    }

    var all: [Int: Double] {
        lock.withLock { corrections }
    }
}

// MARK: - ML Arrival Predictor

/// CoreML-backed bus arrival delay predictor.
///
/// Uses a Gradient Boosted Tree model trained on synthetic UVA transit data,
/// plus adaptive per-route corrections learned from real observations.
///
/// Thread-safe and usable from any isolation domain (RoutingEngine, ViewModels, etc.).
nonisolated final class MLArrivalPredictor: @unchecked Sendable {

    // MARK: - Properties

    private let model: MLModel?
    private let corrections: CorrectionCache
    private let logger = Logger(subsystem: "app.hoosride", category: "MLPredictor")

    /// Feature names must match the CoreML model's input spec exactly.
    private static let featureNames = [
        "hour", "minute", "day_of_week", "route_id", "stop_index",
        "total_stops", "distance_meters", "vehicle_load", "num_vehicles",
        "is_rush_hour", "is_weekend",
    ]

    // MARK: - Init

    /// Creates the predictor, loading the CoreML model from the app bundle.
    /// Gracefully falls back to heuristics if the model isn't available.
    init(corrections: CorrectionCache = CorrectionCache()) {
        self.corrections = corrections
        self.model = Self.loadModel()
    }

    /// Whether the CoreML model loaded successfully.
    var isModelAvailable: Bool { model != nil }

    // MARK: - Prediction API

    /// Predict delay for a specific vehicle → stop combination.
    ///
    /// - Parameters:
    ///   - routeId: TransLoc route ID
    ///   - stopIndex: 0-based index of the target stop in the route
    ///   - totalStops: Total number of stops on the route
    ///   - distanceMeters: Distance from vehicle to target stop
    ///   - vehicleLoad: Passenger load (0.0–1.0)
    ///   - numVehicles: Active vehicles on this route
    /// - Returns: Prediction result with delay, confidence, and explanatory factors.
    func predictDelay(
        routeId: Int,
        stopIndex: Int,
        totalStops: Int,
        distanceMeters: Double,
        vehicleLoad: Double,
        numVehicles: Int
    ) -> MLPredictionResult {
        let now = Date()
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        let minute = calendar.component(.minute, from: now)
        let weekday = calendar.component(.weekday, from: now)
        // Convert Sunday=1..Saturday=7 → Monday=0..Sunday=6
        let dayOfWeek = (weekday + 5) % 7
        let isRushHour = Self.checkRushHour(hour)
        let isWeekend = dayOfWeek >= 5

        // Try ML prediction first
        if let mlDelay = coreMLPredict(
            hour: hour, minute: minute, dayOfWeek: dayOfWeek,
            routeId: routeId, stopIndex: stopIndex, totalStops: totalStops,
            distanceMeters: distanceMeters, vehicleLoad: vehicleLoad,
            numVehicles: numVehicles, isRushHour: isRushHour, isWeekend: isWeekend
        ) {
            // Apply per-route correction from real observations
            let correction = corrections.correction(for: routeId)
            let adjustedDelay = mlDelay + correction
            let confidence = computeConfidence(
                distanceMeters: distanceMeters, numVehicles: numVehicles,
                hasCorrection: correction != 0, isRushHour: isRushHour
            )
            let factors = explainPrediction(
                mlDelay: mlDelay, correction: correction,
                isRushHour: isRushHour, vehicleLoad: vehicleLoad,
                numVehicles: numVehicles
            )

            return MLPredictionResult(
                delayMinutes: adjustedDelay,
                confidence: confidence,
                isMLBacked: true,
                factors: factors
            )
        }

        // Heuristic fallback
        let heuristicDelay = heuristicPredict(
            isRushHour: isRushHour, isWeekend: isWeekend,
            vehicleLoad: vehicleLoad, numVehicles: numVehicles,
            stopIndex: stopIndex, totalStops: totalStops
        )
        return MLPredictionResult(
            delayMinutes: heuristicDelay,
            confidence: 0.3,
            isMLBacked: false,
            factors: ["Using heuristic (model unavailable)"]
        )
    }

    /// Convenience: predict wait time at a stop for a specific route.
    func predictWaitMinutes(
        routeId: Int,
        stopIndex: Int,
        totalStops: Int,
        baseTravelMinutes: Double,
        vehicleLoad: Double,
        numVehicles: Int,
        distanceMeters: Double
    ) -> Double {
        let result = predictDelay(
            routeId: routeId, stopIndex: stopIndex, totalStops: totalStops,
            distanceMeters: distanceMeters, vehicleLoad: vehicleLoad,
            numVehicles: numVehicles
        )
        return result.adjustedETA(baseTravelMinutes: baseTravelMinutes)
    }

    // MARK: - CoreML Prediction

    private func coreMLPredict(
        hour: Int, minute: Int, dayOfWeek: Int,
        routeId: Int, stopIndex: Int, totalStops: Int,
        distanceMeters: Double, vehicleLoad: Double,
        numVehicles: Int, isRushHour: Bool, isWeekend: Bool
    ) -> Double? {
        guard let model else { return nil }

        do {
            let features: [String: Double] = [
                "hour":             Double(hour),
                "minute":           Double(minute),
                "day_of_week":      Double(dayOfWeek),
                "route_id":         Double(routeId),
                "stop_index":       Double(stopIndex),
                "total_stops":      Double(totalStops),
                "distance_meters":  distanceMeters,
                "vehicle_load":     vehicleLoad,
                "num_vehicles":     Double(numVehicles),
                "is_rush_hour":     isRushHour ? 1.0 : 0.0,
                "is_weekend":       isWeekend ? 1.0 : 0.0,
            ]

            let provider = try MLDictionaryFeatureProvider(dictionary: features as [String: NSNumber])
            let prediction = try model.prediction(from: provider)

            guard let delay = prediction.featureValue(for: "delay_minutes")?.doubleValue else {
                logger.warning("Model output missing 'delay_minutes'")
                return nil
            }

            return delay
        } catch {
            logger.error("CoreML prediction failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Heuristic Fallback

    /// Simple rules-based delay estimate when the model isn't available.
    private func heuristicPredict(
        isRushHour: Bool, isWeekend: Bool,
        vehicleLoad: Double, numVehicles: Int,
        stopIndex: Int, totalStops: Int
    ) -> Double {
        var delay = 0.0

        if isRushHour { delay += 3.0 }
        if isWeekend { delay -= 0.5 }

        delay += vehicleLoad * 2.0

        if numVehicles <= 1 { delay += 1.5 }
        else if numVehicles >= 3 { delay -= 0.5 }

        let progress = Double(stopIndex) / max(Double(totalStops - 1), 1)
        delay += progress * 1.5

        return max(-1, min(10, delay))
    }

    // MARK: - Confidence Scoring

    /// Compute calibrated confidence based on prediction conditions.
    ///
    /// Confidence factors:
    /// - Distance: closer vehicles → more predictable (weight: 30%)
    /// - Vehicle count: more vehicles → steadier service (weight: 25%)
    /// - Time stability: rush hour is noisier (weight: 20%)
    /// - Correction data: real observations improve trust (weight: 15%)
    /// - Model type: ML > heuristic (weight: 10%)
    private func computeConfidence(
        distanceMeters: Double, numVehicles: Int, hasCorrection: Bool,
        isRushHour: Bool = false
    ) -> Double {
        // Distance factor (0-1): closer = higher
        let distanceFactor: Double = {
            if distanceMeters < 200 { return 1.0 }
            if distanceMeters < 500 { return 0.85 }
            if distanceMeters < 1000 { return 0.7 }
            if distanceMeters < 2000 { return 0.5 }
            return 0.3
        }()

        // Vehicle count factor (0-1): more = higher
        let vehicleFactor: Double = {
            switch numVehicles {
            case 0: return 0.1
            case 1: return 0.4
            case 2: return 0.7
            case 3: return 0.85
            default: return 0.95
            }
        }()

        // Time stability factor: off-peak is more predictable
        let timeFactor: Double = isRushHour ? 0.6 : 0.85

        // Correction factor: having real-world calibration helps
        let correctionFactor: Double = hasCorrection ? 0.9 : 0.7

        // Weighted combination
        let confidence = (
            distanceFactor * 0.30 +
            vehicleFactor * 0.25 +
            timeFactor * 0.20 +
            correctionFactor * 0.15 +
            0.10  // Base ML model credit
        )

        return min(0.95, max(0.15, confidence))
    }

    // MARK: - Explainability

    /// Generate human-readable explanation of delay prediction.
    /// Clearly labels what is model-driven vs observation-driven.
    private func explainPrediction(
        mlDelay: Double, correction: Double,
        isRushHour: Bool, vehicleLoad: Double, numVehicles: Int
    ) -> [String] {
        var factors: [String] = []

        if isRushHour {
            factors.append("Rush hour (+delay)")
        }
        if vehicleLoad > 0.6 {
            factors.append("Heavy passenger load (+delay)")
        } else if vehicleLoad < 0.2 {
            factors.append("Light passenger load")
        }
        if numVehicles <= 1 {
            factors.append("Low vehicle count (+delay)")
        } else if numVehicles >= 3 {
            factors.append("Good service frequency (-delay)")
        }
        if abs(correction) > 0.5 {
            let direction = correction > 0 ? "slower" : "faster"
            factors.append("Route trending \(direction) (from observations)")
        }
        if abs(correction) > 2.0 {
            factors.append("⚠️ Large correction applied — prediction less certain")
        }

        if factors.isEmpty {
            factors.append("Normal conditions")
        }

        return factors
    }

    // MARK: - Rush Hour Check

    static func checkRushHour(_ hour: Int) -> Bool {
        (7...9).contains(hour) || (11...13).contains(hour) || (16...18).contains(hour)
    }

    // MARK: - Model Loading

    private static func loadModel() -> MLModel? {
        let logger = Logger(subsystem: "app.hoosride", category: "MLPredictor")

        // Try compiled model first (Xcode auto-compiles .mlpackage → .mlmodelc)
        if let url = Bundle.main.url(forResource: "BusArrivalPredictor", withExtension: "mlmodelc") {
            do {
                let config = MLModelConfiguration()
                config.computeUnits = .cpuOnly  // Fast, predictable latency
                let model = try MLModel(contentsOf: url, configuration: config)
                logger.info("✅ Loaded compiled CoreML model")
                return model
            } catch {
                logger.error("Failed to load compiled model: \(error.localizedDescription)")
            }
        }

        // Try raw .mlpackage (compile at runtime)
        if let url = Bundle.main.url(forResource: "BusArrivalPredictor", withExtension: "mlpackage") {
            do {
                let compiled = try MLModel.compileModel(at: url)
                let config = MLModelConfiguration()
                config.computeUnits = .cpuOnly
                let model = try MLModel(contentsOf: compiled, configuration: config)
                logger.info("✅ Compiled and loaded CoreML model at runtime")
                return model
            } catch {
                logger.error("Failed to compile model: \(error.localizedDescription)")
            }
        }

        logger.warning("⚠️ No CoreML model found — using heuristic fallback")
        return nil
    }
}
