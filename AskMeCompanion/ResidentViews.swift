import SwiftUI
import UIKit

struct ResidentRootView: View {
    @Bindable var model: AppModel
    @State private var speech = SpeechController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            ResidentCompanionHeader(
                residentName: model.snapshot?.displayName ?? "Resident",
                status: residentHeaderStatus
            )
            .fixedSize(horizontal: false, vertical: true)

            Group {
                switch model.residentState {
                case .idle:
                    CalmStartView(model: model, speech: speech)
                case .followUp:
                    FollowUpConversationView(model: model, speech: speech)
                case .capturing:
                    ListeningView(model: model, speech: speech, isResolving: false)
                case .resolving(let question):
                    ListeningView(model: model, speech: speech, displayedQuestion: question, isResolving: true)
                case .answer(let decision):
                    ConfirmedAnswerView(model: model, speech: speech, decision: decision)
                case .conversation(let response):
                    ConversationResponseView(model: model, speech: speech, response: response)
                case .today:
                    TodayTimelineView(model: model)
                case .waiting(let request):
                    SupportStatusView(model: model, request: request)
                case .failure(let failure):
                    ResidentFailureView(model: model, failure: failure)
                }
            }
        }
        .tint(CompanionDesign.residentBrand)
        .onChange(of: speech.transcript) { _, transcript in
            model.updateTranscript(transcript)
        }
        .onChange(of: speech.hasDetectedVoice) { _, hasDetectedVoice in
            if hasDetectedVoice {
                model.beginCapturing()
            }
        }
        .onChange(of: speech.state) { _, state in
            if case .unavailable = state,
               model.residentState == .capturing,
               speech.transcript.isEmpty {
                model.returnHome()
            }
        }
        .onChange(of: speech.completedTranscript) { _, transcript in
            guard let transcript, !transcript.isEmpty else { return }
            model.submit(transcript)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                speech.stopListening()
                speech.stopSpeaking()
                model.sceneDidEnterBackground()
            } else if phase == .active {
                model.sceneDidBecomeActive()
            }
        }
        .task { model.loadResident() }
    }

    private var residentHeaderStatus: ResidentHeaderStatus {
        switch model.residentState {
        case .idle, .followUp: .ready
        case .capturing: .listening
        case .resolving: .thinking
        case .answer, .conversation, .today: .showingInformation
        case .waiting: .contactingSupport
        case .failure: .needsAttention
        }
    }
}

private enum ResidentHeaderStatus {
    case ready
    case listening
    case thinking
    case showingInformation
    case contactingSupport
    case needsAttention

    var label: LocalizedStringResource {
        switch self {
        case .ready: "Ready"
        case .listening: "Listening"
        case .thinking: "Checking"
        case .showingInformation: "Up to date"
        case .contactingSupport: "Help requested"
        case .needsAttention: "Needs attention"
        }
    }

    var symbol: String {
        switch self {
        case .ready, .showingInformation: "checkmark.circle.fill"
        case .listening: "waveform"
        case .thinking: "ellipsis.circle.fill"
        case .contactingSupport: "person.2.fill"
        case .needsAttention: "exclamationmark.triangle.fill"
        }
    }
}

private struct ResidentCompanionHeader: View {
    let residentName: String
    let status: ResidentHeaderStatus

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                ResidentHeaderIdentity(residentName: residentName)
                Spacer()
                ResidentHeaderStatusLabel(status: status)
            }
            VStack(alignment: .leading, spacing: 8) {
                ResidentHeaderIdentity(residentName: residentName)
                ResidentHeaderStatusLabel(status: status)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(CompanionDesign.residentBrand)
        .accessibilityElement(children: .combine)
    }
}

private struct ResidentHeaderIdentity: View {
    let residentName: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "heart.text.clipboard.fill")
                .font(.title2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("My Companion")
                    .font(.headline)
                Text("Resident view • \(residentName)")
                    .font(.caption)
                    .foregroundStyle(.black)
            }
        }
    }
}

private struct ResidentHeaderStatusLabel: View {
    let status: ResidentHeaderStatus

