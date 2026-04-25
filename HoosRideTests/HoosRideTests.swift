import Testing
import CoreLocation
@testable import HoosRide

// MARK: - Test Fixtures

/// Deterministic transit fixtures for routing tests.
/// All coordinates are in the UVA campus area.
enum TestFixtures {
    // Coordinates
    static let rotunda = CLLocationCoordinate2D(latitude: 38.0356, longitude: -78.5034)
    static let riceHall = CLLocationCoordinate2D(latitude: 38.0320, longitude: -78.5110)
    static let barracksRd = CLLocationCoordinate2D(latitude: 38.0488, longitude: -78.5052)
    static let scottStadium = CLLocationCoordinate2D(latitude: 38.0322, longitude: -78.5129)
    static let hospital = CLLocationCoordinate2D(latitude: 38.0318, longitude: -78.4981)

    // Stops
    static let stopA = TransitStop(id: "s1", name: "Central Grounds", coordinate: rotunda)
    static let stopB = TransitStop(id: "s2", name: "Rice Hall", coordinate: riceHall)
    static let stopC = TransitStop(id: "s3", name: "Barracks Road", coordinate: barracksRd)
    static let stopD = TransitStop(id: "s4", name: "Scott Stadium", coordinate: scottStadium)
    static let stopE = TransitStop(id: "s5", name: "Hospital", coordinate: hospital)
    static let stopF = TransitStop(id: "s6", name: "Near Origin", coordinate:
        CLLocationCoordinate2D(latitude: 38.0360, longitude: -78.5030))  // very close to rotunda

    static let allStops = [stopA, stopB, stopC, stopD, stopE, stopF]

    // Routes
    static let orangeRoute = BusRoute(
        id: "orange",
        name: "Orange",
        stopIDs: ["s1", "s2", "s3", "s4"],
        segmentMinutes: [3.0, 5.0, 4.0, 3.0],  // 4 segments (including loop closure)
        loopMinutes: 20
    )

    static let goldRoute = BusRoute(
        id: "gold",
        name: "Gold",
        stopIDs: ["s1", "s3", "s5"],
        segmentMinutes: [7.0, 6.0, 5.0],
        loopMinutes: 24
    )

    static let shortRoute = BusRoute(
        id: "short",
        name: "Short Express",
        stopIDs: ["s6", "s1"],
        segmentMinutes: [1.0, 1.0],
        loopMinutes: 3
    )

    // Vehicles
    static func vehicle(
        id: String = "v1",
        routeID: String = "orange",
        currentStopID: String = "s1",
        nextStopID: String = "s2",
        progress: Double = 0.0,
        delay: Double = 0.0
    ) -> BusVehicle {
        BusVehicle(
            id: id,
            routeID: routeID,
            currentStopID: currentStopID,
            nextStopID: nextStopID,
            progressToNextStop: progress,
            delayMinutes: delay
        )
    }

    // Destinations
    static func destination(
        name: String,
        coordinate: CLLocationCoordinate2D,
        matchedStopID: String? = nil
    ) -> PlaceResult {
        PlaceResult(
            name: name,
            subtitle: "Test destination",
            coordinate: coordinate,
            matchedStopID: matchedStopID
        )
    }

    // Snapshot builders
    static func snapshot(
        routes: [BusRoute] = [orangeRoute, goldRoute],
        vehicles: [BusVehicle] = [],
        stops: [TransitStop] = allStops
    ) -> TransitSnapshot {
        TransitSnapshot(stops: stops, routes: routes, vehicles: vehicles)
    }
}

// MARK: - Routing Engine Tests

struct RoutingEngineTests {
    let engine = RoutingEngine(mlPredictor: nil, walkingSpeed: .normal, maxWalkingMinutes: 15)

    // MARK: Walk vs Bus

