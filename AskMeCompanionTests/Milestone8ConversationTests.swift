import Foundation
import Testing
@testable import AskMeCompanion

@MainActor
struct Milestone8ConversationTests {
    @Test
    func conversationalStatementsUseChatRoute() {
        let classifier = DeterministicConversationScaffold()

        #expect(classifier.route("Breakfast was nice today.") == .chat)
        #expect(classifier.route("I am thinking about lunch.") == .chat)
    }

    @Test
    func factualQuestionsUseInformationRouteAndTypedPlan() {
        let classifier = DeterministicConversationScaffold()

        #expect(classifier.route("What did I have for breakfast?") == .informationRequest)

        let plan = classifier.queryPlan(for: "What did I have for breakfast?")
        #expect(plan?.intent == .meal)
        #expect(plan?.meal == "breakfast")
        #expect(plan?.dateScope == .today)
    }

    @Test
    func daySummaryAndNextEventRemainDifferentIntents() {
        let classifier = DeterministicConversationScaffold()

        #expect(classifier.queryPlan(for: "Tell me about my day.")?.intent == .todaySummary)
        #expect(classifier.queryPlan(for: "What am I doing next?")?.intent == .nextEvent)
    }

    @Test
    func urgentLanguageUsesUrgentRoute() {
        let classifier = DeterministicConversationScaffold()

        #expect(classifier.route("I feel dizzy.") == .urgentEscalation)
        #expect(classifier.queryPlan(for: "I feel dizzy.")?.intent == .symptom)
    }

    @Test
    func emptyUtteranceRequiresClarification() {
        let classifier = DeterministicConversationScaffold()

        #expect(classifier.route("   ") == .clarificationRequired)
    }

    @Test
    func sessionStoreKeepsOnlyRecentTurnsAndCanClear() {
        let sessionID = UUID()
        let store = ConversationSessionStore(maximumTurnCount: 2)

        store.append(
            ConversationTurn(role: .resident, text: "First", createdAt: Date(timeIntervalSince1970: 1)),
            to: sessionID
        )
        store.append(
            ConversationTurn(role: .companion, text: "Second", createdAt: Date(timeIntervalSince1970: 2)),
            to: sessionID
        )
        store.append(
            ConversationTurn(role: .resident, text: "Third", createdAt: Date(timeIntervalSince1970: 3)),
            to: sessionID
        )

        #expect(store.turns(for: sessionID).map(\.text) == ["Second", "Third"])

        store.clear(sessionID: sessionID)
        #expect(store.turns(for: sessionID).isEmpty)
    }

    @Test
    func conversationContractsRoundTripWithoutInternalFields() throws {
        let sessionID = UUID()
        let request = ConversationTurnRequest(
            sessionID: sessionID,
            utterance: "What did I have for breakfast?",
            residentTimeZoneIdentifier: "America/New_York"
        )
        let data = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(ConversationTurnRequest.self, from: data)

        #expect(decoded == request)
        #expect(!String(decoding: data, as: UTF8.self).contains("residentID"))
        #expect(!String(decoding: data, as: UTF8.self).contains("sql"))
    }

    @Test
    func coordinatorKeepsGeneralChatSeparateFromVerifiedAnswers() async throws {
        let service = try LocalCompanionService(inMemory: true)
        let coordinator = ConversationCoordinator(service: service)
        let response = try await coordinator.send(
            utterance: "Breakfast was nice today.",
            sessionID: UUID(),
            residentTimeZoneIdentifier: "America/New_York"
        )

        #expect(response.route == .chat)
        #expect(response.residentAnswer == nil)
        #expect(response.message != nil)
    }

    @Test
    func startFollowUpClearsOldQuestionAndOpensConversationState() throws {
        let service = try LocalCompanionService(inMemory: true)
        let model = AppModel(service: service)
        model.question = "What did I have for breakfast?"
        model.residentState = .conversation(
            .chat(sessionID: UUID(), message: "You had a nice breakfast.")
        )

        model.startFollowUp()

        #expect(model.question.isEmpty)
        #expect(model.residentState == .followUp)
    }
}