    var body: some View {
        Label(status.label, systemImage: status.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.white.opacity(0.72), in: Capsule())
    }
}

private struct CalmStartView: View {
    @Bindable var model: AppModel
    @Bindable var speech: SpeechController
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ResidentCard {
                    VStack(alignment: .leading, spacing: 7) {
                        Label("Your day", systemImage: "sun.max.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(CompanionDesign.residentBrand)
                    Text(greeting)
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(model.snapshot?.locationSummary ?? "You are in your room. Everything is calm.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    if let freshness = model.snapshot?.freshness {
                        SnapshotFreshnessView(freshness: freshness)
                    } else if model.snapshotState == .loading {
                        ProgressView("Updating your information…")
                            .font(.caption)
                    }
                }
                }
                .accessibilityElement(children: .combine)

                ResidentCard {
                    VStack(spacing: 14) {
                        if !dynamicTypeSize.isAccessibilitySize {
                            ZStack {
                                Circle()
                                    .fill(CompanionDesign.residentBrandSoft)
                                    .frame(width: 138, height: 138)
                                Circle()
                                    .fill(CompanionDesign.residentBrand)
                                    .frame(width: 110, height: 110)
                                Image(systemName: "mic.fill")
                                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .accessibilityHidden(true)
                        }

                        Text(statusTitle)
                            .font(.title2.weight(.semibold))
                        Text("Ask me about your day, or tap the button to speak.")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)

                        Button("Tap to talk", systemImage: "mic.fill") {
                            Task { await speech.startListening() }
                        }
                        .buttonStyle(PrimaryActionStyle(color: CompanionDesign.residentBrand))
                        .accessibilityHint("Starts listening for your question")
                    }
                    .frame(maxWidth: .infinity)
                }

                ResidentCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Type a question", systemImage: "keyboard")
                            .font(.headline)
                        TextField("What would you like to ask?", text: $model.question, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .font(.title3)
                            .submitLabel(.send)
                            .accessibilityIdentifier("resident-question-field")
                            .onSubmit { model.submit(model.question) }
                        Button("Ask this question") {
                            speech.stopListening()
                            model.submit(model.question)
                        }
                        .buttonStyle(PrimaryActionStyle(color: CompanionDesign.residentBrand))
                        .disabled(model.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                ResidentCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Quick choices", systemImage: "sparkles")
                            .font(.headline)
                            .foregroundStyle(CompanionDesign.residentBrand)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(model.snapshot?.availablePrompts ?? []) { prompt in
                            Button(prompt.text) {
                                if prompt.text == "I need help" {
                                    model.question = prompt.text
                                    model.requestHelp()
                                } else {
                                    speech.stopListening()
                                    model.submit(prompt.text)
                                }
                            }
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(CompanionDesign.residentBrandSoft, in: RoundedRectangle(cornerRadius: 14))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(CompanionDesign.residentBrand.opacity(0.3), lineWidth: 1)
                            }
                        }
                    }
                }

                Button("See today so far", systemImage: "clock.fill") {
                    speech.stopListening()
                    model.showToday()
                }
                .buttonStyle(PrimaryActionStyle(color: CompanionDesign.startAccent))

                ResidentImageQuestionAction(model: model, speech: speech)

                if case .unavailable(let message) = speech.state {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text("Listening only while this app is open.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 520)
            .padding(20)
        }
        .foregroundStyle(CompanionDesign.startText)
        .background(CompanionDesign.startBackground.ignoresSafeArea())
        .task {
            if speech.state == .idle && !ProcessInfo.processInfo.environment.keys.contains("ASKME_UI_TESTING") {
                await speech.startListening()
            }
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "morning" : (hour < 18 ? "afternoon" : "evening")
        return "Good \(part), \(model.snapshot?.displayName ?? "Maggie")."
    }

    private var statusTitle: String {
        switch speech.state {
        case .requestingPermission: "Getting ready…"
        case .listening: "Listening…"
        case .unavailable: "Ready when you are"
        case .idle: "Listening…"
        }
    }
}

private struct ResidentImageQuestionAction: View {
    let model: AppModel
    let speech: SpeechController
    @State private var isShowingCamera = false