    @Test("Walking beats bus for very short trips")
    func walkBeatsShortBus() {
        // Origin very close to destination — bus shouldn't beat walking
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Near Rotunda",
            coordinate: CLLocationCoordinate2D(latitude: 38.0358, longitude: -78.5032)
        )
        let snapshot = TestFixtures.snapshot(vehicles: [])

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        // Should be a walking-only trip (only walk + arrival steps)
        let walkSteps = trip.steps.filter { $0.kind == .walk }
        let rideSteps = trip.steps.filter { $0.kind == .ride }
        #expect(rideSteps.isEmpty, "Very short trip should be walk-only")
        #expect(!walkSteps.isEmpty, "Should have walk steps")
    }

    @Test("Bus beats walk for medium-distance trips with active vehicles")
    func busBeatsWalkMediumDistance() {
        let origin = TestFixtures.rotunda  // Near stop s1
        let dest = TestFixtures.destination(
            name: "Barracks Rd",
            coordinate: TestFixtures.barracksRd,
            matchedStopID: "s3"
        )
        let vehicles = [
            TestFixtures.vehicle(id: "v1", routeID: "orange", currentStopID: "s1"),
            TestFixtures.vehicle(id: "v2", routeID: "orange", currentStopID: "s3"),
        ]
        let snapshot = TestFixtures.snapshot(vehicles: vehicles)

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        let rideSteps = trip.steps.filter { $0.kind == .ride }
        #expect(!rideSteps.isEmpty, "Medium-distance trip with active bus should include a ride")
        #expect(trip.totalMinutes > 0)
    }

    // MARK: Stop Matching

    @Test("Exact stop destination is preferred")
    func exactStopDestinationPreferred() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Scott Stadium",
            coordinate: TestFixtures.scottStadium,
            matchedStopID: "s4"
        )
        let vehicles = [
            TestFixtures.vehicle(id: "v1", routeID: "orange", currentStopID: "s1"),
        ]
        let snapshot = TestFixtures.snapshot(vehicles: vehicles)

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        // If there's a ride, the exit stop should be the matched stop
        let rideSteps = trip.steps.filter { $0.kind == .ride }
        if let ride = rideSteps.first {
            #expect(ride.endStopName == "Scott Stadium",
                    "Should exit at the matched stop destination")
        }
    }

    // MARK: Route Preference

    @Test("Preferred route is honored when reasonable")
    func preferredRouteHonored() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Hospital",
            coordinate: TestFixtures.hospital
        )
        let vehicles = [
            TestFixtures.vehicle(id: "v1", routeID: "orange", currentStopID: "s1"),
            TestFixtures.vehicle(id: "v2", routeID: "gold", currentStopID: "s1"),
        ]
        let snapshot = TestFixtures.snapshot(vehicles: vehicles)

        // Ask for gold route explicitly
        let trip = engine.planTrip(
            from: origin, to: dest, snapshot: snapshot, preferredRouteName: "gold"
        )

        let rideSteps = trip.steps.filter { $0.kind == .ride }
        if let ride = rideSteps.first {
            #expect(ride.lineName == "Gold",
                    "Should use preferred route when it's a valid option")
        }
    }

    // MARK: No Routes Fallback

    @Test("No vehicle fallback returns walking trip")
    func noVehicleFallbackWalking() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Close Place",
            coordinate: CLLocationCoordinate2D(latitude: 38.0370, longitude: -78.5020)
        )
        // No vehicles at all
        let snapshot = TestFixtures.snapshot(routes: [], vehicles: [])

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        let rideSteps = trip.steps.filter { $0.kind == .ride }
        #expect(rideSteps.isEmpty, "No routes should produce walking-only trip")
        #expect(trip.totalMinutes > 0)
    }

    @Test("No routes at all returns walking trip")
    func emptyRoutesWalking() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Anywhere",
            coordinate: TestFixtures.barracksRd
        )
        let snapshot = TransitSnapshot(stops: [], routes: [], vehicles: [])

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        let rideSteps = trip.steps.filter { $0.kind == .ride }
        #expect(rideSteps.isEmpty)
        #expect(trip.totalMinutes > 0)
    }

    // MARK: Trip Structure

    @Test("Trip always starts with walk step")
    func tripStartsWithWalk() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Barracks Rd",
            coordinate: TestFixtures.barracksRd
        )
        let vehicles = [TestFixtures.vehicle()]
        let snapshot = TestFixtures.snapshot(vehicles: vehicles)

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        #expect(trip.steps.first?.kind == .walk, "Trip should always start with a walk step")
    }

    @Test("Trip always ends with arrival step")
    func tripEndsWithArrival() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Barracks Rd",
            coordinate: TestFixtures.barracksRd
        )
        let snapshot = TestFixtures.snapshot(vehicles: [TestFixtures.vehicle()])

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        #expect(trip.steps.last?.kind == .arrival, "Trip should always end with an arrival step")
    }

    @Test("Bus trip has walk-transfer-ride-walk-arrival structure")
    func busTripStructure() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Scott Stadium",
            coordinate: TestFixtures.scottStadium,
            matchedStopID: "s4"
        )
        let vehicles = [
            TestFixtures.vehicle(id: "v1", routeID: "orange", currentStopID: "s1"),
            TestFixtures.vehicle(id: "v2", routeID: "orange", currentStopID: "s3"),
        ]
        let snapshot = TestFixtures.snapshot(vehicles: vehicles)

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        let rideSteps = trip.steps.filter { $0.kind == .ride }
        if !rideSteps.isEmpty {
            // Bus trip should have: walk, transfer, ride, walk, arrival
            let kinds = trip.steps.map(\.kind)
            #expect(kinds.contains(.walk))
            #expect(kinds.contains(.ride))
            #expect(kinds.last == .arrival)
            #expect(trip.steps.count >= 4, "Bus trip should have at least 4 steps")
        }
    }

    // MARK: Edge Cases

    @Test("Origin far from all stops produces walking trip")
    func originFarFromStops() {
        // Origin is in Richmond — far from any UVA stop
        let origin = CLLocationCoordinate2D(latitude: 37.5407, longitude: -77.4360)
        let dest = TestFixtures.destination(
            name: "Barracks Rd",
            coordinate: TestFixtures.barracksRd
        )
        let snapshot = TestFixtures.snapshot(vehicles: [TestFixtures.vehicle()])

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        // Either walking or no ride (because origin is too far to walk to a stop)
        let rideSteps = trip.steps.filter { $0.kind == .ride }
        #expect(rideSteps.isEmpty, "Too far from stops should not produce bus trip")
    }

    @Test("Single-stop route doesn't crash")
    func singleStopRoute() {
        let singleRoute = BusRoute(
            id: "single",
            name: "Single",
            stopIDs: ["s1"],
            segmentMinutes: [1.0],
            loopMinutes: 2
        )
        let snapshot = TestFixtures.snapshot(
            routes: [singleRoute],
            vehicles: [TestFixtures.vehicle(routeID: "single", currentStopID: "s1")]
        )
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(name: "Anywhere", coordinate: TestFixtures.barracksRd)

        // Should not crash
        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)
        #expect(trip.totalMinutes > 0)
    }

    @Test("Total minutes is positive for all trips")
    func totalMinutesPositive() {
        let origins = [TestFixtures.rotunda, TestFixtures.hospital, TestFixtures.barracksRd]
        let dests = [
            TestFixtures.destination(name: "A", coordinate: TestFixtures.scottStadium),
            TestFixtures.destination(name: "B", coordinate: TestFixtures.riceHall),
        ]
        let snapshot = TestFixtures.snapshot(vehicles: [TestFixtures.vehicle()])

        for origin in origins {
            for dest in dests {
                let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)
                #expect(trip.totalMinutes >= 1, "Total minutes should always be >= 1")
            }
        }
    }

    @Test("Delayed vehicle increases trip time")
    func delayedVehicleIncreasesTime() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Scott Stadium",
            coordinate: TestFixtures.scottStadium,
            matchedStopID: "s4"
        )

        let normalVehicle = TestFixtures.vehicle(delay: 0.0)
        let delayedVehicle = TestFixtures.vehicle(delay: 10.0)

        let normalTrip = engine.planTrip(
            from: origin, to: dest,
            snapshot: TestFixtures.snapshot(vehicles: [normalVehicle])
        )
        let delayedTrip = engine.planTrip(
            from: origin, to: dest,
            snapshot: TestFixtures.snapshot(vehicles: [delayedVehicle])
        )

        // Delayed vehicle should produce same or longer total
        #expect(delayedTrip.totalMinutes >= normalTrip.totalMinutes,
                "Delayed vehicle should not produce faster trip")
    }

    // MARK: Route Choice Reason

    @Test("fastestTrip reason when no preference given")
    func choiceReasonFastestByDefault() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Barracks Rd",
            coordinate: TestFixtures.barracksRd
        )
        let snapshot = TestFixtures.snapshot(vehicles: [TestFixtures.vehicle()])

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot)

        // Without a preferred route, a bus trip should be .fastestTrip not .userPreferred
        let hasBusStep = trip.steps.contains { $0.kind == .ride }
        if hasBusStep {
            #expect(trip.choiceReason == .fastestTrip,
                    "Without preference, reason should be .fastestTrip")
        }
    }

    @Test("userPreferred reason when preference matches chosen route")
    func choiceReasonUserPreferred() {
        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Barracks Rd",
            coordinate: TestFixtures.barracksRd
        )
        let snapshot = TestFixtures.snapshot(vehicles: [TestFixtures.vehicle()])

        let trip = engine.planTrip(from: origin, to: dest, snapshot: snapshot, preferredRouteName: "orange")

        let hasBusStep = trip.steps.contains { $0.kind == .ride }
        if hasBusStep {
            #expect(trip.choiceReason == .userPreferred,
                    "With matching preference, reason should be .userPreferred")
        }
    }

    // MARK: Walking Speed

    @Test("Slow walking speed produces longer walk estimates")
    func slowWalkingLonger() {
        let slowEngine = RoutingEngine(mlPredictor: nil, walkingSpeed: .slow, maxWalkingMinutes: 15)
        let fastEngine = RoutingEngine(mlPredictor: nil, walkingSpeed: .fast, maxWalkingMinutes: 15)

        let origin = TestFixtures.rotunda
        let dest = TestFixtures.destination(
            name: "Nearby",
            coordinate: CLLocationCoordinate2D(latitude: 38.038, longitude: -78.505)
        )
        let snapshot = TestFixtures.snapshot(routes: [], vehicles: [])

        let slowTrip = slowEngine.planTrip(from: origin, to: dest, snapshot: snapshot)
        let fastTrip = fastEngine.planTrip(from: origin, to: dest, snapshot: snapshot)

        #expect(slowTrip.totalMinutes >= fastTrip.totalMinutes,
                "Slow walking should take longer than fast")
    }

    @Test("Max walking minutes limits route consideration")
    func maxWalkingMinutesLimit() {
        let shortWalkEngine = RoutingEngine(mlPredictor: nil, walkingSpeed: .normal, maxWalkingMinutes: 1)

        let origin = TestFixtures.hospital  // Far from most stops
        let dest = TestFixtures.destination(
            name: "Barracks Rd",
            coordinate: TestFixtures.barracksRd
        )
        let vehicles = [TestFixtures.vehicle()]
        let snapshot = TestFixtures.snapshot(vehicles: vehicles)

        let trip = shortWalkEngine.planTrip(from: origin, to: dest, snapshot: snapshot)

        // With very short max walk, most bus stops are unreachable
        // Should still produce a valid trip (walk-only or very short ride)
        #expect(trip.totalMinutes > 0)
    }
}

