import SwiftUI
import WidgetKit

// MARK: - Shared Widget Data

/// Snapshot of transit data for widget display.
/// Populated from App Group UserDefaults or fetched fresh.
struct WidgetTransitData {
    struct RouteInfo: Identifiable {
        let id: String
        let name: String
        let colorHex: String
        let activeVehicles: Int
        let nextArrivalMinutes: Int?
        let nearestStopName: String?
    }

    let routes: [RouteInfo]
    let lastUpdated: Date
    let favoriteStopName: String?

    var isStale: Bool {
        Date().timeIntervalSince(lastUpdated) > 300 // 5 min
    }

    static let placeholder = WidgetTransitData(
        routes: [
            RouteInfo(id: "1", name: "Orange", colorHex: "ff7300", activeVehicles: 3, nextArrivalMinutes: 4, nearestStopName: "Central Grounds"),
            RouteInfo(id: "2", name: "Gold", colorHex: "ffdd00", activeVehicles: 2, nextArrivalMinutes: 7, nearestStopName: "Barracks Rd"),
            RouteInfo(id: "3", name: "Green", colorHex: "0c8103", activeVehicles: 1, nextArrivalMinutes: 12, nearestStopName: "Rugby Rd"),
            RouteInfo(id: "4", name: "Silver", colorHex: "5f6367", activeVehicles: 2, nextArrivalMinutes: 9, nearestStopName: "JPJ Arena"),
        ],
        lastUpdated: Date(),
        favoriteStopName: "Central Grounds"
    )
}

// MARK: - Timeline Provider

struct HoosRideTimelineProvider: TimelineProvider {
    typealias Entry = HoosRideWidgetEntry

