import Foundation
import CoreLocation

enum TripStepKind: String, Hashable, Sendable {
    case walk
    case ride
    case transfer
    case arrival
}

nonisolated struct TripStep: Identifiable, Sendable {
    let id: UUID
    let kind: TripStepKind
    let title: String
    let detail: String
    let durationMinutes: Int
    let lineName: String?
    let startStopName: String?
    let endStopName: String?
    let path: [CLLocationCoordinate2D]

    init(
        id: UUID = UUID(),
        kind: TripStepKind,
        title: String,
        detail: String,
        durationMinutes: Int,
        lineName: String? = nil,
        startStopName: String? = nil,
        endStopName: String? = nil,
        path: [CLLocationCoordinate2D] = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.durationMinutes = durationMinutes
        self.lineName = lineName
        self.startStopName = startStopName
        self.endStopName = endStopName
        self.path = path
    }
}