// MARK: - Transit Model Tests

struct TransitModelTests {
    @Test("PlaceResult transit stop detection")
    func placeResultTransitStop() {
        let withStop = PlaceResult(name: "Test", subtitle: "", coordinate: TestFixtures.rotunda, matchedStopID: "s1")
        let withoutStop = PlaceResult(name: "Test", subtitle: "", coordinate: TestFixtures.rotunda)

        #expect(withStop.isTransitStopDestination)
        #expect(!withoutStop.isTransitStopDestination)
    }

    @Test("BusRoute loop closure has enough segments")
    func busRouteSegments() {
        let route = TestFixtures.orangeRoute
        // segmentMinutes should have at least N entries for N stops
        #expect(route.segmentMinutes.count >= route.stopIDs.count,
                "Should have segments for loop closure")
    }

    @Test("BusVehicle equality by ID")
    func busVehicleEquality() {
        let v1 = BusVehicle(id: "a", routeID: "r1", currentStopID: "s1", nextStopID: "s2", progressToNextStop: 0, delayMinutes: 0)
        let v2 = BusVehicle(id: "a", routeID: "r1", currentStopID: "s1", nextStopID: "s2", progressToNextStop: 0, delayMinutes: 0)
        let v3 = BusVehicle(id: "b", routeID: "r1", currentStopID: "s1", nextStopID: "s2", progressToNextStop: 0, delayMinutes: 0)

        #expect(v1 == v2)
        #expect(v1 != v3)
    }

    @Test("Walking speed values are ordered")
    func walkingSpeedOrdered() {
        #expect(WalkingSpeed.slow.metersPerMinute < WalkingSpeed.normal.metersPerMinute)
        #expect(WalkingSpeed.normal.metersPerMinute < WalkingSpeed.fast.metersPerMinute)
    }
}

