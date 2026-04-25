import ActivityKit
import SwiftUI
import WidgetKit

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Live Activity Configuration
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct HoosRideLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HoosRideActivityAttributes.self) { context in
            LockScreenBanner(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                // ── Expanded regions ──
                DynamicIslandExpandedRegion(.leading) {
                    DIExpandedLeading(context: context)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    DIExpandedTrailing(context: context)
                }
                DynamicIslandExpandedRegion(.center) {
                    DIExpandedCenter(context: context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    DIExpandedBottom(context: context)
                }
            } compactLeading: {
                // Phase icon in route color
                Image(systemName: context.state.phase.sfSymbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(hexColor(context.attributes.routeColorHex))
                    .symbolEffect(.pulse, isActive: context.state.phase == .alighting)
            } compactTrailing: {
                // Countdown
                if context.state.phase == .alighting {
                    Text("EXIT")
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                } else {
                    Text("\(context.state.etaMinutes)m")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(hexColor(context.attributes.routeColorHex))
                }
            } minimal: {
                ZStack {
                    Circle()
                        .strokeBorder(hexColor(context.attributes.routeColorHex), lineWidth: 2)
                    Text("\(context.state.etaMinutes)")
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                }
            }
            .keylineTint(hexColor(context.attributes.routeColorHex))
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Lock Screen Banner
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

private struct LockScreenBanner: View {
    let context: ActivityViewContext<HoosRideActivityAttributes>
    private var color: Color { hexColor(context.attributes.routeColorHex) }
    private var state: HoosRideActivityAttributes.ContentState { context.state }
    private var attrs: HoosRideActivityAttributes { context.attributes }

    var body: some View {
        VStack(spacing: 0) {
            // ── Top colored bar with route badge + phase label ──
            HStack(spacing: 10) {
                // Route badge
                HStack(spacing: 4) {
                    Image(systemName: "bus.fill")
                        .font(.caption2.weight(.bold))
                    Text(attrs.routeName)
                        .font(.caption.weight(.heavy))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(color, in: Capsule())

                // Phase label
                Text(state.phase.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color)

                Spacer()

                // Stale indicator
                if state.isDataStale {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                }

                // Confidence dots
                ConfidenceDots(confidence: state.confidence, tint: color)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            // ── Phase-specific content ──
            Group {
                switch state.phase {
                case .walking:
                    WalkingContent(state: state, attrs: attrs, color: color)
                case .waiting:
                    WaitingContent(state: state, attrs: attrs, color: color)
                case .riding:
                    RidingContent(state: state, attrs: attrs, color: color)
                case .alighting:
                    AlightingContent(state: state, attrs: attrs, color: color)
                case .arriving:
                    ArrivingContent(state: state, attrs: attrs, color: color)
                case .arrived:
                    ArrivedContent(attrs: attrs, color: color)
                }
            }
            .padding(.horizontal, 16)

            // ── Progress bar ──
            TripProgressRail(
                phase: state.phase,
                progress: state.progressFraction,
                color: color
            )
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .background {
            // Gradient background tinted to route color
            LinearGradient(
                colors: [color.opacity(0.08), .clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .background(.ultraThinMaterial)
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Phase-Specific Lock Screen Content
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

private struct WalkingContent: View {
    let state: HoosRideActivityAttributes.ContentState
    let attrs: HoosRideActivityAttributes
    let color: Color

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Head to **\(attrs.boardStopName)**")
                    .font(.subheadline)
                Text("Bus arrives in \(state.busArrivesInMinutes) min")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ETACircle(minutes: state.etaMinutes, color: color)
        }
    }
}

private struct WaitingContent: View {
    let state: HoosRideActivityAttributes.ContentState
    let attrs: HoosRideActivityAttributes
    let color: Color

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("**\(attrs.routeName)** arriving in")
                    Text("**\(state.busArrivesInMinutes) min**")
                        .foregroundStyle(state.busArrivesInMinutes <= 2 ? .green : color)
                }
                .font(.subheadline)

                HStack(spacing: 4) {
                    Text("at \(attrs.boardStopName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if state.activeBusCount > 1 {
                        Text("• \(state.activeBusCount) buses active")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            }
            Spacer()
            ETACircle(minutes: state.etaMinutes, color: color)
        }
    }
}

private struct RidingContent: View {
    let state: HoosRideActivityAttributes.ContentState
    let attrs: HoosRideActivityAttributes
    let color: Color

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Exit at **\(attrs.exitStopName)**")
                    .font(.subheadline)
                HStack(spacing: 8) {
                    if state.stopsRemaining > 0 {
                        Label("\(state.stopsRemaining) stops", systemImage: "mappin.circle")
                    }
                    Label("\(state.etaMinutes) min", systemImage: "clock")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            // Stops-remaining ring
            StopsRemainingRing(
                remaining: state.stopsRemaining,
                color: color
            )
        }
    }
}

private struct AlightingContent: View {
    let state: HoosRideActivityAttributes.ContentState
    let attrs: HoosRideActivityAttributes
    let color: Color

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "bell.fill")
                        .foregroundStyle(.red)
                        .symbolEffect(.bounce, options: .repeating)
                    Text("Get off at **\(attrs.exitStopName)**")
                        .font(.subheadline)
                }
                Text("Your stop is next!")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
            }
            Spacer()
            Image(systemName: "arrow.down.right.circle.fill")
                .font(.title)
                .foregroundStyle(.red)
                .symbolEffect(.pulse, options: .repeating)
        }
    }
}

private struct ArrivingContent: View {
    let state: HoosRideActivityAttributes.ContentState
    let attrs: HoosRideActivityAttributes
    let color: Color

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Walk to **\(attrs.destinationName)**")
                    .font(.subheadline)
                Text("\(state.etaMinutes) min remaining")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ETACircle(minutes: state.etaMinutes, color: color)
        }
    }
}

