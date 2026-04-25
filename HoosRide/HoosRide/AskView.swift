import SwiftUI
import CoreLocation
import FoundationModels
import os.log

// MARK: - Chat Message

/// A single message in the Ask HoosRide conversation.
struct ChatMessage: Identifiable {
    let id = UUID()
    let role: Role
    let text: String
    let trip: PlannedTrip?
    let timestamp = Date()

    enum Role { case user, assistant, error }

    static func user(_ text: String) -> Self {
        .init(role: .user, text: text, trip: nil)
    }
    static func assistant(_ text: String, trip: PlannedTrip? = nil) -> Self {
        .init(role: .assistant, text: text, trip: trip)
    }
    static func error(_ text: String) -> Self {
        .init(role: .error, text: text, trip: nil)
    }
}

// MARK: - View Model

@available(iOS 26.0, *)
@MainActor
@Observable
final class AskViewModel {

    // Public state
    var messages: [ChatMessage] = []
    var inputText = ""
    var isProcessing = false
    var modelAvailability: String?

    // Transit data (loaded once)
    private var availableRoutes: [TranslocRoute] = []
    private var stops: [TranslocStop] = []
    private var vehicles: [TranslocVehicle] = []
    private var isDataLoaded = false

    // Dependencies
    private let parser = TripIntentParser()
    private let locationManager = LocationManager.shared
    private let transloc = TranslocService.shared
    private let geocoder = GeocodingService()
    private let mlPredictor = MLArrivalPredictor()
    private let logger = Logger(subsystem: "app.hoosride", category: "Ask")

    // MARK: - Lifecycle

    func onAppear() async {
        checkModelAvailability()
        await loadTransitDataIfNeeded()
    }

    // MARK: - Model Availability

    private func checkModelAvailability() {
        let availability = SystemLanguageModel.default.availability
        switch availability {
        case .available:
            modelAvailability = nil
        case .unavailable(.deviceNotEligible):
            modelAvailability = "This device doesn't support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled):
            modelAvailability = "Enable Apple Intelligence in Settings → Apple Intelligence & Siri."
        case .unavailable(.modelNotReady):
            modelAvailability = "Apple Intelligence is still setting up. Try again shortly."
        @unknown default:
            modelAvailability = "Apple Intelligence is not available right now."
        }
    }

    // MARK: - Transit Data

    private func loadTransitDataIfNeeded() async {
        guard !isDataLoaded else { return }

        let masterLoader = MasterDataLoader.shared
        let masterRoutes = await masterLoader.loadRoutes()

        do {
            let result = try await transloc.fetchRoutesAndStops()
            let merged = TransitDataMerger.mergeRoutes(
                apiRoutes: result.routes, masterRoutes: masterRoutes
            )
            if merged.isEmpty {
                availableRoutes = masterRoutes.map { $0.toTranslocRoute() }
                stops = (await masterLoader.loadStops()).map { $0.toTranslocStop() }
            } else {
                availableRoutes = merged
                stops = TransitDataMerger.mergeStops(
                    apiStops: result.stops, masterRoutes: masterRoutes
                )
            }
        } catch {
            logger.warning("API failed, using master data: \(error.localizedDescription)")
            availableRoutes = masterRoutes.map { $0.toTranslocRoute() }
            stops = (await masterLoader.loadStops()).map { $0.toTranslocStop() }
        }

        do {
            let activeIds = availableRoutes.filter(\.isActive).map(\.id)
            if !activeIds.isEmpty {
                vehicles = try await transloc.fetchVehicles(
                    agencyId: TranslocService.uvaAgencyId, routeIds: activeIds
                )
            }
        } catch {
            logger.warning("Could not load vehicles: \(error.localizedDescription)")
        }

        isDataLoaded = true
    }

    // MARK: - Sending Messages