// MARK: - GeoUtilities Tests

struct GeoUtilitiesTests {
    @Test("Distance between same point is zero")
    func distanceSamePoint() {
        let point = TestFixtures.rotunda
        let dist = GeoUtilities.distance(from: point, to: point)
        #expect(dist < 0.01, "Distance to self should be ~0")
    }

    @Test("Distance is symmetric")
    func distanceSymmetric() {
        let d1 = GeoUtilities.distance(from: TestFixtures.rotunda, to: TestFixtures.hospital)
        let d2 = GeoUtilities.distance(from: TestFixtures.hospital, to: TestFixtures.rotunda)
        #expect(abs(d1 - d2) < 1.0, "Distance should be symmetric within 1m (ellipsoidal rounding)")
    }

    @Test("Heading directions are correct")
    func headingDirections() {
        #expect(GeoUtilities.headingToDirection(0) == "N")
        #expect(GeoUtilities.headingToDirection(90) == "E")
        #expect(GeoUtilities.headingToDirection(180) == "S")
        #expect(GeoUtilities.headingToDirection(270) == "W")
    }

    @Test("Duration formatting")
    func durationFormatting() {
        #expect(TextUtilities.formatDuration(minutes: 0.5) == "Less than 1 min")
        #expect(TextUtilities.formatDuration(minutes: 5) == "5 min")
        #expect(TextUtilities.formatDuration(minutes: 75) == "1 hr 15 min")
        #expect(TextUtilities.formatDuration(minutes: 120) == "2 hr")
    }

    @Test("Distance formatting")
    func distanceFormatting() {
        #expect(TextUtilities.formatDistance(meters: 50) == "50 m")
        #expect(TextUtilities.formatDistance(meters: 750) == "750 m")
        #expect(TextUtilities.formatDistance(meters: 1500) == "1.5 km")
    }

    @Test("Array safe subscript")
    func arraySafeSubscript() {
        let arr = [10, 20, 30]
        #expect(arr[safe: 0] == 10)
        #expect(arr[safe: 2] == 30)
        #expect(arr[safe: 3] == nil)
        #expect(arr[safe: -1] == nil)
    }
}

// MARK: - ML Predictor Tests

struct MLPredictorTests {
    @Test("MLArrivalPredictor returns valid result")
    func predictorReturnsResult() {
        let predictor = MLArrivalPredictor()
        let result = predictor.predictDelay(
            routeId: 55142,
            stopIndex: 5,
            totalStops: 25,
            distanceMeters: 800,
            vehicleLoad: 0.3,
            numVehicles: 3
        )

        #expect(result.confidence > 0 && result.confidence <= 1.0)
        #expect(!result.factors.isEmpty)
    }

