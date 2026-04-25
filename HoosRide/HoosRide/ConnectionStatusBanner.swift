import SwiftUI

/// A persistent banner that shows the current data connection state.
/// Replaces the old stale-data overlay with a richer, more informative design.
struct ConnectionStatusBanner: View {
    let state: DataConnectionState
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: state.statusIcon)
                .font(.caption.bold())
                .symbolEffect(.pulse, isActive: state == .loading)

            Text(state.statusText)
                .font(.caption)
                .lineLimit(1)

            Spacer()

            if state.isOffline {
                Button(action: onRetry) {
                    Text("Retry")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.2))
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(state.bannerColor.opacity(0.9))
        .foregroundStyle(state == .stale(lastUpdate: .distantPast) ? .black : .white)
        .foregroundStyle(bannerTextColor)
    }

    private var bannerTextColor: Color {
        switch state {
        case .stale: return .black
        case .live: return .white
        case .offline: return .white
        case .loading: return .white
        }
    }
}

#Preview("Live") {
    VStack {
        ConnectionStatusBanner(state: .live) {}
        ConnectionStatusBanner(state: .stale(lastUpdate: Date().addingTimeInterval(-45))) {}
        ConnectionStatusBanner(state: .offline(lastUpdate: Date().addingTimeInterval(-120))) {}
        ConnectionStatusBanner(state: .loading) {}
    }
    .padding()
}