    func send() async {
        let query = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isProcessing else { return }

        messages.append(.user(query))
        inputText = ""
        isProcessing = true
        defer { isProcessing = false }

        do {
            let intent = try await parser.parse(query)
            logger.info("Parsed → dest='\(intent.destination)' origin='\(intent.origin ?? "-")' route='\(intent.preferredRoute ?? "-")'")

            // Resolve destination (known places → stop names → geocoder)
            guard let destination = await resolveDestination(intent.destination) else {
                messages.append(.assistant(
                    "I couldn't find **\(intent.destination)** near UVA. "
                    + "Try a more specific name like \"Rice Hall\" or \"UVA Hospital\"."
                ))
                return
            }

            let origin = resolveOrigin(intent.origin)

            // Plan trip through the existing RoutingEngine
            let snapshot = TransitSnapshotBuilder.build(
                stops: stops, routes: availableRoutes, vehicles: vehicles
            )
            let engine = RoutingEngine(
                mlPredictor: mlPredictor,
                walkingSpeed: UserPreferences.shared.walkingSpeed,
                maxWalkingMinutes: UserPreferences.shared.maxWalkingMinutes
            )
            let trip = engine.planTrip(request: RoutingRequest(
                origin: origin,
                destination: destination,
                snapshot: snapshot,
                preferredRouteName: intent.preferredRoute
            ))

            let response = buildResponse(
                intent: intent, destination: destination, trip: trip
            )
            messages.append(.assistant(response, trip: trip))

            // Haptic
            UINotificationFeedbackGenerator().notificationOccurred(.success)

        } catch {
            logger.error("Ask failed: \(error.localizedDescription)")
            messages.append(.error(
                "Hmm, I couldn't figure that one out. "
                + "Try something like \"How do I get to Rice Hall?\""
            ))
        }
    }

    func sendSuggestion(_ text: String) {
        inputText = text
        Task { await send() }
    }

    func clearChat() {
        messages.removeAll()
        parser.reset()
    }

    // MARK: - Resolution Helpers

    private func resolveDestination(_ name: String) async -> PlaceResult? {
        // 1) Known UVA destinations (instant, no network)
        if let known = UVADestinations.search(query: name).first {
            return PlaceResult(
                name: known.name, subtitle: known.subtitle,
                coordinate: known.coordinate, matchedStopID: known.nearestStopID
            )
        }

        // 2) Transit stop name fuzzy match
        if let stop = DestinationResolver.matchedStopDestination(for: name, stops: stops) {
            return stop
        }

        // 3) Fallback: Apple geocoder
        if let place = try? await geocoder.geocodeDestination(name) {
            return place
        }

        return nil
    }

    private func resolveOrigin(_ name: String?) -> CLLocationCoordinate2D {
        guard let name, !name.isEmpty else {
            return locationManager.effectiveLocation.coordinate
        }

        if let known = UVADestinations.search(query: name).first {
            return known.coordinate
        }
        let lowered = name.lowercased()
        if let stop = stops.first(where: { $0.name.lowercased().contains(lowered) }) {
            return stop.coordinate
        }

        return locationManager.effectiveLocation.coordinate
    }

    // MARK: - Response Formatting

    private func buildResponse(
        intent: TripIntent, destination: PlaceResult, trip: PlannedTrip
    ) -> String {
        var parts: [String] = []

        parts.append("🎯 \(intent.summary)")

        let dest = destination.subtitle.isEmpty
            ? "**\(destination.name)**"
            : "**\(destination.name)** — \(destination.subtitle)"
        parts.append(dest)

        if let arriveBy = intent.arriveByTime, !arriveBy.isEmpty {
            let leaveBy = leaveByTime(arriveBy: arriveBy, tripMinutes: trip.totalMinutes)
            parts.append("⏰ To arrive by \(arriveBy), leave by **\(leaveBy)**")
        }

        return parts.joined(separator: "\n\n")
    }

    private func leaveByTime(arriveBy: String, tripMinutes: Int) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        guard let arrival = fmt.date(from: arriveBy) else { return "soon" }
        return fmt.string(from: arrival.addingTimeInterval(-Double(tripMinutes) * 60))
    }
}

// MARK: - Suggested Questions

private let suggestedQuestions: [String] = [
    "How do I get to Rice Hall?",
    "What bus goes past the hospital?",
    "I need to be at Thornton by 3pm",
    "Get me from Lambeth to the Rotunda",
    "Fastest way to Scott Stadium?",
    "How do I get to Newcomb Hall?",
]

// MARK: - Ask View (public entry point)

/// Natural language trip planning powered by Apple Intelligence.
///
/// Wraps the real implementation in an availability check so the rest
/// of the app compiles and runs on older iOS versions.
struct AskView: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            AskContentView()
        } else {
            NavigationStack {
                ContentUnavailableView(
                    "Requires iOS 26",
                    systemImage: "brain",
                    description: Text("Natural language trip planning needs Apple Intelligence on iOS 26+.")
                )
                .navigationTitle("Ask")
            }
        }
    }
}