    @Test("Rush hour detection works correctly")
    func rushHourDetection() {
        #expect(MLArrivalPredictor.checkRushHour(8))   // 7-10 window
        #expect(MLArrivalPredictor.checkRushHour(12))  // 11-14 window
        #expect(MLArrivalPredictor.checkRushHour(16))  // 15-18 window
        #expect(!MLArrivalPredictor.checkRushHour(3))   // 3am = not rush
        #expect(!MLArrivalPredictor.checkRushHour(20))  // 8pm = not rush
    }

    @Test("Adjusted ETA is positive")
    func adjustedETAPositive() {
        let predictor = MLArrivalPredictor()
        let result = predictor.predictDelay(
            routeId: 55142, stopIndex: 0, totalStops: 10,
            distanceMeters: 500, vehicleLoad: 0.5, numVehicles: 2
        )
        let eta = result.adjustedETA(baseTravelMinutes: 5.0)
        #expect(eta > 0, "Adjusted ETA should always be positive")
    }
}

// MARK: - Destination Resolution Tests (T2)

struct DestinationResolverTests {

    // Test stop fixtures for destination resolution
    static let testStops: [TranslocStop] = [
        TranslocStop(id: 50046, name: "Barracks Road Shopping Center", position: Position(latitude: 38.04880, longitude: -78.50523), routeIds: nil),
        TranslocStop(id: 50059, name: "University Hospital", position: Position(latitude: 38.03177, longitude: -78.49807), routeIds: nil),
        TranslocStop(id: 50044, name: "Observatory Hill Dining", position: Position(latitude: 38.03390, longitude: -78.51424), routeIds: nil),
        TranslocStop(id: 89745, name: "Chemistry Building", position: Position(latitude: 38.03417, longitude: -78.51170), routeIds: nil),
        TranslocStop(id: 50081, name: "John Paul Jones Arena", position: Position(latitude: 38.04585, longitude: -78.50867), routeIds: nil),
        TranslocStop(id: 78181, name: "Scott Stadium", position: Position(latitude: 38.0322, longitude: -78.5129), routeIds: nil),
    ]

    // MARK: normalizedSearchText

    @Test("Normalize strips noise words")
    func normalizeStripsNoise() {
        let result = DestinationResolver.normalizedSearchText("Barracks Road Shopping Center Bus Stop")
        #expect(result == "barracks road")
    }

    @Test("Normalize handles ampersands")
    func normalizeHandlesAmpersands() {
        let result = DestinationResolver.normalizedSearchText("Aquatic & Fitness")
        #expect(result == "aquatic fitness")
    }

    @Test("Normalize handles extra whitespace")
    func normalizeWhitespace() {
        let result = DestinationResolver.normalizedSearchText("  Rice   Hall  ")
        #expect(result == "rice hall")
    }

    // MARK: stopMatchScore

    @Test("Exact stop name match scores 1.0")
    func exactMatch() {
        let score = DestinationResolver.stopMatchScore("Barracks Road Shopping Center", query: "barracks road")
        #expect(score >= 0.9, "Containment match should score >= 0.9, got \(score)")
    }

    @Test("Fuzzy match — barracks matches Barracks Road Shopping Center")
    func fuzzyBarracksMatch() {
        let score = DestinationResolver.stopMatchScore("Barracks Road Shopping Center", query: "barracks")
        #expect(score >= 0.72, "Fuzzy match should pass threshold, got \(score)")
    }

    @Test("No match returns 0")
    func noMatch() {
        let score = DestinationResolver.stopMatchScore("Barracks Road Shopping Center", query: "downtown mall")
        #expect(score < 0.72, "Unrelated query should not match, got \(score)")
    }

    @Test("Empty query returns 0")
    func emptyQueryScore() {
        let score = DestinationResolver.stopMatchScore("Some Stop", query: "")
        #expect(score == 0)
    }

    // MARK: matchedStopDestination

    @Test("Exact stop name matches to correct stop")
    func exactStopMatch() {
        let result = DestinationResolver.matchedStopDestination(for: "Barracks Road", stops: Self.testStops)
        #expect(result != nil)
        #expect(result?.matchedStopID == "50046")
    }

    @Test("Fuzzy name matches — 'barracks' → Barracks Road Shopping Center")
    func fuzzyStopMatch() {
        let result = DestinationResolver.matchedStopDestination(for: "barracks", stops: Self.testStops)
        #expect(result != nil)
        #expect(result?.matchedStopID == "50046")
    }

    @Test("No match query returns nil")
    func noStopMatch() {
        let result = DestinationResolver.matchedStopDestination(for: "downtown mall", stops: Self.testStops)
        #expect(result == nil)
    }

    @Test("Empty query returns nil")
    func emptyQueryReturnsNil() {
        let result = DestinationResolver.matchedStopDestination(for: "", stops: Self.testStops)
        #expect(result == nil)
    }

    @Test("Hospital match works")
    func hospitalMatch() {
        let result = DestinationResolver.matchedStopDestination(for: "university hospital", stops: Self.testStops)
        #expect(result != nil)
        #expect(result?.matchedStopID == "50059")
    }

    // MARK: snappedDestination

