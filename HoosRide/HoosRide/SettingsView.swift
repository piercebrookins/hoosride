import SwiftUI
import os.log
import TipKit

/// A recently-searched destination, persisted to UserDefaults.
struct RecentDestination: Codable, Identifiable {
    var id: String { name }
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    let timestamp: Date
}

// MARK: - User Preferences (persisted via UserDefaults)

@MainActor
@Observable
final class UserPreferences {
    static let shared = UserPreferences()

    /// Walking speed preference for route planning.
    var walkingSpeed: WalkingSpeed {
        didSet { save() }
    }

    /// Maximum minutes the user is willing to walk to a bus stop.
    var maxWalkingMinutes: Int {
        didSet { save() }
    }

    /// Preferred routes (empty = no preference).
    var favoriteRouteNames: [String] {
        didSet { save() }
    }

    /// Whether to show the ML status badge in the trip planner.
    var showMLStatus: Bool {
        didSet { save() }
    }

    /// Map auto-refresh interval in seconds.
    var mapRefreshInterval: Int {
        didSet { save() }
    }

    /// Recent search destinations (most recent first, max 10).
    private(set) var recentDestinations: [RecentDestination] = [] {
        didSet { saveRecents() }
    }

    private let defaults = UserDefaults.standard
    private let logger = Logger(subsystem: "app.hoosride", category: "Settings")

    private enum Keys {
        static let walkingSpeed = "hoosride.walkingSpeed"
        static let maxWalkingMinutes = "hoosride.maxWalkingMinutes"
        static let favoriteRouteNames = "hoosride.favoriteRouteNames"
        static let showMLStatus = "hoosride.showMLStatus"
        static let mapRefreshInterval = "hoosride.mapRefreshInterval"
        static let recentDestinations = "hoosride.recentDestinations"
    }

    private init() {
        // Load persisted values with sensible defaults
        if let raw = defaults.string(forKey: Keys.walkingSpeed),
           let speed = WalkingSpeed(rawValue: raw) {
            self.walkingSpeed = speed
        } else {
            self.walkingSpeed = .normal
        }

        let savedMaxWalk = defaults.integer(forKey: Keys.maxWalkingMinutes)
        self.maxWalkingMinutes = savedMaxWalk > 0 ? savedMaxWalk : 15

        self.favoriteRouteNames = defaults.stringArray(forKey: Keys.favoriteRouteNames) ?? []

        // showMLStatus defaults to true on first launch
        if defaults.object(forKey: Keys.showMLStatus) != nil {
            self.showMLStatus = defaults.bool(forKey: Keys.showMLStatus)
        } else {
            self.showMLStatus = true
        }

        let savedRefresh = defaults.integer(forKey: Keys.mapRefreshInterval)
        self.mapRefreshInterval = savedRefresh > 0 ? savedRefresh : 10

        if let data = defaults.data(forKey: Keys.recentDestinations),
           let decoded = try? JSONDecoder().decode([RecentDestination].self, from: data) {
            self.recentDestinations = decoded
        }

        logger.info("Preferences loaded — walkingSpeed=\(self.walkingSpeed.rawValue) maxWalk=\(self.maxWalkingMinutes)min")
    }

    private func save() {
        defaults.set(walkingSpeed.rawValue, forKey: Keys.walkingSpeed)
        defaults.set(maxWalkingMinutes, forKey: Keys.maxWalkingMinutes)
        defaults.set(favoriteRouteNames, forKey: Keys.favoriteRouteNames)
        defaults.set(showMLStatus, forKey: Keys.showMLStatus)
        defaults.set(mapRefreshInterval, forKey: Keys.mapRefreshInterval)
    }

    private func saveRecents() {
        if let data = try? JSONEncoder().encode(recentDestinations) {
            defaults.set(data, forKey: Keys.recentDestinations)
        }
    }

    /// Record a destination as recently searched. Deduplicates by name, keeps max 10.
    func addRecentDestination(name: String, subtitle: String, latitude: Double, longitude: Double) {
        // Remove existing entry with same name
        recentDestinations.removeAll { $0.name == name }
        // Add to front
        let recent = RecentDestination(name: name, subtitle: subtitle, latitude: latitude, longitude: longitude, timestamp: Date())
        recentDestinations.insert(recent, at: 0)
        // Keep max 10
        if recentDestinations.count > 10 {
            recentDestinations = Array(recentDestinations.prefix(10))
        }
    }

    /// Clear all recent destinations.
    func clearRecentDestinations() {
        recentDestinations = []
    }

    /// Reset all preferences to defaults.
    func resetToDefaults() {
        walkingSpeed = .normal
        maxWalkingMinutes = 15
        favoriteRouteNames = []
        showMLStatus = true
        mapRefreshInterval = 10
        recentDestinations = []
        logger.info("Preferences reset to defaults")
    }
}

// MARK: - Walking Speed Enum

