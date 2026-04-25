import Foundation
import os.log
import CoreLocation

// MARK: - Master Data Models

nonisolated struct MasterRoute: Codable, Identifiable, Sendable {
    let id: Int
    let name: String
    let shortName: String
    let agencyId: Int
    let agencyName: String
    let color: String
    let description: String
    let isActive: Bool
    let stops: [MasterStop]

    func toTranslocRoute() -> TranslocRoute {
        TranslocRoute(
            id: id,
            agencyId: agencyId,
            shortName: shortName,
            longName: name,
            color: color.replacingOccurrences(of: "#", with: ""),
            isActive: isActive,
            stopIds: stops.map { $0.id },
            polylines: nil,
            textColor: nil,
            type: nil,
            url: nil,
            description: nil
        )
    }

    var busRoute: BusRoute {
        // N segments for N stops (including loop-closure: last → first)
        var segmentMinutes: [Double] = []
        for i in 0..<stops.count {
            let from = stops[i].coordinate
            let to = stops[(i + 1) % stops.count].coordinate
            let dist = from.distance(to: to)
            segmentMinutes.append(max(0.1, dist / 400))
        }

        let loopMinutes = segmentMinutes.reduce(0, +) * 1.3

        return BusRoute(
            id: String(id),
            name: shortName,
            stopIDs: stops.map { String($0.id) },
            segmentMinutes: segmentMinutes,
            loopMinutes: loopMinutes
        )
    }
}

nonisolated struct MasterStop: Codable, Identifiable, Sendable {
    let id: Int
    let name: String
    let latitude: Double
    let longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var transitStop: TransitStop {
        TransitStop(id: String(id), name: name, coordinate: coordinate)
    }

    func toTranslocStop() -> TranslocStop {
        TranslocStop(
            id: id,
            name: name,
            position: Position(latitude: latitude, longitude: longitude),
            routeIds: nil
        )
    }
}

// MARK: - JSON Master Data Model

/// Wrapper for the master_routes.json file format.
private struct MasterRoutesFile: Codable {
    let version: Int
    let routes: [MasterRouteJSON]
}

private struct MasterRouteJSON: Codable {
    let id: Int
    let name: String
    let shortName: String
    let agencyId: Int
    let agencyName: String
    let color: String
    let description: String
    let isActive: Bool
    let stops: [MasterStopJSON]
}

private struct MasterStopJSON: Codable {
    let id: Int
    let name: String
    let latitude: Double
    let longitude: Double
}

// MARK: - Master Data Loader