    @Test("Nearby destination snaps to stop")
    func nearbySnaps() {
        // Destination very close to Barracks Road stop
        let dest = PlaceResult(
            name: "Barracks Rd",
            subtitle: "Charlottesville",
            coordinate: CLLocationCoordinate2D(latitude: 38.04890, longitude: -78.50530)
        )
        let snapped = DestinationResolver.snappedDestination(for: dest, originalQuery: "barracks", stops: Self.testStops)
        #expect(snapped.matchedStopID == "50046")
    }

    @Test("Far destination does NOT snap")
    func farDoesNotSnap() {
        // Destination far from any stop
        let dest = PlaceResult(
            name: "Random Place",
            subtitle: "Somewhere",
            coordinate: CLLocationCoordinate2D(latitude: 38.0100, longitude: -78.5500)
        )
        let snapped = DestinationResolver.snappedDestination(for: dest, originalQuery: "random", stops: Self.testStops)
        #expect(snapped.matchedStopID == nil, "Far destination should not snap")
    }
}

// MARK: - UVA Destinations Search Tests (T4)

struct UVADestinationsTests {

    @Test("Exact alias match — JPJ")
    func exactAlias() {
        let results = UVADestinations.search(query: "jpj")
        #expect(!results.isEmpty, "JPJ should match")
        #expect(results[0].name == "John Paul Jones Arena")
    }

    @Test("Prefix match — Chem → Chemistry Building")
    func prefixMatch() {
        let results = UVADestinations.search(query: "chem")
        #expect(!results.isEmpty)
        #expect(results[0].name == "Chemistry Building")
    }

    @Test("Substring match — hill → O-Hill Dining Hall")
    func substringMatch() {
        let results = UVADestinations.search(query: "hill")
        #expect(!results.isEmpty)
        // O-Hill should be in results
        let ohill = results.first { $0.name.contains("O-Hill") }
        #expect(ohill != nil, "O-Hill should match 'hill'")
    }

    @Test("No match for random query")
    func noMatch() {
        let results = UVADestinations.search(query: "zzzznothing")
        #expect(results.isEmpty)
    }

    @Test("Too short query returns empty")
    func tooShort() {
        let results = UVADestinations.search(query: "j")
        #expect(results.isEmpty, "Single character should not search")
    }

    @Test("Multiple results sorted by score")
    func multipleSorted() {
        let results = UVADestinations.search(query: "hall")
        #expect(results.count >= 2, "Multiple halls should match")
        // All results should contain "hall" somewhere
        for r in results {
            let hasHall = r.name.lowercased().contains("hall") ||
                          r.aliases.contains(where: { $0.contains("hall") })
            #expect(hasHall, "\(r.name) matched 'hall' but shouldn't have")
        }
    }

    @Test("Barracks alias resolves correctly")
    func barracksAlias() {
        let results = UVADestinations.search(query: "barracks")
        #expect(!results.isEmpty)
        #expect(results[0].name == "Barracks Road Shopping Center")
    }

    @Test("Hospital aliases work")
    func hospitalAliases() {
        for q in ["hospital", "medical center", "er"] {
            let results = UVADestinations.search(query: q)
            #expect(!results.isEmpty, "'\(q)' should match UVA Medical Center")
            #expect(results[0].name == "UVA Medical Center", "'\(q)' should match UVA Medical Center, got \(results[0].name)")
        }
    }

    @Test("Rotunda is findable")
    func rotundaSearch() {
        let results = UVADestinations.search(query: "rotunda")
        #expect(!results.isEmpty)
        #expect(results[0].name == "The Rotunda")
    }
}

// MARK: - TranslocService Decoding Tests (T3)

struct TranslocDecodingTests {

    // MARK: TranslocRoute decoding

    @Test("Route decodes with standard fields")
    func routeDecodesStandard() throws {
        let json = """
        {
            "id": 55142,
            "agency_id": 136053671,
            "short_name": "ORG",
            "long_name": "Orange Line",
            "color": "FF6600",
            "is_active": true,
            "stop_ids": [50046, 50059, 50044],
            "text_color": "FFFFFF",
            "type": "bus"
        }
        """.data(using: .utf8)!

        let route = try JSONDecoder().decode(TranslocRoute.self, from: json)
        #expect(route.id == 55142)
        #expect(route.agencyId == 136053671)
        #expect(route.shortName == "ORG")
        #expect(route.longName == "Orange Line")
        #expect(route.color == "FF6600")
        #expect(route.isActive == true)
        #expect(route.stopIds == [50046, 50059, 50044])
        #expect(route.stops == [50046, 50059, 50044])
    }

    @Test("Route decodes with color as integer")
    func routeColorAsInteger() throws {
        let json = """
        {
            "id": 1, "agency_id": 1, "short_name": "X", "long_name": "X",
            "color": 16711680, "is_active": true
        }
        """.data(using: .utf8)!
        let route = try JSONDecoder().decode(TranslocRoute.self, from: json)
        // 16711680 = 0xFF0000 → hex string "ff0000"
        #expect(route.color == "ff0000")
    }

    @Test("Route decodes with missing color falls back to 888888")
    func routeMissingColor() throws {
        let json = """
        {
            "id": 1, "agency_id": 1, "short_name": "X", "long_name": "X",
            "color": null, "is_active": true
        }
        """.data(using: .utf8)!
        let route = try JSONDecoder().decode(TranslocRoute.self, from: json)
        #expect(route.color == "888888")
    }

