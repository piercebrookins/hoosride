import SwiftUI
import MapKit
import CoreLocation
import os.log
import TipKit

// MARK: - Map Annotation Types

struct VehicleAnnotation: Identifiable {
    let id: Int
    let coordinate: CLLocationCoordinate2D
    let heading: Int
    let routeName: String
    let callName: String
    let load: Double
    let routeColor: Color
    let routeID: Int
    let nextStopName: String?
}

struct StopAnnotation: Identifiable {
    let id: Int
    let coordinate: CLLocationCoordinate2D
    let name: String
}

struct RouteOverlay: Identifiable {
    let id: String          // unique per polyline segment
    let routeID: Int        // shared across segments of the same route
    let coordinates: [CLLocationCoordinate2D]
    let color: Color
    let routeName: String
}

// MARK: - Bus Arrival Info

struct BusArrivalInfo: Identifiable {
    let id = UUID()
    let vehicleID: Int
    let routeName: String
    let routeColor: Color
    let busNumber: String
    let heading: Int
    let load: Double
    let etaMinutes: Int
    let nextStopName: String
    let directionDescription: String
    let isApproaching: Bool
}

// MARK: - Map View

struct TransitMapView: View {
    @State private var viewModel = MapViewModel()
    @State private var selectedVehicle: VehicleAnnotation?
    @State private var selectedStop: StopAnnotation?
    @State private var mapSelection: MKMapItem?
    @State private var position: MapCameraPosition = .region(.uvaRegion)
    @State private var showRoutes = true
    @State private var showStops = true
    @State private var showClosestVehicle = true
    @State private var showBusList = false
    @State private var showFilterSheet = false
    
    private let locationManager = LocationManager.shared

    // Tips
    private let liveMapTip = LiveMapTip()
    private let mapFilterTip = MapFilterTip()