    var body: some View {
        if model.imageQuestionAuthorizationState == .loading {
            ProgressView("Checking image-question permission…")
                .font(.footnote)
        } else if model.areImageQuestionsAuthorized {
            Button("Show me something", systemImage: "camera.fill") {
                speech.stopListening()
                speech.stopSpeaking()
                isShowingCamera = true
            }
            .buttonStyle(PrimaryActionStyle(color: CompanionDesign.residentBrand))
            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            .accessibilityHint("Opens the camera to ask what an object is")
            .sheet(isPresented: $isShowingCamera) {
                CameraCaptureView(
                    onCapture: { data in
                        isShowingCamera = false
                        model.submitImageQuestion(data)
                    },
                    onCancel: { isShowingCamera = false }
                )
                .ignoresSafeArea()
            }

            if !UIImagePickerController.isSourceTypeAvailable(.camera) {
                Text("A camera is required for image questions.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ListeningView: View {
    let model: AppModel
    let speech: SpeechController
    var displayedQuestion: String?
    let isResolving: Bool
    @ScaledMetric(relativeTo: .title2) private var listeningDotSize: CGFloat = 13
    @AccessibilityFocusState private var isStatusFocused: Bool

    private var text: String {
        let value = displayedQuestion ?? speech.transcript
        return value.isEmpty ? "I’m listening." : "“\(value)”"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                Text(text)
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .padding(28)
                    .frame(maxWidth: 430, minHeight: 230)
                    .background(Color(red: 0.87, green: 0.84, blue: 0.93), in: RoundedRectangle(cornerRadius: 28))
                    .contentTransition(.numericText())
                    .accessibilityLabel(isResolving ? "You said \(displayedQuestion ?? "")" : "Recognized speech: \(speech.transcript)")

                HStack(spacing: 11) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle()
                            .fill(CompanionDesign.listeningAccent)
                            .frame(width: listeningDotSize, height: listeningDotSize)
                    }
                }
                .accessibilityHidden(true)

                Text(listeningStatus)
                    .font(.title2)
                    .accessibilityAddTraits(.updatesFrequently)
                    .accessibilityFocused($isStatusFocused)

                if !isResolving {
                    Button("Done speaking") { speech.finishListening() }
                        .buttonStyle(PrimaryActionStyle(color: CompanionDesign.listeningAccent))
                        .frame(maxWidth: 430)
                        .disabled(speech.transcript.isEmpty)
                }

                Button("Cancel") {
                    speech.stopListening()
                    model.returnHome()
                }
                .font(.headline)
            }
            .frame(maxWidth: 520)
            .padding(22)
        }
        .foregroundStyle(CompanionDesign.listeningText)
        .background(CompanionDesign.listeningBackground.ignoresSafeArea())
        .onAppear { isStatusFocused = true }
    }

