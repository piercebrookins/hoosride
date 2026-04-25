import SwiftUI

struct TripStepRow: View {
    let step: TripStep

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbolName)
                .font(.headline)
                .foregroundStyle(iconColor)
                .frame(width: 36, height: 36)
                .background(iconColor.opacity(0.14), in: Circle())

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(step.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 12)
                    if step.durationMinutes > 0 {
                        Text("\(step.durationMinutes) min")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(step.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let lineName: String = step.lineName {
                    Label(lineName, systemImage: "bus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(iconColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(iconColor.opacity(0.12), in: Capsule())
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var symbolName: String {
        switch step.kind {
        case .walk:
            return "figure.walk"
        case .ride:
            return "bus.fill"
        case .transfer:
            return "clock.badge"
        case .arrival:
            return "flag.checkered"
        }
    }

    private var iconColor: Color {
        switch step.kind {
        case .walk:
            return .blue
        case .ride:
            return .orange
        case .transfer:
            return .indigo
        case .arrival:
            return .green
        }
    }
}
