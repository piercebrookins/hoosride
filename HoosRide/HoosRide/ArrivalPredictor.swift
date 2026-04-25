import Foundation
import CoreLocation

// MARK: - Arrival Prediction Models

nonisolated struct ArrivalPrediction: Sendable {
    let vehicleId: Int
    let routeId: Int
    let stopId: Int
    let predictedArrival: Date
    let confidence: Double
    let delayMinutes: Double
    let factors: [String]
    let isMLBacked: Bool

    var minutesUntilArrival: Int {
        max(0, Int(predictedArrival.timeIntervalSince(Date()) / 60))
    }
}

nonisolated struct HistoricalPattern: Codable, Sendable {
    let routeId: Int
    let stopId: Int
    let hourOfDay: Int
    let dayOfWeek: Int
    let averageDelay: Double
    let sampleCount: Int
}

// MARK: - Arrival Predictor

/// ML-enhanced arrival predictor.
///
/// Delegates to ``MLArrivalPredictor`` for CoreML-backed delay estimation,
/// then wraps results in ``ArrivalPrediction`` with confidence and factors.
/// Falls back to heuristics if the model isn't available.
actor ArrivalPredictor {
    static let shared = ArrivalPredictor()

    private let mlPredictor: MLArrivalPredictor
    private let corrections: CorrectionCache
    private let collector: ObservationCollector

    init(
        mlPredictor: MLArrivalPredictor? = nil,
        collector: ObservationCollector? = nil
    ) {
        let cache = CorrectionCache()
        self.corrections = cache
        self.mlPredictor = mlPredictor ?? MLArrivalPredictor(corrections: cache)
        self.collector = collector ?? ObservationCollector.shared
    }

    /// Compute distance between coordinates without relying on @MainActor extensions.
    private nonisolated func dist(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// The underlying ML predictor (for passing to RoutingEngine, etc.).
    var predictor: MLArrivalPredictor { mlPredictor }

    /// Whether the CoreML model is loaded.
    var isMLAvailable: Bool { mlPredictor.isModelAvailable }

    // MARK: - Public API

    /// Predict arrivals for all active vehicles at their upcoming stops.
    func predictArrivals(
        vehicles: [TranslocVehicle],
        routes: [TranslocRoute],
        stops: [TranslocStop]
    ) async -> [ArrivalPrediction] {
        let stopsByID = Dictionary(stops.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var predictions: [ArrivalPrediction] = []

        for vehicle in vehicles {
            guard let route = routes.first(where: { $0.id == vehicle.routeId }),
                  let stopIds = route.stopIds else { continue }

            let numVehicles = vehicles.filter { $0.routeId == vehicle.routeId }.count

            // Predict for upcoming stops on this route
            for (index, stopId) in stopIds.enumerated() {
                guard let stop = stopsByID[stopId] else { continue }

                let distance = dist(vehicle.coordinate, stop.coordinate)

                let mlResult = mlPredictor.predictDelay(
                    routeId: route.id,
                    stopIndex: index,
                    totalStops: stopIds.count,
                    distanceMeters: distance,
                    vehicleLoad: vehicle.load,
                    numVehicles: numVehicles
                )

                // Base travel time from distance (bus ≈ 400m/min)
                let baseTravelMin = max(1, distance / 400)
                let etaMinutes = mlResult.adjustedETA(baseTravelMinutes: baseTravelMin)
                let arrivalDate = Date().addingTimeInterval(etaMinutes * 60)

                predictions.append(ArrivalPrediction(
                    vehicleId: vehicle.id,
                    routeId: route.id,
                    stopId: stopId,
                    predictedArrival: arrivalDate,
                    confidence: mlResult.confidence,
                    delayMinutes: mlResult.delayMinutes,
                    factors: mlResult.factors,
                    isMLBacked: mlResult.isMLBacked
                ))
            }
        }

        return predictions.sorted { $0.predictedArrival < $1.predictedArrival }
    }

    /// Predict arrival for a specific route+stop combo.
    func predictArrivalForTrip(
        routeId: Int,
        stopId: Int,
        stopIndex: Int,
        totalStops: Int,
        vehicles: [TranslocVehicle],
        stops: [TranslocStop]
    ) async -> ArrivalPrediction? {
        // Find the closest vehicle on this route
        guard let stop = stops.first(where: { $0.id == stopId }) else { return nil }

        let routeVehicles = vehicles.filter { $0.routeId == routeId }
        guard let closest = routeVehicles.min(by: {
            dist($0.coordinate, stop.coordinate) <
            dist($1.coordinate, stop.coordinate)
        }) else { return nil }

        let distance = dist(closest.coordinate, stop.coordinate)

        let mlResult = mlPredictor.predictDelay(
            routeId: routeId,
            stopIndex: stopIndex,
            totalStops: totalStops,
            distanceMeters: distance,
            vehicleLoad: closest.load,
            numVehicles: routeVehicles.count
        )

        let baseTravelMin = max(1, distance / 400)
        let etaMinutes = mlResult.adjustedETA(baseTravelMinutes: baseTravelMin)

        return ArrivalPrediction(
            vehicleId: closest.id,
            routeId: routeId,
            stopId: stopId,
            predictedArrival: Date().addingTimeInterval(etaMinutes * 60),
            confidence: mlResult.confidence,
            delayMinutes: mlResult.delayMinutes,
            factors: mlResult.factors,
            isMLBacked: mlResult.isMLBacked
        )
    }

    // MARK: - Observation Recording

    /// Feed latest vehicle data for observation collection.
    func recordVehiclePositions(
        _ vehicles: [TranslocVehicle],
        stops: [TranslocStop]
    ) async {
        await collector.trackVehicles(vehicles, stops: stops, mlPredictor: mlPredictor)

        // Sync corrections back to the cache
        let newCorrections = await collector.allCorrections()
        self.corrections.updateAll(newCorrections)
    }

    /// Diagnostics: how many observations have been collected.
    func diagnostics() async -> (totalObs: Int, routeStats: [(routeId: Int, count: Int, avgError: Double, correction: Double)]) {
        let total = await collector.totalObservations()
        let stats = await collector.routeStats()
        return (total, stats)
    }
}

// MARK: - Vehicle Observation (legacy compat)

struct VehicleObservation: Codable, Sendable {
    let vehicleId: Int
    let routeId: Int
    let stopId: Int
    let timestamp: Date
    let position: CLLocationCoordinate2D
    let heading: Int
    let load: Double

    enum CodingKeys: String, CodingKey {
        case vehicleId, routeId, stopId, timestamp, latitude, longitude, heading, load
    }

    init(vehicleId: Int, routeId: Int, stopId: Int, timestamp: Date,
         position: CLLocationCoordinate2D, heading: Int, load: Double) {
        self.vehicleId = vehicleId; self.routeId = routeId; self.stopId = stopId
        self.timestamp = timestamp; self.position = position
        self.heading = heading; self.load = load
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vehicleId = try c.decode(Int.self, forKey: .vehicleId)
        routeId = try c.decode(Int.self, forKey: .routeId)
        stopId = try c.decode(Int.self, forKey: .stopId)
        timestamp = try c.decode(Date.self, forKey: .timestamp)
        let lat = try c.decode(Double.self, forKey: .latitude)
        let lon = try c.decode(Double.self, forKey: .longitude)
        position = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        heading = try c.decode(Int.self, forKey: .heading)
        load = try c.decode(Double.self, forKey: .load)
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vehicleId, forKey: .vehicleId)
        try c.encode(routeId, forKey: .routeId)
        try c.encode(stopId, forKey: .stopId)
        try c.encode(timestamp, forKey: .timestamp)
        try c.encode(position.latitude, forKey: .latitude)
        try c.encode(position.longitude, forKey: .longitude)
        try c.encode(heading, forKey: .heading)
        try c.encode(load, forKey: .load)
    }
}