/// User-selectable walking speed that adjusts route planning.
///
/// Charlottesville / UVA campus has meaningful elevation changes, so
/// these values include a built-in terrain penalty (≈10% slower than
/// flat-ground pace).
nonisolated enum WalkingSpeed: String, CaseIterable, Sendable, Codable {
    case slow   = "slow"    // ~2.2 mph — leisurely / mobility-limited
    case normal = "normal"  // ~2.8 mph — average pedestrian
    case fast   = "fast"    // ~3.5 mph — brisk / athletic

    /// Meters walked per minute (terrain-adjusted for Charlottesville hills).
    var metersPerMinute: Double {
        switch self {
        case .slow:   return 60   // ~2.2 mph
        case .normal: return 75   // ~2.8 mph
        case .fast:   return 95   // ~3.5 mph
        }
    }

    var displayName: String {
        switch self {
        case .slow:   return "Slow"
        case .normal: return "Normal"
        case .fast:   return "Fast"
        }
    }

    var description: String {
        switch self {
        case .slow:   return "~2.2 mph · Leisurely pace"
        case .normal: return "~2.8 mph · Average walking"
        case .fast:   return "~3.5 mph · Brisk pace"
        }
    }

    var icon: String {
        switch self {
        case .slow:   return "figure.walk"
        case .normal: return "figure.walk.motion"
        case .fast:   return "figure.run"
        }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @State private var preferences = UserPreferences.shared
    @State private var showResetConfirmation = false
    private let walkingSpeedTip = WalkingSpeedTip()

    var body: some View {
        NavigationStack {
            Form {
                // MARK: Walking Preferences
                Section {
                    TipView(walkingSpeedTip)
                    walkingSpeedPicker
                    maxWalkStepper
                } header: {
                    Label("Walking", systemImage: "figure.walk")
                } footer: {
                    Text("Walking speed accounts for Charlottesville's hilly terrain. Max walk time limits how far the planner will route you on foot to a bus stop.")
                }

                // MARK: Route Preferences
                Section {
                    NavigationLink {
                        FavoriteRoutesView(preferences: preferences)
                    } label: {
                        HStack {
                            Text("Favorite Routes")
                            Spacer()
                            if preferences.favoriteRouteNames.isEmpty {
                                Text("None")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(preferences.favoriteRouteNames.joined(separator: ", "))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                } header: {
                    Label("Routes", systemImage: "bus.fill")
                } footer: {
                    Text("Favorite routes are prioritized in trip planning when they're a reasonable option.")
                }

                // MARK: Display
                Section {
                    Toggle("Show ML Status Badge", isOn: $preferences.showMLStatus)

                    HStack {
                        Text("Map Refresh")
                        Spacer()
                        Picker("", selection: $preferences.mapRefreshInterval) {
                            Text("5s").tag(5)
                            Text("10s").tag(10)
                            Text("15s").tag(15)
                            Text("30s").tag(30)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 200)
                    }
                } header: {
                    Label("Display", systemImage: "paintbrush")
                } footer: {
                    Text("Faster refresh uses more battery but shows more current bus positions.")
                }

                // MARK: About
                Section {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Build")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Label("About", systemImage: "info.circle")
                }

                // MARK: Reset
                Section {
                    Button(role: .destructive) {
                        showResetConfirmation = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("Reset All Settings")
                            Spacer()
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .confirmationDialog(
                "Reset all settings to defaults?",
                isPresented: $showResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Reset", role: .destructive) {
                    preferences.resetToDefaults()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    // MARK: - Walking Speed Picker

    private var walkingSpeedPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Walking Speed")
                .font(.subheadline)

            Picker("Walking Speed", selection: $preferences.walkingSpeed) {
                ForEach(WalkingSpeed.allCases, id: \.self) { speed in
                    Label {
                        VStack(alignment: .leading) {
                            Text(speed.displayName)
                        }
                    } icon: {
                        Image(systemName: speed.icon)
                    }
                    .tag(speed)
                }
            }
            .pickerStyle(.segmented)

            Text(preferences.walkingSpeed.description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Max Walk Stepper

    private var maxWalkStepper: some View {
        Stepper(value: $preferences.maxWalkingMinutes, in: 5...30, step: 5) {
            HStack {
                Text("Max Walk to Stop")
                Spacer()
                Text("\(preferences.maxWalkingMinutes) min")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

// MARK: - Favorite Routes View

struct FavoriteRoutesView: View {
    let preferences: UserPreferences

    private let allRoutes = ["Orange", "Gold", "Green", "Silver", "Purple"]

    var body: some View {
        List {
            ForEach(allRoutes, id: \.self) { route in
                let isFavorite = preferences.favoriteRouteNames.contains(route)
                Button {
                    if isFavorite {
                        preferences.favoriteRouteNames.removeAll { $0 == route }
                    } else {
                        preferences.favoriteRouteNames.append(route)
                    }
                } label: {
                    HStack {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .foregroundStyle(isFavorite ? .orange : .secondary)

                        Text("\(route) Line")
                            .foregroundStyle(.primary)

                        Spacer()

                        if isFavorite {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
        .navigationTitle("Favorite Routes")
    }
}

#Preview {
    SettingsView()
}