    private var listeningStatus: LocalizedStringResource {
        if isResolving {
            "Understanding…"
        } else if speech.isReceivingAudio {
            "Microphone connected — speak now."
        } else {
            "Connecting to microphone…"
        }
    }
}

private struct ConfirmedAnswerView: View {
    let model: AppModel
    let speech: SpeechController
    let decision: ResidentAnswer
    @AccessibilityFocusState private var isAnswerFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text(decision.outcome == .confirmed ? "Let’s look at what’s coming up next." : "Let’s ask someone who can help.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 14) {
                    Image(systemName: decision.outcome == .confirmed ? answerSymbol : "person.2.fill")
                        .font(.largeTitle)
                        .foregroundStyle(CompanionDesign.answerAccent)
                        .accessibilityHidden(true)
                    Text(decision.residentText)
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityFocused($isAnswerFocused)
                        .accessibilityAddTraits(.isHeader)
                    if let detail = decision.residentDetail {
                        Text(detail)
                            .font(.title3)
                            .multilineTextAlignment(.center)
                    }
                    if let location = decision.location {
                        Label(location, systemImage: "mappin.and.ellipse")
                            .font(.headline)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(Color(red: 0.86, green: 0.92, blue: 0.87), in: RoundedRectangle(cornerRadius: 22))

                if let source = decision.confirmationSource, let time = decision.confirmationTime {
                    Text("Confirmed by \(source) at \(time, format: .dateTime.hour().minute())")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }

                ViewThatFits {
                    HStack(spacing: 12) {
                        Button("Read again", systemImage: "speaker.wave.2.fill") {
                            speech.speak(spokenAnswer)
                        }
                        .buttonStyle(PrimaryActionStyle(color: CompanionDesign.answerAccent))

                        Button("Stop reading", systemImage: "stop.fill") {
                            speech.stopSpeaking()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    VStack(spacing: 12) {
                        Button("Read again", systemImage: "speaker.wave.2.fill") {
                            speech.speak(spokenAnswer)
                        }
                        .buttonStyle(PrimaryActionStyle(color: CompanionDesign.answerAccent))

                        Button("Stop reading", systemImage: "stop.fill") {
                            speech.stopSpeaking()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }

                if model.hasActiveHelpRequest {
                    Button("View request status", systemImage: "person.crop.circle.badge.checkmark") {
                        model.requestHelp()
                    }
                    .buttonStyle(PrimaryActionStyle(color: CompanionDesign.warningAccent))
                } else if decision.outcome == .needsHuman {
                    Button("Ask Erica", systemImage: "paperplane.fill") { model.requestHelp() }
                        .buttonStyle(PrimaryActionStyle(color: CompanionDesign.warningAccent))
                } else {
                    Button("Ask Erica") { model.requestHelp() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                }

                Button("Ask another question", systemImage: "bubble.left.and.bubble.right.fill") {
                    speech.stopSpeaking()
                    model.startFollowUp()
                }
                .buttonStyle(PrimaryActionStyle(color: CompanionDesign.residentBrand))
                .controlSize(.large)

                Text("I’m not listening right now. Tap “Ask another question” to continue.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("Home", systemImage: "house.fill") { model.returnHome() }
                    .font(.headline)
                    .padding()
            }
            .frame(maxWidth: 520)
            .padding(20)
        }
        .foregroundStyle(CompanionDesign.answerText)
        .background(CompanionDesign.answerBackground.ignoresSafeArea())
        .onAppear {
            isAnswerFocused = true
            speech.speak(spokenAnswer)
        }
        .onDisappear { speech.stopSpeaking() }
    }

    private var spokenAnswer: String {
        [decision.residentText, decision.residentDetail].compactMap { $0 }.joined(separator: " ")
    }

    private var answerSymbol: String {
        decision.location == nil ? "checkmark.seal.fill" : "fork.knife.circle.fill"
    }
}

private struct ConversationResponseView: View {
    let model: AppModel
    let speech: SpeechController
    let response: ConversationTurnResponse
    @AccessibilityFocusState private var isResponseFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text(response.route == .chat ? "I’m here with you." : "Let’s make sure I understand.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 14) {
                    Image(systemName: response.route == .chat ? "bubble.left.and.bubble.right.fill" : "questionmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(CompanionDesign.answerAccent)
                        .accessibilityHidden(true)
                    Text(displayText)
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityFocused($isResponseFocused)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(Color(red: 0.86, green: 0.92, blue: 0.87), in: RoundedRectangle(cornerRadius: 22))

                Button("Read again", systemImage: "speaker.wave.2.fill") {
                    speech.speak(displayText)
                }
                .buttonStyle(PrimaryActionStyle(color: CompanionDesign.answerAccent))

                Button("Ask another question", systemImage: "bubble.left.and.bubble.right.fill") {
                    speech.stopSpeaking()
                    model.startFollowUp()
                }
                .buttonStyle(PrimaryActionStyle(color: CompanionDesign.residentBrand))
                .controlSize(.large)

                Text("I’m not listening right now. Tap “Ask another question” to continue.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("Home", systemImage: "house.fill") {
                    speech.stopSpeaking()
                    model.returnHome()
                }
                .font(.headline)
                .padding()
            }
            .frame(maxWidth: 520)
            .padding(20)
        }
        .foregroundStyle(CompanionDesign.answerText)
        .background(CompanionDesign.answerBackground.ignoresSafeArea())
        .onAppear {
            isResponseFocused = true
            speech.speak(displayText)
        }
        .onDisappear { speech.stopSpeaking() }
    }

    private var displayText: String {
        response.message ?? response.clarification ?? "I’m listening."
    }
}

private struct FollowUpConversationView: View {
    @Bindable var model: AppModel
    @Bindable var speech: SpeechController

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ResidentCard {
                    VStack(spacing: 14) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.largeTitle)
                            .foregroundStyle(CompanionDesign.residentBrand)
                            .accessibilityHidden(true)
                        Text("Continue our conversation")
                            .font(.title2.weight(.semibold))
                        Text("Ask another question or tell me what is on your mind.")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }

                ResidentCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Your next question", systemImage: "keyboard")
                            .font(.headline)
                        TextField("What would you like to say?", text: $model.question, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .font(.title3)
                            .submitLabel(.send)
                            .accessibilityIdentifier("resident-follow-up-field")
                            .onSubmit {
                                model.submit(model.question)
                            }
                        Button("Send question", systemImage: "arrow.up.circle.fill") {
                            speech.stopListening()
                            model.submit(model.question)
                        }
                        .buttonStyle(PrimaryActionStyle(color: CompanionDesign.residentBrand))
                        .disabled(model.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Button("Tap to talk", systemImage: "mic.fill") {
                    Task { await speech.startListening() }
                }
                .buttonStyle(PrimaryActionStyle(color: CompanionDesign.residentBrand))
                .accessibilityHint("Starts listening for your next question")

                Text("I’m ready for your next question. Tap the microphone when you want to speak.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("Home", systemImage: "house.fill") {
                    speech.stopListening()
                    model.returnHome()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .frame(maxWidth: 520)
            .padding(20)
        }
        .background(CompanionDesign.answerBackground.ignoresSafeArea())
    }
}

private struct TodayTimelineView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                TodayTimelineHeader(count: model.snapshot?.timeline.count ?? 0)

                if let freshness = model.snapshot?.freshness {
                    SnapshotFreshnessView(freshness: freshness)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let timeline = model.snapshot?.timeline, !timeline.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(timeline) { item in
                            TimelineRow(item: item)
                        }
                    }
                    .padding(.horizontal, 14)
                    .background(.white.opacity(0.78), in: RoundedRectangle(cornerRadius: 22))
                } else if model.snapshotState == .loading {
                    ProgressView("Updating today’s information…")
                        .padding()
                } else {
                    ContentUnavailableView(
                        "Nothing planned yet",
                        systemImage: "sun.max",
                        description: Text("There are no confirmed plans or completed moments to show for today.")
                    )
                    .padding()
                    .background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 22))
                }