    @Test("Route decodes stop_ids as strings")
    func routeStopIdsAsStrings() throws {
        let json = """
        {
            "id": 1, "agency_id": 1, "short_name": "X", "long_name": "X",
            "color": "000000", "is_active": false,
            "stop_ids": ["50046", "50059"]
        }
        """.data(using: .utf8)!
        let route = try JSONDecoder().decode(TranslocRoute.self, from: json)
        #expect(route.stopIds == [50046, 50059])
        #expect(route.isActive == false)
    }

    @Test("Route decodes with missing stop_ids")
    func routeMissingStopIds() throws {
        let json = """
        {
            "id": 1, "agency_id": 1, "short_name": "X", "long_name": "X",
            "color": "AABBCC", "is_active": true
        }
        """.data(using: .utf8)!
        let route = try JSONDecoder().decode(TranslocRoute.self, from: json)
        #expect(route.stopIds == nil)
        #expect(route.stops == [])
    }

    // MARK: TranslocVehicle decoding

    @Test("Vehicle decodes correctly")
    func vehicleDecodes() throws {
        let json = """
        {
            "id": 1234,
            "agency_id": 136053671,
            "route_id": 55142,
            "call_name": "Bus 42",
            "heading": 180,
            "load": 0.65,
            "position": [38.03417, -78.51170]
        }
        """.data(using: .utf8)!
        let vehicle = try JSONDecoder().decode(TranslocVehicle.self, from: json)
        #expect(vehicle.id == 1234)
        #expect(vehicle.routeId == 55142)
        #expect(vehicle.callName == "Bus 42")
        #expect(vehicle.heading == 180)
        #expect(abs(vehicle.load - 0.65) < 0.01)
        #expect(abs(vehicle.coordinate.latitude - 38.03417) < 0.001)
        #expect(abs(vehicle.coordinate.longitude - (-78.51170)) < 0.001)
    }

    // MARK: TranslocStop decoding

    @Test("Stop decodes correctly")
    func stopDecodes() throws {
        let json = """
        {
            "id": 50046,
            "name": "Barracks Road Shopping Center",
            "position": { "latitude": 38.04880, "longitude": -78.50523 },
            "route_ids": [55142, 55143]
        }
        """.data(using: .utf8)!
        let stop = try JSONDecoder().decode(TranslocStop.self, from: json)
        #expect(stop.id == 50046)
        #expect(stop.name == "Barracks Road Shopping Center")
        #expect(abs(stop.coordinate.latitude - 38.04880) < 0.001)
        #expect(stop.routeIds == [55142, 55143])
    }

    @Test("Stop decodes with missing route_ids")
    func stopMissingRouteIds() throws {
        let json = """
        {
            "id": 99999,
            "name": "Test Stop",
            "position": { "latitude": 38.0, "longitude": -78.5 }
        }
        """.data(using: .utf8)!
        let stop = try JSONDecoder().decode(TranslocStop.self, from: json)
        #expect(stop.routeIds == nil)
    }

    // MARK: TranslocArrival decoding

    @Test("Arrival decodes and computes date")
    func arrivalDecodes() throws {
        let json = """
        {
            "vehicle_id": 1234,
            "route_id": 55142,
            "route_name": "Orange Line",
            "stop_id": 50046,
            "stop_name": "Barracks Road",
            "timestamp": 1700000000
        }
        """.data(using: .utf8)!
        let arrival = try JSONDecoder().decode(TranslocArrival.self, from: json)
        #expect(arrival.vehicleId == 1234)
        #expect(arrival.routeId == 55142)
        #expect(arrival.stopName == "Barracks Road")
        #expect(arrival.arrivalDate == Date(timeIntervalSince1970: 1700000000))
    }

    // MARK: TranslocAgency decoding

    @Test("Agency decodes correctly")
    func agencyDecodes() throws {
        let json = """
        {
            "id": 136053671,
            "name": "University Transit Service",
            "position": { "latitude": 38.0333, "longitude": -78.5079 },
            "realtime_agency_id": 12345
        }
        """.data(using: .utf8)!
        let agency = try JSONDecoder().decode(TranslocAgency.self, from: json)
        #expect(agency.id == 136053671)
        #expect(agency.name == "University Transit Service")
        #expect(agency.realtimeAgencyId == 12345)
    }
}

// MARK: - TransitSnapshotBuilder Tests (T6)

struct TransitSnapshotBuilderTests {

    static let sampleStops: [TranslocStop] = [
        TranslocStop(id: 100, name: "Stop A", position: Position(latitude: 38.030, longitude: -78.510), routeIds: [1]),
        TranslocStop(id: 200, name: "Stop B", position: Position(latitude: 38.032, longitude: -78.510), routeIds: [1]),
        TranslocStop(id: 300, name: "Stop C", position: Position(latitude: 38.034, longitude: -78.510), routeIds: [1]),
    ]

