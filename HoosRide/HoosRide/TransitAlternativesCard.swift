import SwiftUI
import MapKit

/// Shows alternative transit options (CAT, JAUNT, walking) alongside
/// the primary UVA bus recommendation.
///
/// Tapping an alternative opens Apple Maps with transit directions
/// so the user gets full turn-by-turn for that route.
struct TransitAlternativesCard: View {
    let alternatives: [TransitAlternative]
    let uvaBusMinutes: Int?
    let destination: CLLocationCoordinate2D
    let origin: CLLocationCoordinate2D

    /// Only show transit alternatives (skip pure walking — that's already in the trip).
    private var transitAlternatives: [TransitAlternative] {
        alternatives.filter { $0.provider != .walking }
    }

    /// Best walking option for comparison.
    private var walkingAlternative: TransitAlternative? {
        alternatives.first { $0.provider == .walking }
    }

    var body: some View {
        if transitAlternatives.isEmpty && walkingAlternative == nil { return AnyView(EmptyView()) }

        return AnyView(
            VStack(alignment: .leading, spacing: 12) {
                // Header
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.caption.bold())
                        .foregroundStyle(.teal)
                    Text("Other Transit Options")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("via Apple Maps")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                // Transit alternatives
                ForEach(transitAlternatives.prefix(3)) { alt in
                    TransitAlternativeRow(
                        alternative: alt,
                        uvaBusMinutes: uvaBusMinutes
                    ) {
                        openInAppleMaps(alternative: alt)
                    }
                }

                // Walking baseline (collapsed)
                if let walk = walkingAlternative {
                    HStack(spacing: 8) {
                        Image(systemName: "figure.walk")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Walking: \(walk.totalMinutes) min")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let uvaBus = uvaBusMinutes, walk.totalMinutes < uvaBus {
                            fasterBadge(savedMinutes: uvaBus - walk.totalMinutes)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding()
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16))
        )
    }

    private func fasterBadge(savedMinutes: Int) -> some View {
        Text("\(savedMinutes) min faster")
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.green, in: Capsule())
    }

    private func openInAppleMaps(alternative: TransitAlternative) {
        let source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        source.name = "Current Location"

        let dest = MKMapItem(placemark: MKPlacemark(coordinate: destination))

        let launchOptions: [String: Any] = [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeTransit
        ]

        MKMapItem.openMaps(
            with: [source, dest],
            launchOptions: launchOptions
        )
    }
}

// MARK: - Single Alternative Row

struct TransitAlternativeRow: View {
    let alternative: TransitAlternative
    let uvaBusMinutes: Int?
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                // Provider icon
                Image(systemName: alternative.provider.icon)
                    .font(.title3)
                    .foregroundStyle(providerColor)
                    .frame(width: 32)

                VStack(alignment: .leading, spacing: 4) {
                    // Line name + time
                    HStack(spacing: 6) {
                        Text(alternative.summary)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)

                        if alternative.isFasterThanUVABus,
                           let uvaBus = uvaBusMinutes {
                            let saved = uvaBus - alternative.totalMinutes
                            Text("\(saved) min faster")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.green, in: Capsule())
                        }
                    }

                    // Segment breakdown
                    if !alternative.segmentSummary.isEmpty {
                        Text(alternative.segmentSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Arrival time
                    if let arrival = alternative.arrivalTimeString {
                        Text("Arrives ~\(arrival)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                // Open in Maps arrow
                Image(systemName: "arrow.up.right.square")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(
                alternative.isFasterThanUVABus
                    ? providerColor.opacity(0.08)
                    : Color.clear
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        alternative.isFasterThanUVABus ? providerColor.opacity(0.3) : Color.clear,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(alternative.summary). \(alternative.isFasterThanUVABus ? "Faster than UVA bus." : "")")
        .accessibilityHint("Opens in Apple Maps for transit directions")
    }

    private var providerColor: Color {
        switch alternative.provider.tintColor {
        case "blue":   return .blue
        case "purple": return .purple
        case "orange": return .orange
        case "green":  return .green
        case "teal":   return .teal
        default:       return .secondary
        }
    }
}