actor MasterDataLoader {
    static let shared = MasterDataLoader()

    private let logger = Logger(subsystem: "app.hoosride", category: "MasterData")

    // Route IDs from newmaster.md
    static let routeIDs = [
        55158,   // Purple Line
        52629,   // Fontaine Research Park Shuttle
        52630,   // Medical Research Courtesy Shuttle
        52631,   // Northridge Medical Park Shuttle
        52632,   // UVA Health Employee Shuttle
        52658,   // UVA Health Employee Shuttle (Emmet/Ivy)
        54861,   // Silver Line
        55142,   // Orange Line
        55123,   // Gold Line
        55124,   // Green Line
    ]

    // UVA Main Agency ID
    static let uvaAgencyId = 136053671
    static let uvaHealthAgencyId = 140363630

    private var cachedRoutes: [MasterRoute]?

    func loadRoutes() async -> [MasterRoute] {
        if let cached = cachedRoutes {
            return cached
        }

        // Try loading from bundled JSON first, fall back to hardcoded data
        if let jsonRoutes = loadRoutesFromJSON() {
            logger.info("Loaded \(jsonRoutes.count) routes from master_routes.json")
            cachedRoutes = jsonRoutes
            return jsonRoutes
        }

        logger.warning("Falling back to hardcoded master data")
        let routes = buildRoutesFromMasterData()
        cachedRoutes = routes
        return routes
    }

    /// Load routes from the bundled master_routes.json file.
    private func loadRoutesFromJSON() -> [MasterRoute]? {
        guard let url = Bundle.main.url(forResource: "master_routes", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }

        do {
            let file = try JSONDecoder().decode(MasterRoutesFile.self, from: data)
            return file.routes.map { json in
                MasterRoute(
                    id: json.id,
                    name: json.name,
                    shortName: json.shortName,
                    agencyId: json.agencyId,
                    agencyName: json.agencyName,
                    color: json.color,
                    description: json.description,
                    isActive: json.isActive,
                    stops: json.stops.map { stop in
                        MasterStop(
                            id: stop.id,
                            name: stop.name,
                            latitude: stop.latitude,
                            longitude: stop.longitude
                        )
                    }
                )
            }
        } catch {
            logger.error("Failed to decode master_routes.json: \(error.localizedDescription)")
            return nil
        }
    }

    func loadStops() async -> [MasterStop] {
        let routes = await loadRoutes()
        var stopsById: [Int: MasterStop] = [:]

        for route in routes {
            for stop in route.stops {
                stopsById[stop.id] = stop
            }
        }

        return Array(stopsById.values)
    }

    func getStop(byId id: Int) async -> MasterStop? {
        let stops = await loadStops()
        return stops.first { $0.id == id }
    }

    func getRoutes(forAgency agencyId: Int) async -> [MasterRoute] {
        let routes = await loadRoutes()
        return routes.filter { $0.agencyId == agencyId }
    }

    // MARK: - Master Data (from newmaster.md)

    private func buildRoutesFromMasterData() -> [MasterRoute] {
        [
            // Purple Line
            MasterRoute(
                id: 55158,
                name: "Purple Line",
                shortName: "Purple",
                agencyId: 136053671,
                agencyName: "University of Virginia",
                color: "#662c90",
                description: "Fontaine Service",
                isActive: true,
                stops: [
                    MasterStop(id: 101112, name: "Ray C. Hunt Dr @ 400 Fontaine Bldg", latitude: 38.02563, longitude: -78.52515),
                    MasterStop(id: 50055, name: "Jefferson Park Ave @ Brandon Ave", latitude: 38.03203, longitude: -78.50330),
                    MasterStop(id: 50058, name: "Lane Rd @ MR-5", latitude: 38.03126, longitude: -78.50080),
                    MasterStop(id: 50059, name: "Lee St @ UVA Medical Center", latitude: 38.03177, longitude: -78.49807),
                    MasterStop(id: 97903, name: "Jefferson Park Ave @ West Complex", latitude: 38.03260, longitude: -78.50043),
                    MasterStop(id: 50056, name: "Jefferson Park Ave @ Cabell Hall", latitude: 38.03210, longitude: -78.50407),
                ]
            ),

            // Silver Line
            MasterRoute(
                id: 54861,
                name: "Silver Line",
                shortName: "Silver",
                agencyId: 136053671,
                agencyName: "University of Virginia",
                color: "#5f6367",
                description: "",
                isActive: true,
                stops: [
                    MasterStop(id: 50081, name: "Massie Rd @ JPJ South Lot", latitude: 38.04585, longitude: -78.50867),
                    MasterStop(id: 50047, name: "Emmet St @ Goodwin Bridge (Southbound)", latitude: 38.04327, longitude: -78.50558),
                    MasterStop(id: 80295, name: "Emmet St @ Emmet / Ivy Garage (Southbound)", latitude: 38.04113, longitude: -78.50635),
                    MasterStop(id: 50121, name: "Emmet St @ Alumni Hall", latitude: 38.03834, longitude: -78.50730),
                    MasterStop(id: 50123, name: "Emmet St @ Contemplative Commons", latitude: 38.03550, longitude: -78.50832),
                    MasterStop(id: 50055, name: "Jefferson Park Ave @ Brandon Ave", latitude: 38.03203, longitude: -78.50330),
                    MasterStop(id: 78164, name: "Jefferson Park Ave @ Pinn Hall", latitude: 38.03233, longitude: -78.50085),
                    MasterStop(id: 92099, name: "University Ave @ Madison Hall", latitude: 38.03660, longitude: -78.50280),
                    MasterStop(id: 80297, name: "University Ave @ Newcomb Rd (Westbound)", latitude: 38.03735, longitude: -78.50470),
                    MasterStop(id: 92088, name: "Ivy Rd @ Emmet / Ivy Garage (EIG)", latitude: 38.04140, longitude: -78.50922),
                ]
            ),

            // Orange Line
            MasterRoute(
                id: 55142,
                name: "Orange Line",
                shortName: "Orange",
                agencyId: 136053671,
                agencyName: "University of Virginia",
                color: "#ff7300",
                description: "Detour Service Pre-6PM",
                isActive: true,
                stops: [
                    MasterStop(id: 78174, name: "Madison Ave @ Preston Ave", latitude: 38.04177, longitude: -78.49317),
                    MasterStop(id: 78175, name: "Preston Ave @ Washington Park", latitude: 38.03960, longitude: -78.49163),
                    MasterStop(id: 78162, name: "Grady Ave @ 10 ½ St", latitude: 38.03880, longitude: -78.49240),
                    MasterStop(id: 78163, name: "Grady Ave @ 14th St", latitude: 38.04014, longitude: -78.49610),
                    MasterStop(id: 78155, name: "14th Street @ Virginia Ave", latitude: 38.03765, longitude: -78.49777),
                    MasterStop(id: 78157, name: "14th Street @ Wertland St (Southbound)", latitude: 38.03456, longitude: -78.49940),
                    MasterStop(id: 97903, name: "Jefferson Park Ave @ West Complex", latitude: 38.03260, longitude: -78.50043),
                    MasterStop(id: 50056, name: "Jefferson Park Ave @ Cabell Hall", latitude: 38.03210, longitude: -78.50407),
                    MasterStop(id: 101098, name: "Stadium Rd @ Carl Smith Way (Drop Only)", latitude: 38.03143, longitude: -78.51047),
                    MasterStop(id: 78170, name: "Jefferson Park Ave @ Shamrock Rd (Southbound)", latitude: 38.02765, longitude: -78.51154),
                    MasterStop(id: 78166, name: "Jefferson Park Ave @ Maury Ave", latitude: 38.02610, longitude: -78.51454),
                    MasterStop(id: 78183, name: "Maury Ave @ Clark Ct", latitude: 38.02705, longitude: -78.51588),
                    MasterStop(id: 78158, name: "Alderman Rd @ Gooch/Dillard (Northbound)", latitude: 38.02902, longitude: -78.51640),
                    MasterStop(id: 78181, name: "Carl Smith Way @ Scott Stadium", latitude: 38.03216, longitude: -78.51287),
                    MasterStop(id: 78178, name: "Stadium Rd @ Stadium Garage", latitude: 38.03005, longitude: -78.51223),
                    MasterStop(id: 80300, name: "Stadium Rd @ Alderman Rd", latitude: 38.02872, longitude: -78.51640),
                    MasterStop(id: 78168, name: "Jefferson Park Ave @ Observatory Ave", latitude: 38.02640, longitude: -78.51330),
                    MasterStop(id: 78169, name: "Jefferson Park Ave @ Shamrock Rd (Northbound)", latitude: 38.02770, longitude: -78.51100),
                    MasterStop(id: 78165, name: "Jefferson Park Ave @ Kent Terrace", latitude: 38.02864, longitude: -78.50965),
                    MasterStop(id: 78171, name: "Jefferson Park Ave @ Valley Rd", latitude: 38.03100, longitude: -78.50806),
                    MasterStop(id: 50055, name: "Jefferson Park Ave @ Brandon Ave", latitude: 38.03203, longitude: -78.50330),
                    MasterStop(id: 78164, name: "Jefferson Park Ave @ Pinn Hall", latitude: 38.03233, longitude: -78.50085),
                    MasterStop(id: 78156, name: "14th Street @ Wertland St (Northbound)", latitude: 38.03460, longitude: -78.49927),
                    MasterStop(id: 78154, name: "14th Street @ John St", latitude: 38.03740, longitude: -78.49780),
                    MasterStop(id: 78173, name: "Madison Ave @ Grady Ave", latitude: 38.04044, longitude: -78.49605),
                ]
            ),

            // Gold Line
            MasterRoute(
                id: 55123,
                name: "Gold Line",
                shortName: "Gold",
                agencyId: 136053671,
                agencyName: "University of Virginia",
                color: "#ffdd00",
                description: "Detour Service - Pre-6PM",
                isActive: true,
                stops: [
                    MasterStop(id: 50054, name: "Hereford Dr @ Runk Dining Hall", latitude: 38.02945, longitude: -78.51952),
                    MasterStop(id: 50052, name: "Hereford Dr @ Johnson House (Northbound)", latitude: 38.03050, longitude: -78.51960),
                    MasterStop(id: 50053, name: "McCormick Rd @ Kellogg House", latitude: 38.03383, longitude: -78.51776),
                    MasterStop(id: 94769, name: "McCormick Rd @ Lile-Maupin House (Eastbound)", latitude: 38.03503, longitude: -78.51610),
                    MasterStop(id: 89745, name: "McCormick Rd @ Chemistry Building", latitude: 38.03417, longitude: -78.51170),
                    MasterStop(id: 79200, name: "Emmet St @ Central Grounds Garage", latitude: 38.03600, longitude: -78.50794),
                    MasterStop(id: 80301, name: "Emmet St @ Snyder Tennis Courts", latitude: 38.03834, longitude: -78.50708),
                    MasterStop(id: 80296, name: "Emmet St @ Emmet / Ivy Garage (Northbound)", latitude: 38.04113, longitude: -78.50613),
                    MasterStop(id: 50048, name: "Emmet St @ Goodwin Bridge (Northbound)", latitude: 38.04323, longitude: -78.50536),
                    MasterStop(id: 93624, name: "Massie Rd @ JPJ (West Entrance)", latitude: 38.04563, longitude: -78.50776),
                    MasterStop(id: 50062, name: "Massie Rd @ Faulkner Apts (Northbound)", latitude: 38.04812, longitude: -78.51206),
                    MasterStop(id: 50077, name: "Massie Rd @ North Grounds Rec (Northbound)", latitude: 38.05065, longitude: -78.51250),
                    MasterStop(id: 50060, name: "Massie Rd @ Copeley Apts", latitude: 38.05190, longitude: -78.50980),
                    MasterStop(id: 50080, name: "Arlington Blvd @ Millmont St", latitude: 38.04937, longitude: -78.50635),
                    MasterStop(id: 50046, name: "Arlington Blvd @ Barracks Road Shopping Center", latitude: 38.04880, longitude: -78.50523),
                    MasterStop(id: 98581, name: "Arlington Blvd @ Jeffersonian Apts", latitude: 38.05080, longitude: -78.50810),
                    MasterStop(id: 50064, name: "Massie Rd @ Law School", latitude: 38.05203, longitude: -78.51017),
                    MasterStop(id: 50076, name: "Massie Rd @ North Grounds Rec (Southbound)", latitude: 38.05074, longitude: -78.51257),
                    MasterStop(id: 98582, name: "Massie Rd @ Faulkner Apts (Southbound)", latitude: 38.04804, longitude: -78.51223),
                    MasterStop(id: 50081, name: "Massie Rd @ JPJ South Lot", latitude: 38.04585, longitude: -78.50867),
                    MasterStop(id: 50047, name: "Emmet St @ Goodwin Bridge (Southbound)", latitude: 38.04327, longitude: -78.50558),
                    MasterStop(id: 80295, name: "Emmet St @ Emmet / Ivy Garage (Southbound)", latitude: 38.04113, longitude: -78.50635),
                    MasterStop(id: 50121, name: "Emmet St @ Alumni Hall", latitude: 38.03834, longitude: -78.50730),
                    MasterStop(id: 50123, name: "Emmet St @ Contemplative Commons", latitude: 38.03550, longitude: -78.50832),
                    MasterStop(id: 89746, name: "McCormick Rd @ McCormick Rd Dorms", latitude: 38.03443, longitude: -78.51180),
                    MasterStop(id: 50044, name: "Alderman Rd @ O-Hill Dining Hall", latitude: 38.03390, longitude: -78.51424),
                    MasterStop(id: 50043, name: "Alderman Rd @ Gooch/Dillard (Southbound)", latitude: 38.02933, longitude: -78.51643),
                    MasterStop(id: 50072, name: "Stadium Rd @ Runk Dining Hall", latitude: 38.02860, longitude: -78.51830),
                ]
            ),

            // Green Line
            MasterRoute(
                id: 55124,
                name: "Green Line",
                shortName: "Green",
                agencyId: 136053671,
                agencyName: "University of Virginia",
                color: "#0c8103",
                description: "Detour Service - Pre-6PM",
                isActive: true,
                stops: [
                    MasterStop(id: 50054, name: "Hereford Dr @ Runk Dining Hall", latitude: 38.02945, longitude: -78.51952),
                    MasterStop(id: 50052, name: "Hereford Dr @ Johnson House (Northbound)", latitude: 38.03050, longitude: -78.51960),
                    MasterStop(id: 50053, name: "McCormick Rd @ Kellogg House", latitude: 38.03383, longitude: -78.51776),
                    MasterStop(id: 94769, name: "McCormick Rd @ Lile-Maupin House (Eastbound)", latitude: 38.03503, longitude: -78.51610),
                    MasterStop(id: 89745, name: "McCormick Rd @ Chemistry Building", latitude: 38.03417, longitude: -78.51170),
                    MasterStop(id: 79200, name: "Emmet St @ Central Grounds Garage", latitude: 38.03600, longitude: -78.50794),
                    MasterStop(id: 80301, name: "Emmet St @ Snyder Tennis Courts", latitude: 38.03834, longitude: -78.50708),
                    MasterStop(id: 80298, name: "University Ave @ Newcomb Rd (Eastbound)", latitude: 38.03750, longitude: -78.50510),
                    MasterStop(id: 78177, name: "Rugby Rd @ Lambeth Ln (Northbound)", latitude: 38.04027, longitude: -78.50133),
                    MasterStop(id: 78160, name: "Grady Ave @ 16th St", latitude: 38.04083, longitude: -78.49820),
                    MasterStop(id: 78173, name: "Madison Ave @ Grady Ave", latitude: 38.04044, longitude: -78.49605),
                    MasterStop(id: 78174, name: "Madison Ave @ Preston Ave", latitude: 38.04177, longitude: -78.49317),
                    MasterStop(id: 78175, name: "Preston Ave @ Washington Park", latitude: 38.03960, longitude: -78.49163),
                    MasterStop(id: 78162, name: "Grady Ave @ 10 ½ St", latitude: 38.03880, longitude: -78.49240),
                    MasterStop(id: 78163, name: "Grady Ave @ 14th St", latitude: 38.04014, longitude: -78.49610),
                    MasterStop(id: 78161, name: "Grady Ave @ Preston Pl", latitude: 38.04110, longitude: -78.49862),
                    MasterStop(id: 78176, name: "Rugby Rd @ Lambeth Ln (Southbound)", latitude: 38.04035, longitude: -78.50137),
                    MasterStop(id: 80297, name: "University Ave @ Newcomb Rd (Westbound)", latitude: 38.03735, longitude: -78.50470),
                    MasterStop(id: 50121, name: "Emmet St @ Alumni Hall", latitude: 38.03834, longitude: -78.50730),
                    MasterStop(id: 50123, name: "Emmet St @ Contemplative Commons", latitude: 38.03550, longitude: -78.50832),
                    MasterStop(id: 89746, name: "McCormick Rd @ McCormick Rd Dorms", latitude: 38.03443, longitude: -78.51180),
                    MasterStop(id: 50044, name: "Alderman Rd @ O-Hill Dining Hall", latitude: 38.03390, longitude: -78.51424),
                    MasterStop(id: 50043, name: "Alderman Rd @ Gooch/Dillard (Southbound)", latitude: 38.02933, longitude: -78.51643),
                    MasterStop(id: 50072, name: "Stadium Rd @ Runk Dining Hall", latitude: 38.02860, longitude: -78.51830),
                ]
            ),

            // Health routes (shorter ones)
            MasterRoute(
                id: 52629,
                name: "Fontaine Research Park Shuttle",
                shortName: "Fontaine",
                agencyId: 140363630,
                agencyName: "University of Virginia Health",
                color: "#DB0000",
                description: "",
                isActive: true,
                stops: [
                    MasterStop(id: 50059, name: "Lee St @ UVA Medical Center", latitude: 38.03177, longitude: -78.49807),
                    MasterStop(id: 98940, name: "Ray C. Hunt Dr @ 515 Fontaine Bldg", latitude: 38.02448, longitude: -78.52523),
                    MasterStop(id: 98941, name: "Ray C. Hunt Dr @ 500 Fontaine Bldg", latitude: 38.02375, longitude: -78.52610),
                    MasterStop(id: 98942, name: "Ray C. Hunt Dr @ 480 Fontaine Bldg.", latitude: 38.02456, longitude: -78.52650),
                    MasterStop(id: 98943, name: "Ray C. Hunt Dr @ 415 Fontaine Bldg", latitude: 38.02530, longitude: -78.52626),
                    MasterStop(id: 78164, name: "Jefferson Park Ave @ Pinn Hall", latitude: 38.03233, longitude: -78.50085),
                    MasterStop(id: 98918, name: "Lee St @ West Complex", latitude: 38.03327, longitude: -78.50080),
                ]
            ),

            MasterRoute(
                id: 52632,
                name: "UVA Health Employee Shuttle",
                shortName: "Health Stadium",
                agencyId: 140363630,
                agencyName: "University of Virginia Health",
                color: "#FBA35B",
                description: "Service to Stadium",
                isActive: true,
                stops: [
                    MasterStop(id: 50059, name: "Lee St @ UVA Medical Center", latitude: 38.03177, longitude: -78.49807),
                    MasterStop(id: 78178, name: "Stadium Rd @ Stadium Garage", latitude: 38.03005, longitude: -78.51223),
                    MasterStop(id: 98939, name: "George Welsh Way @ Scott Stadium West Shelf", latitude: 38.02933, longitude: -78.51400),
                ]
            ),
        ]
    }
}

// MARK: - Distance Extension

nonisolated extension CLLocationCoordinate2D {
    nonisolated func distance(to other: CLLocationCoordinate2D) -> Double {
        let from = CLLocation(latitude: latitude, longitude: longitude)
        let to = CLLocation(latitude: other.latitude, longitude: other.longitude)
        return from.distance(from: to)
    }
}