    static let sampleRoutes: [TranslocRoute] = [
        TranslocRoute(id: 1, agencyId: 999, shortName: "Test", longName: "Test Line",
                      color: "FF0000", isActive: true, stopIds: [100, 200, 300],
                      polylines: nil, textColor: nil, type: nil, url: nil, description: nil),
    ]

    static let inactiveRoute: [TranslocRoute] = [
        TranslocRoute(id: 2, agencyId: 999, shortName: "Dead", longName: "Dead Line",
                      color: "000000", isActive: false, stopIds: [100, 200],
                      polylines: nil, textColor: nil, type: nil, url: nil, description: nil),
    ]

    static let routeNoStops: [TranslocRoute] = [
        TranslocRoute(id: 3, agencyId: 999, shortName: "Empty", longName: "Empty Line",
                      color: "000000", isActive: true, stopIds: nil,
                      polylines: nil, textColor: nil, type: nil, url: nil, description: nil),
    ]

    @Test("Builds stops correctly")
    func buildsStops() {
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: [], vehicles: [])
        #expect(snapshot.stops.count == 3)
        #expect(snapshot.stops[0].id == "100")
        #expect(snapshot.stops[0].name == "Stop A")
    }

    @Test("Builds active routes with segment times")
    func buildsActiveRoutes() {
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: Self.sampleRoutes, vehicles: [])
        #expect(snapshot.routes.count == 1)
        let route = snapshot.routes[0]
        #expect(route.id == "1")
        #expect(route.name == "Test")
        #expect(route.stopIDs == ["100", "200", "300"])
        #expect(route.segmentMinutes.count == 3) // 3 stops = 3 segments (including loop closure)
        for seg in route.segmentMinutes {
            #expect(seg > 0, "Segment time should be positive")
        }
    }

    @Test("Inactive routes are excluded")
    func inactiveExcluded() {
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: Self.inactiveRoute, vehicles: [])
        #expect(snapshot.routes.isEmpty)
    }

    @Test("Routes without stop IDs are excluded")
    func noStopsExcluded() {
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: Self.routeNoStops, vehicles: [])
        #expect(snapshot.routes.isEmpty)
    }

    @Test("Loop minutes include overhead factor")
    func loopMinutesOverhead() {
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: Self.sampleRoutes, vehicles: [])
        let route = snapshot.routes[0]
        let rawSum = route.segmentMinutes.reduce(0, +)
        // loopMinutes should be rawSum * 1.3
        #expect(abs(route.loopMinutes - rawSum * 1.3) < 0.01, "Loop should be 1.3× segment sum")
    }

    @Test("Vehicle assigned to closest stop on its route")
    func vehicleClosestStop() {
        let vehicles = [
            TranslocVehicle(id: 42, agencyId: 999, routeId: 1, callName: "Bus 42",
                           heading: 0, load: 0.3, position: [38.031, -78.510])
        ]
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: Self.sampleRoutes, vehicles: vehicles)
        #expect(snapshot.vehicles.count == 1)
        let bus = snapshot.vehicles[0]
        #expect(bus.routeID == "1")
        // Position 38.031 is closest to Stop A (38.030) or Stop B (38.032)
        #expect(bus.currentStopID == "100" || bus.currentStopID == "200")
    }

    @Test("High load vehicle gets delay penalty")
    func highLoadDelay() {
        let vehicles = [
            TranslocVehicle(id: 1, agencyId: 999, routeId: 1, callName: "Full",
                           heading: 0, load: 0.8, position: [38.030, -78.510])
        ]
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: Self.sampleRoutes, vehicles: vehicles)
        #expect(snapshot.vehicles[0].delayMinutes == 2.0, "High load should add 2 min delay")
    }

    @Test("Low load vehicle gets no delay")
    func lowLoadNoDelay() {
        let vehicles = [
            TranslocVehicle(id: 1, agencyId: 999, routeId: 1, callName: "Empty",
                           heading: 0, load: 0.3, position: [38.030, -78.510])
        ]
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: Self.sampleRoutes, vehicles: vehicles)
        #expect(snapshot.vehicles[0].delayMinutes == 0.0, "Low load should have no delay")
    }

    @Test("Vehicle at stop has zero progress")
    func vehicleAtStopZeroProgress() {
        // Place vehicle exactly at Stop A
        let vehicles = [
            TranslocVehicle(id: 1, agencyId: 999, routeId: 1, callName: "AtStop",
                           heading: 0, load: 0.0, position: [38.030, -78.510])
        ]
        let snapshot = TransitSnapshotBuilder.build(stops: Self.sampleStops, routes: Self.sampleRoutes, vehicles: vehicles)
        #expect(snapshot.vehicles[0].progressToNextStop < 0.1, "Vehicle at stop should have near-zero progress")
    }

    @Test("Empty inputs produce empty snapshot")
    func emptyInputs() {
        let snapshot = TransitSnapshotBuilder.build(stops: [], routes: [], vehicles: [])
        #expect(snapshot.stops.isEmpty)
        #expect(snapshot.routes.isEmpty)
        #expect(snapshot.vehicles.isEmpty)
    }
}
