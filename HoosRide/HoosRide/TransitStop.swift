import Foundation
import CoreLocation

nonisolated struct TransitStop: Identifiable, Sendable {
    let id: String
    let name: String
    let coordinate: CLLocationCoordinate2D
}