    var body: some View {
        ZStack(alignment: .bottom) {
            Map(position: $position, selection: $mapSelection) {
                // User location annotation
                UserAnnotation()
                
                // Vehicle annotations (filtered)
                ForEach(viewModel.filteredVehicles) { vehicle in
                    Annotation(vehicle.callName, coordinate: vehicle.coordinate) {
                        VehicleMarker(
                            heading: vehicle.heading,
                            routeColor: vehicle.routeColor,
                            isSelected: selectedVehicle?.id == vehicle.id
                        )
                        .onTapGesture {
                            selectedVehicle = vehicle
                            selectedStop = nil
                        }
                    }
                }

                // Stop annotations
                if showStops {
                    ForEach(viewModel.stopAnnotations) { stop in
                        Annotation(stop.name, coordinate: stop.coordinate) {
                            StopMarker(isSelected: selectedStop?.id == stop.id)
                                .onTapGesture {
                                    selectedStop = stop
                                    selectedVehicle = nil
                                }
                        }
                    }
                }

                // Route polylines (filtered)
                if showRoutes {
                    ForEach(viewModel.filteredRouteOverlays) { overlay in
                        MapPolyline(coordinates: overlay.coordinates)
                            .stroke(overlay.color, lineWidth: 4)
                    }
                }
            }
            .mapStyle(.standard)
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }

            // Controls and info cards
            VStack(spacing: 12) {
                // Top row with filter button and nearest bus
                HStack(spacing: 12) {
                    FilterButton(
                        isActive: viewModel.hasActiveFilters,
                        action: { showFilterSheet = true }
                    )
                    .popoverTip(mapFilterTip, arrowEdge: .top)
                    
                    Spacer()
                    
                    // Closest vehicle indicator at top
                    if showClosestVehicle,
                       let closest = viewModel.closestVehicle,
                       let userLoc = viewModel.userLocation {
                        CompactNearestBusView(vehicle: closest, userLocation: userLoc)
                    }
                }
                .padding(.horizontal)
                
                Spacer()
                Spacer()
                
                // Control buttons
                HStack(spacing: 12) {
                    // Center on user button
                    Button {
                        withAnimation {
                            position = .userLocation(fallback: .region(.uvaRegion))
                        }
                    } label: {
                        Image(systemName: "location.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .background(.thinMaterial, in: Circle())
                    }
                    
                    // Refresh button
                    Button(action: { viewModel.refresh() }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.title2)
                            .frame(width: 44, height: 44)
                            .background(.thinMaterial, in: Circle())
                    }
                    .disabled(viewModel.isLoading)
                }

                // Vehicle info card
                if let selected = selectedVehicle {
                    VehicleInfoCard(vehicle: selected) {
                        selectedVehicle = nil
                    }
                    .transition(.move(edge: .bottom))
                }
                
                // Stop info card
                if let selected = selectedStop {
                    StopInfoCard(
                        stop: selected,
                        routes: viewModel.routesForStop(selected)
                    ) {
                        selectedStop = nil
                    }
                    .transition(.move(edge: .bottom))
                }
            }
            .padding()
        }
        .overlay(alignment: .top) {
            // Legend bar
            HStack(spacing: 16) {
                Toggle("Routes", isOn: $showRoutes)
                    .toggleStyle(.button)

                Toggle("Stops", isOn: $showStops)
                    .toggleStyle(.button)
                
                if viewModel.closestVehicle != nil {
                    Toggle("Nearest", isOn: $showClosestVehicle)
                        .toggleStyle(.button)
                }

                Spacer()

                if viewModel.isLoading {
                    ProgressView()
                        .scaleEffect(0.8)
                }

                Text("\(viewModel.vehicleAnnotations.count) buses")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .background(.thinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            // Swipe up handle
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(.secondary)
                    .frame(width: 40, height: 5)
                
                HStack {
                    Image(systemName: "bus.fill")
                    Text("\(viewModel.filteredVehicles.count) buses")
                        .font(.caption.bold())
                    if viewModel.hasActiveFilters {
                        Text("(filtered)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.thinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal)
            .padding(.bottom, 8)
            .contentShape(Rectangle())
            .onTapGesture {
                showBusList = true
            }
        }
        .onAppear {
            viewModel.startAutoRefresh()
            LocationManager.shared.startUpdating()
            if locationManager.hasRealUserLocation {
                position = .userLocation(fallback: .region(.uvaRegion))
            }
        }
        .overlay(alignment: .top) {
            if !viewModel.connectionState.isLive {
                ConnectionStatusBanner(
                    state: viewModel.connectionState,
                    onRetry: { viewModel.refresh() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.easeInOut(duration: 0.3), value: viewModel.connectionState)
            }
        }
        .onDisappear {
            viewModel.stopAutoRefresh()
            LocationManager.shared.stopUpdating()
        }
        .alert("Error", isPresented: $viewModel.showError) {
            Button("OK") {}
        } message: {
            Text(viewModel.errorMessage ?? "Unknown error")
        }
        .sheet(isPresented: $showBusList) {
            BusListSheet(
                arrivals: viewModel.busArrivals,
                filteredCount: viewModel.filteredVehicles.count,
                totalCount: viewModel.vehicleAnnotations.count
            )
        }
        .sheet(isPresented: $showFilterSheet) {
            RouteFilterSheet(
                viewModel: viewModel,
                isPresented: $showFilterSheet
            )
        }
        .overlay(alignment: .top) {
            TipView(liveMapTip)
                .padding(.horizontal)
                .padding(.top, 60)
        }
        .onAppear {
            MapFilterTip.mapViewed.sendDonation()
        }
    }
}

// MARK: - Vehicle Marker

struct VehicleMarker: View {
    let heading: Int
    let routeColor: Color
    let isSelected: Bool
    var accessibilityDescription: String = "Bus"

    var body: some View {
        ZStack {
            // Bus icon with rotation
            Image(systemName: "bus.fill")
                .font(.system(size: isSelected ? 20 : 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: isSelected ? 40 : 32, height: isSelected ? 40 : 32)
                .background(routeColor, in: Circle())
                .shadow(radius: isSelected ? 4 : 2)
                .rotationEffect(.degrees(Double(heading)))

            // Direction indicator
            Circle()
                .fill(routeColor)
                .frame(width: 8, height: 8)
                .offset(y: -((isSelected ? 40 : 32) / 2) - 4)
                .rotationEffect(.degrees(Double(heading)))
        }
        .animation(.spring(duration: 0.3), value: isSelected)
    }
}

// MARK: - Stop Marker

struct StopMarker: View {
    let isSelected: Bool
    var stopName: String = "Bus stop"
    
    var body: some View {
        Image(systemName: "mappin.circle.fill")
            .font(.system(size: isSelected ? 18 : 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: isSelected ? 32 : 24, height: isSelected ? 32 : 24)
            .background(isSelected ? .orange : .blue, in: Circle())
            .shadow(radius: isSelected ? 4 : 2)
            .animation(.spring(duration: 0.2), value: isSelected)
    }
}

// MARK: - Vehicle Info Card

struct VehicleInfoCard: View {
    let vehicle: VehicleAnnotation
    let onDismiss: () -> Void

    private var loadColor: Color {
        switch vehicle.load {
        case 0..<0.3: return .green
        case 0.3..<0.7: return .yellow
        default: return .red
        }
    }

    private var loadText: String {
        switch vehicle.load {
        case 0..<0.3: return "Light load"
        case 0.3..<0.7: return "Moderate load"
        default: return "Heavy load"
        }
    }
    
    private var directionText: String {
        let directions = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int((Double(vehicle.heading) + 22.5) / 45.0) % 8
        return directions[index]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(vehicle.routeName)
                    .font(.headline)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 16) {
                Label("Bus \(vehicle.callName)", systemImage: "bus")
                Label(directionText, systemImage: "arrow.up")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            if let nextStop = vehicle.nextStopName {
                Label("To: \(nextStop)", systemImage: "mappin.circle")
                    .font(.subheadline)
                    .foregroundStyle(.blue)
            }

            HStack {
                Circle()
                    .fill(loadColor)
                    .frame(width: 8, height: 8)
                Text(loadText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: 300, alignment: .leading)
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Data Connection State

/// Tracks the app's connection to live transit data.
enum DataConnectionState: Equatable {
    /// Fresh data from the API (< 30s old)
    case live
    /// Data was fetched but is aging (30-90s old)
    case stale(lastUpdate: Date)
    /// API is unreachable; showing cached routes and stops only
    case offline(lastUpdate: Date?)
    /// Initial load in progress
    case loading

    var isLive: Bool {
        if case .live = self { return true }
        return false
    }

    var isOffline: Bool {
        if case .offline = self { return true }
        return false
    }

    var statusIcon: String {
        switch self {
        case .live: return "wifi"
        case .stale: return "exclamationmark.triangle.fill"
        case .offline: return "wifi.slash"
        case .loading: return "arrow.triangle.2.circlepath"
        }
    }

    var statusText: String {
        switch self {
        case .live:
            return "Live"
        case .stale(let date):
            let seconds = Int(Date().timeIntervalSince(date))
            return "Updated \(seconds)s ago"
        case .offline(let date):
            if let date {
                let minutes = Int(Date().timeIntervalSince(date) / 60)
                return "Offline — last updated \(minutes)m ago"
            }
            return "Offline — showing cached routes only"
        case .loading:
            return "Loading transit data…"
        }
    }

    var bannerColor: Color {
        switch self {
        case .live: return .green
        case .stale: return .yellow
        case .offline: return .red
        case .loading: return .blue
        }
    }
}

// MARK: - View Model

@MainActor
@Observable
final class MapViewModel {
    var vehicleAnnotations: [VehicleAnnotation] = []
    var stopAnnotations: [StopAnnotation] = []
    var routeOverlays: [RouteOverlay] = []
    var isLoading = false
    var showError = false
    var errorMessage: String?
    var consecutiveFailures = 0
    var lastSuccessfulRefresh: Date?

    /// Current data connection state — drives banner UI
    var connectionState: DataConnectionState = .loading

    var isStaleData: Bool { 
        guard let last = lastSuccessfulRefresh else { return true }
        return Date().timeIntervalSince(last) > 60  // Data older than 60s is stale
    }
    var userLocation: CLLocationCoordinate2D?
    var closestVehicle: VehicleAnnotation?
    
    // Filter states
    var showNearbyRoutesOnly = false
    var nearbyRadiusMeters: Double = 500
    var selectedRouteIDs: Set<Int> = [] // Empty means show all
    var availableRoutes: [TranslocRoute] = []
    
    // Bus list data
    var busArrivals: [BusArrivalInfo] = []

    private let transloc = TranslocService.shared
    private let locationManager = LocationManager.shared
    private let logger = Logger(subsystem: "app.hoosride", category: "MapViewModel")
    private var refreshTask: Task<Void, Never>?
    private var routeColors: [Int: Color] = [:]
    private let arrivalPredictor = ArrivalPredictor.shared
    private let mlPredictor = MLArrivalPredictor()
    
    // MARK: - Computed Properties
    
    var filteredVehicles: [VehicleAnnotation] {
        if selectedRouteIDs.isEmpty {
            return vehicleAnnotations
        }
        return vehicleAnnotations.filter { vehicle in
            selectedRouteIDs.contains(vehicle.routeID)
        }
    }
    
    var filteredRouteOverlays: [RouteOverlay] {
        if selectedRouteIDs.isEmpty {
            return routeOverlays
        }
        return routeOverlays.filter { overlay in
            selectedRouteIDs.contains(overlay.routeID)
        }
    }
    
    var hasActiveFilters: Bool {
        !selectedRouteIDs.isEmpty
    }
    
    // MARK: - Route Filtering
    
    func toggleRouteFilter(routeID: Int) {
        UISelectionFeedbackGenerator().selectionChanged()
        if selectedRouteIDs.contains(routeID) {
            selectedRouteIDs.remove(routeID)
        } else {
            selectedRouteIDs.insert(routeID)
        }
    }
    
    func clearRouteFilters() {
        selectedRouteIDs.removeAll()
    }
    
    func selectAllRoutes() {
        selectedRouteIDs = Set(availableRoutes.map { $0.id })
    }

    func refresh() {
        Task {
            await loadData()
        }
    }

    func startAutoRefresh() {
        refreshTask = Task {
            await loadData()

            while !Task.isCancelled {
                let interval = UserPreferences.shared.mapRefreshInterval
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                guard !Task.isCancelled else { break }
                await loadData()
            }
        }
    }

    func stopAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Cached API stops for building stop annotations from API data.
    private var apiStops: [TranslocStop] = []

    private func loadData() async {
        isLoading = true
        defer { isLoading = false }
        
        // Update user location
        userLocation = locationManager.coordinate

        let masterLoader = MasterDataLoader.shared
        let masterRoutes = await masterLoader.loadRoutes()

        // STEP 1: Fetch routes + stops from API (auto-discovers all active routes).
        let activeRoutes: [TranslocRoute]
        do {
            let result = try await transloc.fetchRoutesAndStops()
            logger.info("API returned \(result.routes.count) routes + \(result.stops.count) stops")

            let merged = TransitDataMerger.mergeRoutes(
                apiRoutes: result.routes,
                masterRoutes: masterRoutes
            )
            if merged.isEmpty {
                logger.warning("API had 0 UVA routes, falling back to master data")
                activeRoutes = masterRoutes.filter { $0.isActive }.map { $0.toTranslocRoute() }
            } else {
                activeRoutes = merged.filter { $0.isActive }
                apiStops = result.stops
            }
        } catch {
            logger.error("API failed, using master data: \(error.localizedDescription)")
            activeRoutes = masterRoutes.filter { $0.isActive }.map { $0.toTranslocRoute() }
        }

        logger.info("Found \(activeRoutes.count) active routes")

        // Store available routes for filtering
        self.availableRoutes = activeRoutes
        
        // Build route color map
        for route in activeRoutes {
            routeColors[route.id] = Color(hex: route.color) ?? .orange
        }

        // STEP 2: Fetch live vehicles for active routes
        do {
            let routeIds = activeRoutes.map { $0.id }
            let vehicles = try await transloc.fetchVehicles(
                agencyId: TranslocService.uvaAgencyId,
                routeIds: routeIds
            )

            logger.info("Found \(vehicles.count) active vehicles")

            // Feed ML observation collector for adaptive corrections
            let translocStops = self.stopAnnotations.map {
                TranslocStop(id: $0.id, name: $0.name,
                    position: Position(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude),
                    routeIds: nil)
            }
            await arrivalPredictor.recordVehiclePositions(vehicles, stops: translocStops)

            // Create vehicle annotations
            var annotations: [VehicleAnnotation] = []
            var arrivals: [BusArrivalInfo] = []
            var closestDistance = Double.infinity
            var closest: VehicleAnnotation?
            

            for vehicle in vehicles {
                let route = activeRoutes.first { $0.id == vehicle.routeId }
                let routeColor = routeColors[vehicle.routeId] ?? .orange
                
                // Find next stop for this vehicle
                let nextStop = findNextStop(for: vehicle, masterRoutes: masterRoutes)
                
                let annotation = VehicleAnnotation(
                    id: vehicle.id,
                    coordinate: vehicle.coordinate,
                    heading: vehicle.heading,
                    routeName: route?.longName ?? "Route \(vehicle.routeId)",
                    callName: vehicle.callName,
                    load: vehicle.load,
                    routeColor: routeColor,
                    routeID: vehicle.routeId,
                    nextStopName: nextStop?.name
                )
                annotations.append(annotation)
                
                // Create arrival info
                let eta = calculateETA(for: vehicle, masterRoutes: masterRoutes)
                let arrival = BusArrivalInfo(
                    vehicleID: vehicle.id,
                    routeName: route?.shortName ?? "Route \(vehicle.routeId)",
                    routeColor: routeColor,
                    busNumber: vehicle.callName,
                    heading: vehicle.heading,
                    load: vehicle.load,
                    etaMinutes: eta,
                    nextStopName: nextStop?.name ?? "Unknown",
                    directionDescription: GeoUtilities.headingToDirection(vehicle.heading),
                    isApproaching: eta <= 2
                )
                arrivals.append(arrival)
                
                // Track closest vehicle to user
                if let userLoc = userLocation {
                    let distance = vehicle.coordinate.distance(to: userLoc)
                    if distance < closestDistance {
                        closestDistance = distance
                        closest = annotation
                    }
                }
            }
            
            // Sort arrivals by ETA
            busArrivals = arrivals.sorted { $0.etaMinutes < $1.etaMinutes }
            vehicleAnnotations = annotations
            closestVehicle = closest
            lastSuccessfulRefresh = Date()
            consecutiveFailures = 0
            connectionState = .live
            
        } catch {
            self.consecutiveFailures += 1
            logger.warning("Could not fetch vehicles (failure #\(self.consecutiveFailures)): \(error.localizedDescription)")

            // Update connection state based on failure severity
            if self.consecutiveFailures > 3 {
                connectionState = .offline(lastUpdate: lastSuccessfulRefresh)
                vehicleAnnotations = []
                busArrivals = []
                // Don't show alert for degraded mode — the banner handles it
            } else if let last = lastSuccessfulRefresh {
                connectionState = .stale(lastUpdate: last)
                // Keep existing data on transient failures
            }
        }

        // STEP 3: Build route overlays from API polylines (road-following shapes)
        let currentRouteIDs = Set(activeRoutes.map { $0.id })
        let previousRouteIDs = Set(routeOverlays.map { $0.routeID })
        
        if currentRouteIDs != previousRouteIDs {
            routeOverlays = activeRoutes.flatMap { route -> [RouteOverlay] in
                guard let color = routeColors[route.id] else { return [] }

                // Prefer API polylines — they follow the actual road geometry
                if let polylines = route.polylines, !polylines.isEmpty {
                    return polylines.compactMap { segment in
                        let coords = segment.points.compactMap { point -> CLLocationCoordinate2D? in
                            guard point.count >= 2 else { return nil }
                            return CLLocationCoordinate2D(latitude: point[0], longitude: point[1])
                        }
                        guard coords.count >= 2 else { return nil }
                        return RouteOverlay(id: "\(route.id)-\(segment.id)", routeID: route.id, coordinates: coords, color: color, routeName: route.longName)
                    }
                }

                // No polylines (e.g. master-data-only fallback) — skip overlay
                // rather than draw misleading straight lines between stops
                return []
            }
        }

        // STEP 4: Load stops from API + master data
        let mergedStops = TransitDataMerger.mergeStops(apiStops: apiStops, masterRoutes: masterRoutes)
        if !mergedStops.isEmpty {
            stopAnnotations = mergedStops.map { stop in
                StopAnnotation(id: stop.id, coordinate: stop.coordinate, name: stop.name)
            }
        } else if stopAnnotations.isEmpty {
            // Offline fallback
            let masterStops = await masterLoader.loadStops()
            stopAnnotations = masterStops.map { stop in
                StopAnnotation(id: stop.id, coordinate: stop.coordinate, name: stop.name)
            }
        }
        logger.info("Map has \(self.stopAnnotations.count) stops, \(self.routeOverlays.count) route overlays")
    }
    

    /// Get routes that serve a specific stop
    func routesForStop(_ stop: StopAnnotation) -> [(route: TranslocRoute, color: Color)] {
        // Use availableRoutes + stopIds for accurate matching (not polyline proximity)
        let stopCoord = stop.coordinate
        var seen = Set<Int>()

        return availableRoutes.compactMap { route in
            // Check if the route explicitly lists this stop
            let servesStop = route.stopIds?.contains(stop.id) ?? false

            // Fallback: check if any polyline segment passes near the stop
            let isNearRoute = !servesStop && routeOverlays
                .filter { $0.routeID == route.id }
                .contains { overlay in
                    overlay.coordinates.contains { $0.distance(to: stopCoord) < 50 }
                }

            guard servesStop || isNearRoute else { return nil }
            guard !seen.contains(route.id) else { return nil }
            seen.insert(route.id)

            guard let routeColor = routeColors[route.id] else { return nil }
            return (route: route, color: routeColor)
        }
    }
    
    // MARK: - Helper Methods
    
    /// Find the next stop for a vehicle using API stops with master data fallback.
    private func findNextStop(for vehicle: TranslocVehicle, masterRoutes: [MasterRoute]) -> MasterStop? {
        // Try master data first (verified coordinates)
        if let route = masterRoutes.first(where: { $0.id == vehicle.routeId }),
           !route.stops.isEmpty {
            return findClosestStop(for: vehicle, in: route.stops)
        }

        // Fall back to API stops for routes not in master data (e.g. Night Pilot)
        let apiRoute = availableRoutes.first { $0.id == vehicle.routeId }
        guard let stopIds = apiRoute?.stopIds else { return nil }

        let apiStopMap = Dictionary(apiStops.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let routeStops: [MasterStop] = stopIds.compactMap { id in
            guard let s = apiStopMap[id] else { return nil }
            return MasterStop(id: s.id, name: s.name, latitude: s.position.latitude, longitude: s.position.longitude)
        }
        guard !routeStops.isEmpty else { return nil }
        return findClosestStop(for: vehicle, in: routeStops)
    }

    private func findClosestStop(for vehicle: TranslocVehicle, in stops: [MasterStop]) -> MasterStop? {
        let vehicleLoc = CLLocation(latitude: vehicle.position[0], longitude: vehicle.position[1])
        var closestStop: MasterStop?
        var minDistance = Double.infinity

        for stop in stops {
            let stopLoc = CLLocation(latitude: stop.latitude, longitude: stop.longitude)
            let distance = vehicleLoc.distance(from: stopLoc)
            if distance < minDistance {
                minDistance = distance
                closestStop = stop
            }
        }

        if minDistance < 50, let currentStop = closestStop,
           let currentIndex = stops.firstIndex(where: { $0.id == currentStop.id }) {
            let nextIndex = (currentIndex + 1) % stops.count
            return stops[nextIndex]
        }

        return closestStop
    }
    
    private func calculateETA(for vehicle: TranslocVehicle, masterRoutes: [MasterRoute]) -> Int {
        guard let route = masterRoutes.first(where: { $0.id == vehicle.routeId }),
              let nextStop = findNextStop(for: vehicle, masterRoutes: masterRoutes) else {
            return 5
        }

        let vehicleLoc = CLLocation(latitude: vehicle.position[0], longitude: vehicle.position[1])
        let stopLoc = CLLocation(latitude: nextStop.latitude, longitude: nextStop.longitude)
        let distance = vehicleLoc.distance(from: stopLoc)

        // Base ETA from distance
        let baseMinutes = distance / 400.0

        // Layer ML delay prediction on top
        let stopIndex = route.stops.firstIndex(where: { $0.id == nextStop.id }) ?? 0
        let numVehicles = availableRoutes
            .filter { $0.id == vehicle.routeId }
            .count
        let mlResult = mlPredictor.predictDelay(
            routeId: vehicle.routeId,
            stopIndex: stopIndex,
            totalStops: route.stops.count,
            distanceMeters: distance,
            vehicleLoad: vehicle.load,
            numVehicles: max(1, numVehicles)
        )

        let adjusted = baseMinutes + mlResult.delayMinutes * 0.5
        return max(1, min(Int(adjusted), 20))
    }
    

}

// MARK: - Helpers

extension MKCoordinateRegion {
    static var uvaRegion: MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 38.0356, longitude: -78.5034),
            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        )
    }
}

extension Color {
    init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)

        let r, g, b: UInt64
        switch hex.count {
        case 6: // RGB (24-bit)
            (r, g, b) = (int >> 16, int >> 8 & 0xFF, int & 0xFF)
        default:
            return nil
        }

        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: 1
        )
    }
}

// MARK: - Stop Info Card

struct StopInfoCard: View {
    let stop: StopAnnotation
    let routes: [(route: TranslocRoute, color: Color)]
    let onDismiss: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Bus Stop", systemImage: "mappin.circle.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(.blue)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            
            Text(stop.name)
                .font(.headline)
                .lineLimit(2)
            
            if !routes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Routes serving this stop:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    
                    // Simple wrapping view for route badges
                    let columns = [GridItem(.adaptive(minimum: 60))]
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(routes, id: \.route.id) { routeInfo in
                            StopRouteBadge(route: routeInfo.route, color: routeInfo.color)
                        }
                    }
                }
            } else {
                Label("No active routes", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding()
        .frame(maxWidth: 320, alignment: .leading)
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct StopRouteBadge: View {
    let route: TranslocRoute
    let color: Color
    
    var body: some View {
        Text(route.shortName)
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(color.opacity(0.2))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

// MARK: - Filter Button

struct FilterButton: View {
    let isActive: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .font(.title3)
                if isActive {
                    Text("Filtered")
                        .font(.caption.bold())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isActive ? Color.orange : Color.gray.opacity(0.3))
            .foregroundStyle(isActive ? .white : .primary)
            .clipShape(Capsule())
        }
    }
}

// MARK: - Bus List Sheet

struct BusListSheet: View {
    let arrivals: [BusArrivalInfo]
    let filteredCount: Int
    let totalCount: Int
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            Group {
                if arrivals.isEmpty {
                    ContentUnavailableView(
                        "No Buses Active",
                        systemImage: "bus",
                        description: Text("No buses are currently running on this route.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(arrivals) { arrival in
                                BusArrivalRow(arrival: arrival)
                            }
                        } header: {
                            HStack {
                                Text("Arriving Soon")
                                Spacer()
                                if filteredCount != totalCount {
                                    Text("\(filteredCount) of \(totalCount) buses")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Live Buses")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}

struct BusArrivalRow: View {
    let arrival: BusArrivalInfo
    
    var body: some View {
        HStack(spacing: 12) {
            // Route badge
            Text(arrival.routeName)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 50, height: 50)
                .background(arrival.routeColor.opacity(0.15))
                .foregroundStyle(arrival.routeColor)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Bus \(arrival.busNumber)")
                        .font(.headline)
                    
                    if arrival.isApproaching {
                        Text("ARRIVING")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.2))
                            .foregroundStyle(.green)
                            .clipShape(Capsule())
                    }
                }
                
                Text("To: \(arrival.nextStopName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                
                HStack(spacing: 12) {
                    Label(arrival.directionDescription, systemImage: "arrow.up")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    
                    Label(loadDescription(arrival.load), systemImage: "person.2.fill")
                        .font(.caption)
                        .foregroundStyle(loadColor(arrival.load))
                }
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 4) {
                if arrival.etaMinutes <= 1 {
                    Text("Now")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.green)
                } else {
                    Text("\(arrival.etaMinutes)")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(arrival.isApproaching ? .green : .primary)
                    Text("min")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
    
    private func loadDescription(_ load: Double) -> String {
        if load < 0.3 { return "Empty" }
        if load < 0.6 { return "Seats" }
        if load < 0.85 { return "Full" }
        return "Packed"
    }
    
    private func loadColor(_ load: Double) -> Color {
        if load < 0.3 { return .green }
        if load < 0.6 { return .blue }
        if load < 0.85 { return .orange }
        return .red
    }
}

// MARK: - Route Filter Sheet

struct RouteFilterSheet: View {
    let viewModel: MapViewModel
    @Binding var isPresented: Bool
    
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Select All Routes") {
                        viewModel.selectAllRoutes()
                    }
                    .disabled(viewModel.availableRoutes.allSatisfy { viewModel.selectedRouteIDs.contains($0.id) })
                    
                    Button("Clear All Filters") {
                        viewModel.clearRouteFilters()
                    }
                    .disabled(!viewModel.hasActiveFilters)
                }
                
                Section("Active Routes") {
                    ForEach(viewModel.availableRoutes.sorted(by: { $0.shortName < $1.shortName })) { route in
                        RouteFilterRow(
                            route: route,
                            isSelected: viewModel.selectedRouteIDs.contains(route.id),
                            color: Color(hex: route.color) ?? .gray
                        ) {
                            viewModel.toggleRouteFilter(routeID: route.id)
                        }
                    }
                }
            }
            .navigationTitle("Filter Routes")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        isPresented = false
                    }
                }
            }
        }
    }
}

struct RouteFilterRow: View {
    let route: TranslocRoute
    let isSelected: Bool
    let color: Color
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                // Color indicator
                Circle()
                    .fill(color)
                    .frame(width: 12, height: 12)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(route.shortName)
                        .font(.headline)
                    Text(route.longName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                
                Spacer()
                
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(color)
                        .font(.title3)
                } else {
                    Image(systemName: "circle")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Compact Nearest Bus View (Top)

struct CompactNearestBusView: View {
    let vehicle: VehicleAnnotation
    let userLocation: CLLocationCoordinate2D
    
    private var distance: CLLocationDistance {
        vehicle.coordinate.distance(to: userLocation)
    }
    
    private var walkTimeMinutes: Int {
        Int((distance / 80) / 60) + 1  // 80 m/min walking speed
    }

    var body: some View {
        HStack(spacing: 10) {
            // Route indicator
            ZStack {
                Circle()
                    .fill(vehicle.routeColor)
                    .frame(width: 40, height: 40)
                
                Image(systemName: "bus.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
            }
            
            VStack(alignment: .leading, spacing: 2) {
                Text("Nearest")
                    .font(.caption2)
                    .foregroundStyle(.green)
                
                Text("\(Int(distance))m • ~\(walkTimeMinutes)min walk")
                    .font(.caption.bold())
                    .foregroundStyle(.primary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial)
        .clipShape(Capsule())
        .shadow(radius: 2)
    }
}

// MARK: - Preview

#Preview {
    TransitMapView()
}
