import SwiftUI

/// Shows why a particular route was chosen and key trip metadata.
/// Displayed at the top of trip results to build user trust.
struct RouteExplanationBadge: View {
    let trip: PlannedTrip

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Primary explanation
            HStack(spacing: 8) {
                Image(systemName: trip.choiceReason.icon)
                    .font(.caption.bold())
                    .foregroundStyle(reasonColor)

                Text(trip.choiceReason.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Metadata row
            HStack(spacing: 12) {
                // Active buses
                if let busCount = trip.activeBusCount {
                    Label("\(busCount) bus\(busCount == 1 ? "" : "es") active", systemImage: "bus.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                // Confidence indicator
                HStack(spacing: 4) {
                    confidenceDots
                    Text(confidenceLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(reasonColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var reasonColor: Color {
        switch trip.choiceReason {
        case .fastestTrip: return .blue
        case .userPreferred: return .purple
        case .exactStopMatch: return .green
        case .walkingFaster: return .orange
        case .noBusesAvailable: return .red
        case .externalTransitFaster: return .teal
        }
    }

    private var confidenceLabel: String {
        if trip.etaConfidence > 0.8 { return "High confidence" }
        if trip.etaConfidence > 0.5 { return "Moderate confidence" }
        return "Low confidence"
    }

    @ViewBuilder
    private var confidenceDots: some View {
        HStack(spacing: 2) {
            Circle().fill(trip.etaConfidence > 0.3 ? .green : .gray.opacity(0.3))
                .frame(width: 5, height: 5)
            Circle().fill(trip.etaConfidence > 0.6 ? .green : .gray.opacity(0.3))
                .frame(width: 5, height: 5)
            Circle().fill(trip.etaConfidence > 0.8 ? .green : .gray.opacity(0.3))
                .frame(width: 5, height: 5)
        }
    }
}