                Button("Ask about any of these") { model.returnHome() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(CompanionDesign.todayAccent)

                Button("Home", systemImage: "house.fill") { model.returnHome() }
                    .font(.headline)
                    .padding()
            }
            .frame(maxWidth: 520)
            .padding(18)
        }
        .foregroundStyle(CompanionDesign.todayText)
        .background(CompanionDesign.todayBackground.ignoresSafeArea())
    }
}

private struct TodayTimelineHeader: View {
    let count: Int

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top) {
                TodayTimelineTitle()
                Spacer()
                countLabel
            }
            VStack(alignment: .leading, spacing: 10) {
                TodayTimelineTitle()
                countLabel
            }
        }
    }

    private var countLabel: some View {
        Label("\(count) moments", systemImage: "sun.max.fill")
            .font(.headline)
            .padding(9)
            .background(.white.opacity(0.65), in: Capsule())
    }
}

private struct TodayTimelineTitle: View {
    @AccessibilityFocusState private var isTitleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Today")
                .font(.largeTitle.bold())
            Text(Date.now, format: .dateTime.weekday(.wide))
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityFocused($isTitleFocused)
        .accessibilityIdentifier("resident-timeline-title")
        .onAppear { isTitleFocused = true }
    }
}

private struct SnapshotFreshnessView: View {
    let freshness: ServiceFreshness

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: freshness.isStale ? "wifi.slash" : "checkmark.circle.fill")
                .accessibilityHidden(true)
            if freshness.isStale {
                Text(
                    "Offline information · Updated \(freshness.dataAsOf, format: .dateTime.hour().minute())",
                    comment: "Shows when resident information is cached because the network is unavailable."
                )
            } else {
                Text(
                    "Updated \(freshness.dataAsOf, format: .dateTime.hour().minute())",
                    comment: "Shows when resident information was most recently refreshed."
                )
            }
        }
        .font(.caption)
        .foregroundStyle(freshness.isStale ? .orange : .secondary)
        .accessibilityElement(children: .combine)
    }
}