    func placeholder(in context: Context) -> HoosRideWidgetEntry {
        HoosRideWidgetEntry(date: Date(), data: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (HoosRideWidgetEntry) -> Void) {
        if context.isPreview {
            completion(HoosRideWidgetEntry(date: Date(), data: .placeholder))
        } else {
            fetchTransitData { data in
                completion(HoosRideWidgetEntry(date: Date(), data: data))
            }
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HoosRideWidgetEntry>) -> Void) {
        fetchTransitData { data in
            let entry = HoosRideWidgetEntry(date: Date(), data: data)
            // Refresh every 5 minutes
            let nextUpdate = Calendar.current.date(byAdding: .minute, value: 5, to: Date())!
            let timeline = Timeline(entries: [entry], policy: .after(nextUpdate))
            completion(timeline)
        }
    }

    /// Fetch live transit data from the TransLoc API directly.
    /// Widgets run in their own process, so we can't use the app's services.
    private func fetchTransitData(completion: @escaping (WidgetTransitData) -> Void) {
        let uvaAgencyId = 347
        let urlString = "https://feeds.transloc.com/3/vehicle_statuses?agencies=\(uvaAgencyId)"

        guard let url = URL(string: urlString) else {
            completion(.placeholder)
            return
        }

        let task = URLSession.shared.dataTask(with: url) { data, _, error in
            guard let data = data, error == nil else {
                completion(cachedData() ?? .placeholder)
                return
            }

            // Parse vehicle statuses to count active vehicles per route
            let parsed = parseVehicleStatuses(data)
            let transitData = buildTransitData(from: parsed)

            // Cache for offline
            cacheData(transitData)
            completion(transitData)
        }
        task.resume()
    }
}

// MARK: - Simple API Parsing (Widget-Side)

/// Minimal parsing of TransLoc vehicle_statuses for the widget.
private struct WidgetVehicle {
    let routeId: Int
    let isActive: Bool
}

private func parseVehicleStatuses(_ data: Data) -> [WidgetVehicle] {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let vehicles = json["vehicles"] as? [[String: Any]] else {
        return []
    }

    return vehicles.compactMap { vehicle in
        guard let routeId = vehicle["route_id"] as? Int else { return nil }
        return WidgetVehicle(routeId: routeId, isActive: true)
    }
}

/// Known UVA route metadata.
private let knownRoutes: [(id: Int, name: String, color: String)] = [
    (4024238, "Orange", "ff7300"),
    (4024240, "Gold", "ffdd00"),
    (4024242, "Green", "0c8103"),
    (4024244, "Purple", "662c90"),
    (4024246, "Silver", "5f6367"),
    (4024248, "Fontaine", "DB0000"),
    (4024250, "Health Stadium", "FBA35B"),
]

private func buildTransitData(from vehicles: [WidgetVehicle]) -> WidgetTransitData {
    var vehicleCounts: [Int: Int] = [:]
    for v in vehicles {
        vehicleCounts[v.routeId, default: 0] += 1
    }

    let routes: [WidgetTransitData.RouteInfo] = knownRoutes.compactMap { route in
        let count = vehicleCounts[route.id] ?? 0
        // Estimate next arrival from vehicle count + average loop time
        let estimatedArrival: Int? = count > 0 ? max(2, 20 / count) : nil

        return WidgetTransitData.RouteInfo(
            id: String(route.id),
            name: route.name,
            colorHex: route.color,
            activeVehicles: count,
            nextArrivalMinutes: estimatedArrival,
            nearestStopName: nil
        )
    }
    .filter { $0.activeVehicles > 0 || $0.name == "Orange" || $0.name == "Gold" }

    return WidgetTransitData(
        routes: routes,
        lastUpdated: Date(),
        favoriteStopName: nil
    )
}

// MARK: - Cache

private func cacheData(_ data: WidgetTransitData) {
    let defaults = UserDefaults(suiteName: "group.app.hoosride") ?? .standard
    defaults.set(Date().timeIntervalSince1970, forKey: "widget.lastUpdated")
    defaults.set(data.routes.count, forKey: "widget.routeCount")
    for (i, route) in data.routes.enumerated() {
        defaults.set(route.name, forKey: "widget.route.\(i).name")
        defaults.set(route.colorHex, forKey: "widget.route.\(i).color")
        defaults.set(route.activeVehicles, forKey: "widget.route.\(i).vehicles")
        defaults.set(route.nextArrivalMinutes ?? -1, forKey: "widget.route.\(i).eta")
    }
}

private func cachedData() -> WidgetTransitData? {
    let defaults = UserDefaults(suiteName: "group.app.hoosride") ?? .standard
    let timestamp = defaults.double(forKey: "widget.lastUpdated")
    guard timestamp > 0 else { return nil }

    let count = defaults.integer(forKey: "widget.routeCount")
    guard count > 0 else { return nil }

    var routes: [WidgetTransitData.RouteInfo] = []
    for i in 0..<count {
        let name = defaults.string(forKey: "widget.route.\(i).name") ?? ""
        let color = defaults.string(forKey: "widget.route.\(i).color") ?? "ff7300"
        let vehicles = defaults.integer(forKey: "widget.route.\(i).vehicles")
        let eta = defaults.integer(forKey: "widget.route.\(i).eta")
        routes.append(WidgetTransitData.RouteInfo(
            id: String(i), name: name, colorHex: color,
            activeVehicles: vehicles,
            nextArrivalMinutes: eta > 0 ? eta : nil,
            nearestStopName: nil
        ))
    }

    return WidgetTransitData(
        routes: routes,
        lastUpdated: Date(timeIntervalSince1970: timestamp),
        favoriteStopName: nil
    )
}

// MARK: - Widget Entry

struct HoosRideWidgetEntry: TimelineEntry {
    let date: Date
    let data: WidgetTransitData
}

// MARK: - Color Helper

func widgetRouteColor(_ hex: String) -> Color {
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var int: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&int)
    let r = Double((int >> 16) & 0xFF) / 255
    let g = Double((int >> 8) & 0xFF) / 255
    let b = Double(int & 0xFF) / 255
    return Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
}

// ============================================================================
// MARK: - Widget 1: Next Bus (Small)
// ============================================================================

struct NextBusWidget: Widget {
    let kind = "com.hoosride.next-bus"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoosRideTimelineProvider()) { entry in
            NextBusWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Next Bus")
        .description("Shows the next arriving bus at UVA.")
        .supportedFamilies([.systemSmall])
    }
}

struct NextBusWidgetView: View {
    let entry: HoosRideWidgetEntry

    var body: some View {
        if let route = entry.data.routes.first(where: { $0.nextArrivalMinutes != nil }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "bus.fill")
                        .foregroundStyle(widgetRouteColor(route.colorHex))
                    Text(route.name)
                        .font(.headline)
                        .foregroundStyle(widgetRouteColor(route.colorHex))
                    Spacer()
                }

                Spacer()