// MARK: - Ask Content View (iOS 26+)

@available(iOS 26.0, *)
private struct AskContentView: View {
    @State private var viewModel = AskViewModel()
    @FocusState private var isInputFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messageList
                Divider()
                inputBar
            }
            .navigationTitle("Ask HoosRide")
            .toolbar {
                if !viewModel.messages.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear", systemImage: "trash") {
                            viewModel.clearChat()
                        }
                    }
                }
            }
            .task { await viewModel.onAppear() }
        }
    }

    // MARK: - Message List

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 16) {
                    if let notice = viewModel.modelAvailability {
                        unavailableBanner(notice)
                    } else if viewModel.messages.isEmpty {
                        welcomeSection
                    }

                    ForEach(viewModel.messages) { message in
                        messageBubble(message).id(message.id)
                    }

                    if viewModel.isProcessing {
                        thinkingIndicator
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: viewModel.messages.count) {
                if let last = viewModel.messages.last {
                    withAnimation(.easeOut(duration: 0.25)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    // MARK: - Welcome

    private var welcomeSection: some View {
        VStack(spacing: 20) {
            Image(systemName: "apple.intelligence")
                .font(.system(size: 52))
                .foregroundStyle(.orange.gradient)
                .padding(.top, 40)

            Text("Ask me anything about\nUVA transit")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)

            Text("Powered by Apple Intelligence · 100 % on-device")
                .font(.caption)
                .foregroundStyle(.secondary)

            suggestedQuestionsGrid
        }
    }

    private var suggestedQuestionsGrid: some View {
        FlowLayout(spacing: 8) {
            ForEach(suggestedQuestions, id: \.self) { question in
                Button {
                    viewModel.sendSuggestion(question)
                } label: {
                    Text(question)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.orange.opacity(0.12), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.horizontal)
    }

    // MARK: - Message Bubbles

    @ViewBuilder
    private func messageBubble(_ message: ChatMessage) -> some View {
        switch message.role {
        case .user:
            userBubble(message.text)
        case .assistant:
            assistantBubble(message)
        case .error:
            errorBubble(message.text)
        }
    }

    private func userBubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 60)
            Text(text)
                .padding(14)
                .background(.orange, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .foregroundStyle(.white)
        }
    }

    private func assistantBubble(_ message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "apple.intelligence")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(width: 28, height: 28)
                    .background(.orange.opacity(0.14), in: Circle())

                Text(LocalizedStringKey(message.text))
                    .font(.body)
            }

            if let trip = message.trip {
                tripCard(trip)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func errorBubble(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Trip Card

    private func tripCard(_ trip: PlannedTrip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("\(trip.totalMinutes) min total", systemImage: "clock.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Spacer()
                Image(systemName: trip.choiceReason.icon)
                    .foregroundStyle(.secondary)
            }

            Divider()

            ForEach(trip.steps) { step in
                TripStepRow(step: step)
            }
        }
        .padding(16)
        .background(
            Color(.tertiarySystemBackground),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    // MARK: - Thinking Indicator

    private var thinkingIndicator: some View {
        HStack(spacing: 10) {
            Image(systemName: "apple.intelligence")
                .font(.caption)
                .foregroundStyle(.orange)
                .frame(width: 28, height: 28)
                .background(.orange.opacity(0.14), in: Circle())
                .symbolEffect(.pulse, isActive: true)

            Text("Thinking…")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer()
        }
    }

    // MARK: - Unavailable Banner

    private func unavailableBanner(_ notice: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "apple.intelligence")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)

            Text(notice)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    // MARK: - Input Bar

    private var inputBar: some View {
        HStack(spacing: 12) {
            TextField("Ask about transit…", text: $viewModel.inputText, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($isInputFocused)
                .submitLabel(.send)
                .onSubmit { Task { await viewModel.send() } }

            Button {
                Task { await viewModel.send() }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(canSend ? .orange : .gray)
            }
            .disabled(!canSend)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var canSend: Bool {
        !viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && !viewModel.isProcessing
        && viewModel.modelAvailability == nil
    }
}

#Preview {
    AskView()
}