private struct TimelineRow: View {
    let item: TimelineItem
    @ScaledMetric(relativeTo: .headline) private var markerSize: CGFloat = 12
    @ScaledMetric(relativeTo: .headline) private var markerLineWidth: CGFloat = 2

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            VStack(spacing: 0) {
                Circle()
                    .fill(item.wasCompleted || item.isCurrent ? CompanionDesign.todayAccent : .clear)
                    .stroke(CompanionDesign.todayAccent, lineWidth: markerLineWidth)
                    .frame(width: markerSize, height: markerSize)
                    .padding(.top, 8)
                Rectangle()
                    .fill(CompanionDesign.todayAccent.opacity(0.35))
                    .frame(width: 2)
                    .frame(minHeight: 66)
            }
            VStack(alignment: .leading, spacing: 4) {
                TimelineRowHeading(
                    time: item.time,
                    status: item.isCurrent ? "Right now" : (item.wasCompleted ? nil : "Planned"),
                    symbolName: item.type.symbolName
                )
                Text(item.summary)
                    .font(.title3.weight(item.isCurrent ? .bold : .regular))
                Text(statusText)
                    .font(.caption)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.brown.opacity(0.09), in: Capsule())
            }
            .padding(.vertical, 8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityIdentifier("resident-timeline-row")
    }

    private var statusText: String {
        if item.isCurrent { return "Right now" }
        return item.wasCompleted
            ? "Completed · Confirmed by \(item.confirmedBy)"
            : "Planned · Confirmed by \(item.confirmedBy)"
    }

    private var accessibilitySummary: String {
        let status = item.isCurrent ? "Right now" : (item.wasCompleted ? "Completed" : "Planned")
        return "\(item.summary), \(status), \(item.time.formatted(date: .omitted, time: .shortened)), confirmed by \(item.confirmedBy)"
    }
}

private struct TimelineRowHeading: View {
    let time: Date
    let status: String?
    let symbolName: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                headingContent
                Spacer()
                symbol
            }
            VStack(alignment: .leading, spacing: 6) {
                headingContent
                symbol
            }
        }
    }

    private var headingContent: some View {
        HStack {
            Text(time, format: .dateTime.hour().minute())
                .font(.headline)
                .foregroundStyle(CompanionDesign.todayAccent)
            if let status {
                Text(status)
                    .font(.caption.bold())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(CompanionDesign.todayAccent, in: Capsule())
            }
        }
    }

    private var symbol: some View {
        Image(systemName: symbolName)
            .font(.headline)
            .foregroundStyle(CompanionDesign.todayAccent)
            .accessibilityHidden(true)
    }
}

private struct SupportStatusView: View {
    let model: AppModel
    let request: HelpRequestStatus
    @AccessibilityFocusState private var isStatusFocused: Bool

