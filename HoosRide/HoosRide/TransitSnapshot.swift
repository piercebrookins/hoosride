import Foundation

nonisolated struct TransitSnapshot: Sendable {
    let stops: [TransitStop]
    let routes: [BusRoute]
    let vehicles: [BusVehicle]
}
