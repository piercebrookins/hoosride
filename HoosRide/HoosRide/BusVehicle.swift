import Foundation

nonisolated struct BusVehicle: Identifiable, Hashable, Sendable {
    let id: String
    let routeID: String
    let currentStopID: String
    let nextStopID: String
    let progressToNextStop: Double
    let delayMinutes: Double
}