private struct ArrivedContent: View {
    let attrs: HoosRideActivityAttributes
    let color: Color

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Arrived at **\(attrs.destinationName)**")
                        .font(.subheadline)
                }
                Text("Trip complete!")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "flag.checkered.circle.fill")
                .font(.title)
                .foregroundStyle(color)
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Dynamic Island Expanded Regions
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

private struct DIExpandedLeading: View {
    let context: ActivityViewContext<HoosRideActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "bus.fill")
                    .font(.caption2)
                Text(context.attributes.routeName)
                    .font(.caption.bold())
            }
            .foregroundStyle(hexColor(context.attributes.routeColorHex))

            Text(context.state.phase.shortLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct DIExpandedTrailing: View {
    let context: ActivityViewContext<HoosRideActivityAttributes>

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if context.state.phase == .alighting {
                Text("EXIT NOW")
                    .font(.caption.bold())
                    .foregroundStyle(.red)
            } else {
                Text("\(context.state.etaMinutes)")
                    .font(.title3.bold())
                    .monospacedDigit()
                Text("min")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct DIExpandedCenter: View {
    let context: ActivityViewContext<HoosRideActivityAttributes>

    var body: some View {
        switch context.state.phase {
        case .walking, .waiting:
            Text("→ \(context.attributes.boardStopName)")
                .font(.caption.weight(.medium))
                .lineLimit(1)
        case .riding, .alighting:
            Text("Exit: \(context.attributes.exitStopName)")
                .font(.caption.weight(.medium))
                .lineLimit(1)
        case .arriving:
            Text("→ \(context.attributes.destinationName)")
                .font(.caption.weight(.medium))
                .lineLimit(1)
        case .arrived:
            Text("✓ \(context.attributes.destinationName)")
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
    }
}

private struct DIExpandedBottom: View {
    let context: ActivityViewContext<HoosRideActivityAttributes>

    var body: some View {
        VStack(spacing: 6) {
            // Progress rail
            GeometryReader { geo in
                let w = geo.size.width
                let frac = context.state.progressFraction
                let color = hexColor(context.attributes.routeColorHex)

                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(color).frame(width: max(8, w * frac))

                    // Current position indicator
                    Circle()
                        .fill(.white)
                        .frame(width: 10, height: 10)
                        .shadow(color: color.opacity(0.5), radius: 3)
                        .offset(x: max(0, min(w - 10, w * frac - 5)))
                }
            }
            .frame(height: 6)

            // Stop labels
            HStack {
                // Phase-specific info
                switch context.state.phase {
                case .waiting:
                    if context.state.busArrivesInMinutes > 0 {
                        Label("Bus in \(context.state.busArrivesInMinutes)m", systemImage: "bus")
                            .font(.caption2)
                            .foregroundStyle(context.state.busArrivesInMinutes <= 2 ? .green : .secondary)
                    }
                case .riding:
                    if context.state.stopsRemaining > 0 {
                        Label("\(context.state.stopsRemaining) stops left", systemImage: "mappin.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                default:
                    EmptyView()
                }

                Spacer()

                Label(context.attributes.destinationName, systemImage: "flag.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Reusable Components
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

/// Circular ETA badge with route color ring.
private struct ETACircle: View {
    let minutes: Int
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(color, lineWidth: 3)
                .frame(width: 48, height: 48)
            VStack(spacing: -2) {
                Text("\(minutes)")
                    .font(.title3.bold())
                    .monospacedDigit()
                Text("min")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Ring showing stops remaining (fills counterclockwise as stops decrease).
private struct StopsRemainingRing: View {
    let remaining: Int
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(color.opacity(0.2), lineWidth: 3)
                .frame(width: 48, height: 48)
            Circle()
                .trim(from: 0, to: remaining > 0 ? 1.0 : 0)
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 48, height: 48)
                .rotationEffect(.degrees(-90))
            VStack(spacing: -2) {
                Text("\(remaining)")
                    .font(.title3.bold())
                    .monospacedDigit()
                Text("stops")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Confidence indicator dots (1-3 dots filled based on confidence level).
private struct ConfidenceDots: View {
    let confidence: Double
    let tint: Color

    private var filledDots: Int {
        if confidence >= 0.8 { return 3 }
        if confidence >= 0.5 { return 2 }
        return 1
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(i < filledDots ? tint : tint.opacity(0.2))
                    .frame(width: 5, height: 5)
            }
        }
    }
}

/// Multi-phase progress rail with labeled stops.
private struct TripProgressRail: View {
    let phase: HoosRideActivityAttributes.TripPhase
    let progress: Double
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            // Rail with dots at phase transitions
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    // Background rail
                    Capsule().fill(.quaternary)

                    // Filled progress
                    Capsule().fill(
                        phase == .alighting
                            ? LinearGradient(colors: [color, .red], startPoint: .leading, endPoint: .trailing)
                            : LinearGradient(colors: [color, color], startPoint: .leading, endPoint: .trailing)
                    )
                    .frame(width: max(8, w * progress))

                    // Phase milestone dots
                    ForEach(phaseDots, id: \.position) { dot in
                        Circle()
                            .fill(progress >= dot.position ? color : Color(.systemGray4))
                            .frame(width: 8, height: 8)
                            .overlay {
                                if progress >= dot.position {
                                    Circle().stroke(.white, lineWidth: 1.5)
                                }
                            }
                            .offset(x: w * dot.position - 4)
                    }

                    // Current position indicator
                    Circle()
                        .fill(.white)
                        .frame(width: 12, height: 12)
                        .shadow(color: color.opacity(0.6), radius: 4)
                        .offset(x: max(0, min(w - 12, w * progress - 6)))
                }
            }
            .frame(height: 8)

            // Phase labels below the rail
            HStack {
                Image(systemName: "figure.walk")
                    .font(.system(size: 8))
                    .foregroundStyle(phase == .walking ? color : .secondary)
                Spacer()
                Image(systemName: "clock")
                    .font(.system(size: 8))
                    .foregroundStyle(phase == .waiting ? color : .secondary)
                Spacer()
                Image(systemName: "bus.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(phase == .riding ? color : .secondary)
                Spacer()
                Image(systemName: "flag.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(phase == .arriving || phase == .arrived ? color : .secondary)
            }
            .padding(.horizontal, 2)
        }
    }

    private var phaseDots: [(position: Double, phase: String)] {
        [
            (0.20, "walk"),
            (0.35, "wait"),
            (0.85, "ride"),
        ]
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - TripPhase UI Helpers
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

extension HoosRideActivityAttributes.TripPhase {
    var sfSymbol: String {
        switch self {
        case .walking:   return "figure.walk"
        case .waiting:   return "clock.badge"
        case .riding:    return "bus.fill"
        case .alighting: return "bell.badge.fill"
        case .arriving:  return "flag.fill"
        case .arrived:   return "checkmark.circle.fill"
        }
    }

    var label: String {
        switch self {
        case .walking:   return "WALKING TO STOP"
        case .waiting:   return "WAITING FOR BUS"
        case .riding:    return "ON THE BUS"
        case .alighting: return "GET OFF SOON"
        case .arriving:  return "ALMOST THERE"
        case .arrived:   return "ARRIVED"
        }
    }

    var shortLabel: String {
        switch self {
        case .walking:   return "Walking"
        case .waiting:   return "Waiting"
        case .riding:    return "Riding"
        case .alighting: return "Exit next!"
        case .arriving:  return "Walking"
        case .arrived:   return "Done"
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Hex Color Helper
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

private func hexColor(_ hex: String) -> Color {
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var int: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&int)
    let r = Double((int >> 16) & 0xFF) / 255
    let g = Double((int >> 8) & 0xFF) / 255
    let b = Double(int & 0xFF) / 255
    return Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Previews
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

private let previewAttrs = HoosRideActivityAttributes(
    tripID: "preview",
    startedAt: Date(),
    destinationName: "Rice Hall",
    routeName: "Orange",
    routeColorHex: "ff7300",
    boardStopName: "Central Grounds",
    exitStopName: "Rice Hall / Olsson",
    totalMinutes: 18,
    walkToStopMinutes: 4,
    rideMinutes: 10
)

#Preview("Walking", as: .content, using: previewAttrs) {
    HoosRideLiveActivity()
} contentStates: {
    HoosRideActivityAttributes.ContentState(
        phase: .walking, etaMinutes: 18, busArrivesInMinutes: 6,
        stopsRemaining: 8, nextStopName: "Central Grounds",
        progressFraction: 0.1, activeBusCount: 2, confidence: 0.8, isDataStale: false
    )
}

#Preview("Waiting", as: .content, using: previewAttrs) {
    HoosRideLiveActivity()
} contentStates: {
    HoosRideActivityAttributes.ContentState(
        phase: .waiting, etaMinutes: 14, busArrivesInMinutes: 3,
        stopsRemaining: 8, nextStopName: "Central Grounds",
        progressFraction: 0.25, activeBusCount: 2, confidence: 0.85, isDataStale: false
    )
}

#Preview("Riding", as: .content, using: previewAttrs) {
    HoosRideLiveActivity()
} contentStates: {
    HoosRideActivityAttributes.ContentState(
        phase: .riding, etaMinutes: 8, busArrivesInMinutes: 0,
        stopsRemaining: 4, nextStopName: "Observatory Hill",
        progressFraction: 0.55, activeBusCount: 2, confidence: 0.9, isDataStale: false
    )
}

#Preview("Get Off!", as: .content, using: previewAttrs) {
    HoosRideLiveActivity()
} contentStates: {
    HoosRideActivityAttributes.ContentState(
        phase: .alighting, etaMinutes: 3, busArrivesInMinutes: 0,
        stopsRemaining: 1, nextStopName: "Rice Hall / Olsson",
        progressFraction: 0.85, activeBusCount: 2, confidence: 0.92, isDataStale: false
    )
}

#Preview("Arriving", as: .content, using: previewAttrs) {
    HoosRideLiveActivity()
} contentStates: {
    HoosRideActivityAttributes.ContentState(
        phase: .arriving, etaMinutes: 2, busArrivesInMinutes: 0,
        stopsRemaining: 0, nextStopName: "",
        progressFraction: 0.92, activeBusCount: 0, confidence: 0.95, isDataStale: false
    )
}

#Preview("Arrived", as: .content, using: previewAttrs) {
    HoosRideLiveActivity()
} contentStates: {
    HoosRideActivityAttributes.ContentState(
        phase: .arrived, etaMinutes: 0, busArrivesInMinutes: 0,
        stopsRemaining: 0, nextStopName: "",
        progressFraction: 1.0, activeBusCount: 0, confidence: 1.0, isDataStale: false
    )
}

#Preview("Stale Data", as: .content, using: previewAttrs) {
    HoosRideLiveActivity()
} contentStates: {
    HoosRideActivityAttributes.ContentState(
        phase: .riding, etaMinutes: 8, busArrivesInMinutes: 0,
        stopsRemaining: 4, nextStopName: "Observatory Hill",
        progressFraction: 0.55, activeBusCount: 0, confidence: 0.3, isDataStale: true
    )
}

#Preview("Gold Line", as: .content, using: HoosRideActivityAttributes(
    tripID: "gold-preview",
    startedAt: Date(),
    destinationName: "Barracks Road",
    routeName: "Gold",
    routeColorHex: "ffc107",
    boardStopName: "Brandon Ave",
    exitStopName: "Barracks Rd Shopping Ctr",
    totalMinutes: 14,
    walkToStopMinutes: 3,
    rideMinutes: 8
)) {
    HoosRideLiveActivity()
} contentStates: {
    HoosRideActivityAttributes.ContentState(
        phase: .waiting, etaMinutes: 11, busArrivesInMinutes: 2,
        stopsRemaining: 6, nextStopName: "Brandon Ave",
        progressFraction: 0.28, activeBusCount: 3, confidence: 0.88, isDataStale: false
    )
}