    private var message: String {
        switch request.lifecycle {
        case .created: "Your request is ready."
        case .routing: "The request is being sent to the right person."
        case .sent: "Your update was sent."
        case .acknowledged: request.staffResponse ?? "A person has acknowledged your request."
        case .responding: request.staffResponse ?? "A person is working on your request."
        case .transferred: "Your request was passed to someone who can help."
        case .closed: "This request is complete."
        case .failed: "The message could not be sent. Please ask someone nearby."
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: request.lifecycle == .failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(request.lifecycle == .failed ? .red : CompanionDesign.supportAccent)
                    .accessibilityHidden(true)

                Text(request.lifecycle == .failed ? "We couldn’t send the update." : "Support is on the way")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityFocused($isStatusFocused)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityValue(message)
                Text(message)
                    .font(.title3)
                    .foregroundStyle(.secondary)

                ForEach(request.recipients) { recipient in
                    SupportRecipientRow(
                        displayName: recipient.displayName,
                        role: recipient.role,
                        sentAt: request.sentAt
                    )
                }

                Button("Check for an update") { model.refreshHelpStatus() }
                    .buttonStyle(PrimaryActionStyle(color: CompanionDesign.supportAccent))
                Button("Home", systemImage: "house.fill") { model.returnHome() }
                    .font(.headline)
                    .padding()
                Text("This app is not an emergency service. For urgent help, contact staff nearby or emergency services.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 520)
            .padding(22)
        }
        .foregroundStyle(CompanionDesign.supportText)
        .background(CompanionDesign.supportBackground.ignoresSafeArea())
        .onAppear { isStatusFocused = true }
        .onChange(of: request.lifecycle) { _, _ in
            isStatusFocused = false
            Task {
                await Task.yield()
                isStatusFocused = true
            }
        }
    }
}

private struct SupportRecipientRow: View {
    let displayName: String
    let role: String
    let sentAt: Date?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 14))

        layout {
            Image(systemName: "person.crop.circle.fill")
                .font(.title)
                .foregroundStyle(CompanionDesign.supportAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(displayName).font(.headline)
                Text(role)
                if let sentAt {
                    Text("Notified at \(sentAt, format: .dateTime.hour().minute())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer()
            }
        }
        .padding()
        .background(.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 17))
        .accessibilityElement(children: .combine)
    }
}

private struct ResidentFailureView: View {
    let model: AppModel
    let failure: AppModel.ResidentFailure
    @AccessibilityFocusState private var isFailureFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: symbolName)
                    .font(.largeTitle)
                    .foregroundStyle(CompanionDesign.warningAccent)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityFocused($isFailureFocused)
                    .accessibilityAddTraits(.isHeader)

                Text(message)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("Try again") { model.retry(failure) }
                    .buttonStyle(PrimaryActionStyle(color: CompanionDesign.listeningAccent))

                if failure.operation != .helpRequest {
                    Button("Ask a person for help") { model.requestHelp() }
                        .buttonStyle(PrimaryActionStyle(color: CompanionDesign.warningAccent))
                }

                Button("Home") { model.returnHome() }
            }
            .frame(maxWidth: 520)
            .padding()
        }
        .background(CompanionDesign.listeningBackground.ignoresSafeArea())
        .onAppear { isFailureFocused = true }
    }

    private var title: LocalizedStringResource {
        switch failure.kind {
        case .offline: "You appear to be offline"
        case .timedOut: "That took too long"
        case .authentication: "This phone needs to reconnect"
        case .server: "The service is unavailable"
        case .invalidResponse: "The information could not be read"
        case .unavailable: "Something went wrong"
        }
    }

    private var message: LocalizedStringResource {
        switch (failure.kind, failure.operation) {
        case (.offline, .snapshot):
            "Connect to the internet and try again. Previously saved information will appear automatically when available."
        case (.offline, _):
            "Connect to the internet and try again. Nothing was sent."
        case (.timedOut, _):
            "The request timed out. It is safe to try again."
        case (.authentication, _):
            "The resident-device sign-in could not be renewed. Check this phone’s development configuration."
        case (.server, _):
            "The server could not complete the request. Please try again in a moment."
        case (.invalidResponse, _):
            "The server returned information this version of the app could not understand."
        case (.unavailable, .helpRequest):
            "The help request could not be sent. Please use the call button or ask someone nearby."
        case (.unavailable, _):
            "Please try again or ask a person nearby."
        }
    }

    private var symbolName: String {
        switch failure.kind {
        case .offline: "wifi.slash"
        case .timedOut: "clock.badge.exclamationmark"
        case .authentication: "person.badge.key.fill"
        case .server: "server.rack"
        case .invalidResponse: "doc.questionmark"
        case .unavailable: "exclamationmark.triangle.fill"
        }
    }
}