                if let eta = route.nextArrivalMinutes {
                    Text("\(eta)")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("min until next bus")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 4) {
                    ForEach(0..<route.activeVehicles, id: \.self) { _ in
                        Image(systemName: "bus.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                    if route.activeVehicles == 0 {
                        Text("No active buses")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "bus")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("No buses active")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// ============================================================================
// MARK: - Widget 2: Route Status (Medium)
// ============================================================================

struct RouteStatusWidget: Widget {
    let kind = "com.hoosride.route-status"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoosRideTimelineProvider()) { entry in
            RouteStatusWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Route Status")
        .description("Shows active UVA bus routes and their ETAs.")
        .supportedFamilies([.systemMedium])
    }
}

struct RouteStatusWidgetView: View {
    let entry: HoosRideWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("UVA Transit", systemImage: "bus.fill")
                    .font(.headline)
                Spacer()
                if entry.data.isStale {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
                Text(entry.data.lastUpdated, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if entry.data.routes.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    Text("No active routes")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Spacer()
            } else {
                HStack(spacing: 12) {
                    ForEach(entry.data.routes.prefix(4)) { route in
                        RouteStatusPill(route: route)
                    }
                    Spacer()
                }
            }
        }
    }
}

struct RouteStatusPill: View {
    let route: WidgetTransitData.RouteInfo

    var body: some View {
        VStack(spacing: 4) {
            Text(route.name)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(widgetRouteColor(route.colorHex))
                .clipShape(Capsule())

            if let eta = route.nextArrivalMinutes {
                Text("\(eta)m")
                    .font(.caption.bold())
                    .monospacedDigit()
            } else {
                Text("—")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 2) {
                ForEach(0..<min(route.activeVehicles, 3), id: \.self) { _ in
                    Circle()
                        .fill(.green)
                        .frame(width: 5, height: 5)
                }
            }
        }
    }
}

// ============================================================================
// MARK: - Widget 3: Nearby Buses (Large)
// ============================================================================

struct NearbyBusesWidget: Widget {
    let kind = "com.hoosride.nearby-buses"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoosRideTimelineProvider()) { entry in
            NearbyBusesWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Nearby Buses")
        .description("Overview of all active UVA bus routes.")
        .supportedFamilies([.systemLarge])
    }
}

struct NearbyBusesWidgetView: View {
    let entry: HoosRideWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack {
                Image(systemName: "bus.doubledecker.fill")
                    .foregroundStyle(.orange)
                Text("UVA Transit")
                    .font(.headline)
                Spacer()
                if entry.data.isStale {
                    Label("Stale", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                } else {
                    Label("Live", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }

            Divider()

            if entry.data.routes.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "moon.zzz.fill")
                            .font(.title)
                            .foregroundStyle(.secondary)
                        Text("No buses running right now")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Spacer()
            } else {
                // Route rows
                ForEach(entry.data.routes.prefix(6)) { route in
                    NearbyBusRow(route: route)
                }

                Spacer(minLength: 0)

                // Footer
                HStack {
                    Text("Updated \(entry.data.lastUpdated, style: .relative) ago")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text("Open HoosRide for trip planning →")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}

struct NearbyBusRow: View {
    let route: WidgetTransitData.RouteInfo

    var body: some View {
        HStack(spacing: 10) {
            // Route color badge
            RoundedRectangle(cornerRadius: 4)
                .fill(widgetRouteColor(route.colorHex))
                .frame(width: 4, height: 30)

            // Route name
            Text(route.name)
                .font(.subheadline.weight(.medium))
                .frame(width: 70, alignment: .leading)

            // Active vehicles
            HStack(spacing: 3) {
                ForEach(0..<min(route.activeVehicles, 4), id: \.self) { _ in
                    Image(systemName: "bus.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(.green)
                }
                if route.activeVehicles == 0 {
                    Text("inactive")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 60, alignment: .leading)

            Spacer()

            // ETA
            if let eta = route.nextArrivalMinutes {
                Text("~\(eta) min")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(widgetRouteColor(route.colorHex))
            } else {
                Text("—")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Previews

#Preview("Next Bus - Small", as: .systemSmall) {
    NextBusWidget()
} timeline: {
    HoosRideWidgetEntry(date: Date(), data: .placeholder)
}

#Preview("Route Status - Medium", as: .systemMedium) {
    RouteStatusWidget()
} timeline: {
    HoosRideWidgetEntry(date: Date(), data: .placeholder)
}

#Preview("Nearby Buses - Large", as: .systemLarge) {
    NearbyBusesWidget()
} timeline: {
    HoosRideWidgetEntry(date: Date(), data: .placeholder)
}
