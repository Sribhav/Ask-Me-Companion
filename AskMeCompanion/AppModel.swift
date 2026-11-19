import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    enum AuthenticationFailure: Equatable {
        case invalidCredentials
        case offline
        case server
        case unavailable
    }

    enum AuthenticationState: Equatable {
        case notRequired
        case checking
        case signInRequired
        case authenticating
        case authenticated
        case failed(AuthenticationFailure)
    }

    enum PasswordRecoveryState: Equatable {
        case idle
        case sending
        case sent
        case failed
    }

    enum CaregiverAccessState: Equatable {
        case idle
        case loading
        case ready
        case denied
        case failed
    }

    enum DraftSaveState: Equatable {
        case idle
        case saving
        case saved
        case conflict
        case failed
    }

    enum ConfirmationState: Equatable {
        case idle
        case publishing
        case published
        case conflict
        case failed
    }

    enum EventLifecycleState: Equatable {
        case idle
        case updating
        case completed
        case conflict
        case failed
    }

    enum EventPhotoUploadState: Equatable {
        case idle
        case uploading
        case uploaded
        case consentRequired
        case failed
    }

    enum ResidentOperation: Equatable {
        case snapshot
        case question
        case helpRequest
    }

    enum ResidentFailureKind: Equatable {
        case offline
        case timedOut
        case authentication
        case server
        case invalidResponse
        case unavailable
    }

    struct ResidentFailure: Equatable {
        let kind: ResidentFailureKind
        let operation: ResidentOperation
    }

    enum ResidentSnapshotState: Equatable {
        case idle
        case loading
        case ready
        case empty
        case failed(ResidentFailure)
    }

    enum ResidentState: Equatable {
        case idle
        case capturing
        case resolving(String)
        case answer(ResidentAnswer)
        case today
        case waiting(HelpRequestStatus)
        case failure(ResidentFailure)
    }

    let service: any CompanionService
    var authenticationState: AuthenticationState
    var signInEmail = ""
    var signInPassword = ""
    var passwordRecoveryState: PasswordRecoveryState = .idle
    var snapshot: ResidentSnapshot?
    var snapshotState: ResidentSnapshotState = .idle
    var residentState: ResidentState = .idle
    var question = ""
    var caregiverAccessState: CaregiverAccessState = .idle
    var caregiverAccessContext: CaregiverAccessContext?
    var selectedAccessGrant: ResidentAccessGrant?
    var facts: [CareFact] = []
    var residentSafeFacts: [CareFact] = []
    var confirmationReviewIssues: [ConfirmationReviewIssue] = []
    var decisionHistory: [StaffDecisionHistoryItem] = []
    var unresolvedDecisions: [StaffDecisionHistoryItem] = []
    var requests: [HelpRequestStatus] = []
    var auditEntries: [AuditEntry] = [] {
        didSet { recomputeAuditFilter() }
    }
    var filteredAuditEntries: [AuditEntry] = []
    var availableAuditActors: [String] = []
    var availableAuditActions: [String] = []
    var auditActorFilter = "" {
        didSet { recomputeAuditFilter() }
    }
    var auditActionFilter = "" {
        didSet { recomputeAuditFilter() }
    }
    var auditDateRange: AuditDateRange = .all {
        didSet { recomputeAuditFilter() }
    }
    var factDraft = CareFactDraft()
    var draftSaveState: DraftSaveState = .idle
    var confirmationState: ConfirmationState = .idle
    var eventLifecycleState: EventLifecycleState = .idle
    var eventPhotoUploadState: EventPhotoUploadState = .idle

    private var helpIdempotencyKey: UUID?
    private var activeRequestID: UUID?
    private var isHelpRequestInFlight = false
    private var residentLoadTask: Task<Void, Never>?
    private var questionTask: Task<Void, Never>?
    private var helpRequestTask: Task<Void, Never>?
    private var helpStatusRefreshTask: Task<Void, Never>?
    private var helpPollingTask: Task<Void, Never>?

    var hasActiveHelpRequest: Bool {
        activeRequestID != nil
    }

    var supportsDeviceAuthentication: Bool {
        service is any DeviceAuthenticationService
    }

    var activeCaregiverGrants: [ResidentAccessGrant] {
        caregiverAccessContext?.grants.filter { $0.isActive() } ?? []
    }

    var canPrepareDrafts: Bool {
        selectedAccessGrant?.capabilities.contains(.prepareDrafts) == true
    }

    var canViewTimeline: Bool {
        selectedAccessGrant?.capabilities.contains(.viewTimeline) == true
    }

    var canConfirmInformation: Bool {
        selectedAccessGrant?.capabilities.contains(.confirmInformation) == true
    }

    var canUploadEventPhotos: Bool {
        service is any EventPhotoUploadingService && (canPrepareDrafts || canConfirmInformation)
    }

    init(service: any CompanionService) {
        self.service = service
        authenticationState = service is any DeviceAuthenticationService ? .checking : .notRequired
    }

    func restoreAuthentication() {
        guard authenticationState == .checking,
              let authenticationService = service as? any DeviceAuthenticationService else {
            return
        }

        do {
            authenticationState = try authenticationService.hasStoredSession()
                ? .authenticated
                : .signInRequired
        } catch {
            authenticationState = .failed(.unavailable)
        }
    }

    func signIn() {
        guard let authenticationService = service as? any DeviceAuthenticationService,
              authenticationState != .authenticating else {
            return
        }
        let email = signInEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !signInPassword.isEmpty else { return }

        authenticationState = .authenticating
        let password = signInPassword
        Task { [weak self] in
            guard let self else { return }
            do {
                try await authenticationService.signIn(email: email, password: password)
                signInPassword = ""
                authenticationState = .authenticated
                loadResident()
            } catch {
                signInPassword = ""
                authenticationState = .failed(Self.authenticationFailure(for: error))
            }
        }
    }

    func requestPasswordReset() {
        guard let authenticationService = service as? any DeviceAuthenticationService,
              passwordRecoveryState != .sending else {
            return
        }
        let email = signInEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty else { return }

        passwordRecoveryState = .sending
        Task { [weak self] in
            guard let self else { return }
            do {
                try await authenticationService.requestPasswordReset(email: email)
                passwordRecoveryState = .sent
            } catch {
                passwordRecoveryState = .failed
            }
        }
    }

    func resetPasswordRecovery() {
        passwordRecoveryState = .idle
    }

    func prepareForSignIn() {
        authenticationState = .signInRequired
    }

    func signOut() {
        guard let authenticationService = service as? any DeviceAuthenticationService else { return }
        do {
            try authenticationService.signOut()
            cancelResidentTasks()
            snapshot = nil
            snapshotState = .idle
            residentState = .idle
            signInEmail = ""
            signInPassword = ""
            authenticationState = .signInRequired
        } catch {
            authenticationState = .failed(.unavailable)
        }
    }

    static func authenticationFailure(for error: any Error) -> AuthenticationFailure {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
                 .cannotFindHost, .dnsLookupFailed, .internationalRoamingOff:
                return .offline
            default:
                return .unavailable
            }
        }
        if let serviceError = error as? SupabaseServiceError {
            switch serviceError {
            case .authenticationFailed:
                return .invalidCredentials
            case .server:
                return .server
            case .deviceProvisioningRequired, .invalidResponse, .caregiverOperationUnavailable:
                return .unavailable
            }
        }
        return .unavailable
    }

    func loadResident(showFailure: Bool = true) {
        residentLoadTask?.cancel()
        if snapshot == nil {
            snapshotState = .loading
        }
        residentLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loadedSnapshot = try await service.residentSnapshot()
                guard !Task.isCancelled else { return }
                snapshot = loadedSnapshot
                snapshotState = loadedSnapshot.timeline.isEmpty ? .empty : .ready
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let failure = Self.failure(for: error, operation: .snapshot)
                handleAuthenticationFailure(failure)
                snapshotState = .failed(failure)
                guard showFailure, snapshot == nil else { return }
                residentState = .failure(failure)
            }
        }
    }

    func beginCapturing() {
        guard residentState == .idle else { return }
        residentState = .capturing
    }

    func updateTranscript(_ transcript: String) {
        question = transcript
        if residentState == .idle && !transcript.isEmpty {
            residentState = .capturing
        }
    }

    func submit(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        questionTask?.cancel()
        stopHelpPolling()
        question = trimmed
        if Self.isTodayOverviewQuestion(trimmed) {
            showToday()
            return
        }
        residentState = .resolving(trimmed)
        questionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await service.ask(trimmed)
                guard !Task.isCancelled else { return }
                residentState = .answer(answer)
                if answer.nextAction == .askPerson,
                   Self.shouldAutomaticallyEscalate(trimmed) {
                    sendAutomaticHelpRequest(question: trimmed)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let failure = Self.failure(for: error, operation: .question)
                handleAuthenticationFailure(failure)
                residentState = .failure(failure)
            }
        }
    }

    func showToday() {
        loadResident(showFailure: false)
        residentState = .today
    }

    func requestHelp() {
        if case .waiting = residentState { return }
        guard !isHelpRequestInFlight else { return }

        helpRequestTask?.cancel()
        stopHelpPolling()
        isHelpRequestInFlight = true
        let key = helpIdempotencyKey ?? UUID()
        helpIdempotencyKey = key
        let summary = question.isEmpty ? "Maggie requested help." : question

        helpRequestTask = Task { [weak self] in
            guard let self else { return }
            defer { isHelpRequestInFlight = false }
            do {
                let status = try await service.createHelpRequest(
                    question: summary,
                    idempotencyKey: key
                )
                guard !Task.isCancelled else { return }
                activeRequestID = status.id
                residentState = .waiting(status)
                startHelpPolling(requestID: status.id)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let failure = Self.failure(for: error, operation: .helpRequest)
                handleAuthenticationFailure(failure)
                residentState = .failure(failure)
            }
        }
    }

    func refreshHelpStatus() {
        guard let activeRequestID else { return }
        helpStatusRefreshTask?.cancel()
        helpStatusRefreshTask = Task { [weak self] in
            guard let self else { return }
            await refreshHelpStatus(requestID: activeRequestID)
        }
    }

    func sceneDidBecomeActive() {
        loadResident(showFailure: snapshot == nil)
        if let activeRequestID {
            startHelpPolling(requestID: activeRequestID)
        }
    }

    func sceneDidEnterBackground() {
        residentLoadTask?.cancel()
        questionTask?.cancel()
        helpRequestTask?.cancel()
        helpStatusRefreshTask?.cancel()
        stopHelpPolling()

        if case .resolving = residentState {
            residentState = .idle
        }
    }

    func returnHome() {
        cancelResidentTasks()
        question = ""
        helpIdempotencyKey = nil
        activeRequestID = nil
        residentState = .idle
        loadResident()
    }

    func retry(_ failure: ResidentFailure) {
        switch failure.operation {
        case .snapshot:
            residentState = .idle
            loadResident()
        case .question:
            submit(question)
        case .helpRequest:
            requestHelp()
        }
    }

    static func failure(for error: any Error, operation: ResidentOperation) -> ResidentFailure {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
                 .cannotFindHost, .dnsLookupFailed, .internationalRoamingOff:
                return ResidentFailure(kind: .offline, operation: operation)
            case .timedOut:
                return ResidentFailure(kind: .timedOut, operation: operation)
            default:
                return ResidentFailure(kind: .unavailable, operation: operation)
            }
        }

        if let serviceError = error as? SupabaseServiceError {
            switch serviceError {
            case .deviceProvisioningRequired, .authenticationFailed:
                return ResidentFailure(kind: .authentication, operation: operation)
            case .invalidResponse:
                return ResidentFailure(kind: .invalidResponse, operation: operation)
            case .server:
                return ResidentFailure(kind: .server, operation: operation)
            case .caregiverOperationUnavailable:
                return ResidentFailure(kind: .unavailable, operation: operation)
            }
        }

        return ResidentFailure(kind: .unavailable, operation: operation)
    }

    func loadCaregiver() {
        caregiverAccessState = .loading
        Task {
            do {
                let context = try await service.caregiverAccessContext()
                let activeGrants = context.grants.filter { $0.isActive() }
                let grant = activeGrants.first { $0.id == selectedAccessGrant?.id }
                    ?? activeGrants.first
                guard let grant else {
                    caregiverAccessContext = context
                    selectedAccessGrant = nil
                    clearCaregiverData()
                    caregiverAccessState = .denied
                    return
                }

                caregiverAccessContext = context
                selectedAccessGrant = grant
                try service.selectCaregiverResident(grant.residentID)
                try await loadCaregiverData(for: grant)
                caregiverAccessState = .ready
            } catch SupabaseServiceError.caregiverOperationUnavailable {
                caregiverAccessContext = nil
                selectedAccessGrant = nil
                clearCaregiverData()
                caregiverAccessState = .denied
            } catch {
                clearCaregiverData()
                caregiverAccessState = .failed
            }
        }
    }

    func selectCaregiverResident(_ grant: ResidentAccessGrant) {
        guard grant.isActive(),
              caregiverAccessContext?.grants.contains(where: { $0.id == grant.id }) == true,
              grant.id != selectedAccessGrant?.id else {
            return
        }

        selectedAccessGrant = grant
        caregiverAccessState = .loading
        Task {
            do {
                try service.selectCaregiverResident(grant.residentID)
                try await loadCaregiverData(for: grant)
                caregiverAccessState = .ready
            } catch {
                clearCaregiverData()
                caregiverAccessState = .failed
            }
        }
    }

    private func loadCaregiverData(for grant: ResidentAccessGrant) async throws {
        let canManageFacts = grant.capabilities.contains(.prepareDrafts)
            || grant.capabilities.contains(.confirmInformation)
        let canViewFacts = canManageFacts || grant.capabilities.contains(.viewTimeline)
        let loadedFacts = canViewFacts ? try await service.allFacts() : []
        facts = canManageFacts ? loadedFacts : []
        residentSafeFacts = Self.residentSafeFacts(from: loadedFacts)

        if grant.capabilities.contains(.confirmInformation) {
            decisionHistory = try await service.decisionHistory()
            unresolvedDecisions = decisionHistory.filter(\.needsResolution)
        } else {
            decisionHistory = []
            unresolvedDecisions = []
        }

        if grant.capabilities.contains(.manageHelpRequests) {
            do {
                requests = try await service.allHelpRequests()
            } catch SupabaseServiceError.caregiverOperationUnavailable {
                requests = []
            }
        } else {
            requests = []
        }

        if canManageFacts || grant.capabilities.contains(.manageHelpRequests) {
            do {
                auditEntries = try await service.auditLog()
            } catch SupabaseServiceError.caregiverOperationUnavailable {
                auditEntries = []
            }
        } else {
            auditEntries = []
        }
    }

    private func clearCaregiverData() {
        facts = []
        residentSafeFacts = []
        decisionHistory = []
        unresolvedDecisions = []
        requests = []
        auditEntries = []
        auditActorFilter = ""
        auditActionFilter = ""
        auditDateRange = .all
    }

    static func residentSafeFacts(from facts: [CareFact], now: Date = Date()) -> [CareFact] {
        facts
            .filter { fact in
                fact.state == .confirmed
                    && fact.isResidentVisible
                    && fact.validUntil > now
            }
            .sorted { $0.start < $1.start }
    }

    private func recomputeAuditFilter(now: Date = Date()) {
        availableAuditActors = Array(Set(auditEntries.map(\.actor))).sorted()
        availableAuditActions = Array(Set(auditEntries.map(\.action))).sorted()

        let calendar = Calendar.current
        let cutoff: Date? = switch auditDateRange {
        case .all:
            nil
        case .today:
            calendar.startOfDay(for: now)
        case .sevenDays:
            calendar.date(byAdding: .day, value: -7, to: now)
        }

        filteredAuditEntries = auditEntries.filter { entry in
            (auditActorFilter.isEmpty || entry.actor == auditActorFilter)
                && (auditActionFilter.isEmpty || entry.action == auditActionFilter)
                && cutoff.map { entry.timestamp >= $0 } ?? true
        }
    }

    func prepareNewDraft() {
        guard canPrepareDrafts else { return }
        factDraft = CareFactDraft()
        draftSaveState = .idle
    }

    func prepareToEdit(_ fact: CareFact) {
        guard canPrepareDrafts, fact.state == .draft else { return }
        factDraft = CareFactDraft(
            eventID: fact.id,
            expectedRevision: fact.revision,
            type: fact.type,
            start: fact.start,
            end: fact.end,
            timeZoneIdentifier: fact.timeZoneIdentifier,
            residentSummary: fact.residentSummary,
            residentDetail: fact.residentDetail,
            location: fact.location,
            validUntil: fact.validUntil,
            isResidentVisible: fact.isResidentVisible,
            wasCompleted: fact.wasCompleted
        )
        draftSaveState = .idle
    }

    func prepareCorrection(of fact: CareFact) {
        guard canPrepareDrafts, fact.state == .confirmed else { return }
        factDraft = CareFactDraft(
            correctionOfEventID: fact.id,
            type: fact.type,
            start: fact.start,
            end: fact.end,
            timeZoneIdentifier: fact.timeZoneIdentifier,
            residentSummary: fact.residentSummary,
            residentDetail: fact.residentDetail,
            location: fact.location,
            validUntil: fact.validUntil,
            isResidentVisible: fact.isResidentVisible,
            wasCompleted: fact.wasCompleted
        )
        draftSaveState = .idle
    }

    func saveDraft() {
        guard canPrepareDrafts, draftSaveState != .saving else { return }
        let summary = factDraft.residentSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty, TimeZone(identifier: factDraft.timeZoneIdentifier) != nil,
              factDraft.end >= factDraft.start,
              factDraft.validUntil >= factDraft.start else {
            draftSaveState = .failed
            return
        }

        let draft = factDraft
        draftSaveState = .saving
        Task {
            do {
                try await service.saveDraft(draft)
                draftSaveState = .saved
                loadCaregiver()
            } catch DraftSaveError.conflict {
                draftSaveState = .conflict
            } catch {
                draftSaveState = .failed
            }
        }
    }

    func changeDraftTimeZone(to identifier: String) {
        guard let newTimeZone = TimeZone(identifier: identifier) else { return }
        let oldTimeZone = factDraft.timeZone
        guard oldTimeZone.identifier != newTimeZone.identifier else { return }

        factDraft.start = Self.date(
            preservingWallClockOf: factDraft.start,
            from: oldTimeZone,
            to: newTimeZone
        )
        factDraft.end = Self.date(
            preservingWallClockOf: factDraft.end,
            from: oldTimeZone,
            to: newTimeZone
        )
        factDraft.validUntil = Self.date(
            preservingWallClockOf: factDraft.validUntil,
            from: oldTimeZone,
            to: newTimeZone
        )
        factDraft.timeZoneIdentifier = newTimeZone.identifier
    }

    static func date(
        preservingWallClockOf date: Date,
        from sourceTimeZone: TimeZone,
        to destinationTimeZone: TimeZone
    ) -> Date {
        var sourceCalendar = Calendar(identifier: .gregorian)
        sourceCalendar.timeZone = sourceTimeZone
        let components = sourceCalendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )

        var destinationCalendar = Calendar(identifier: .gregorian)
        destinationCalendar.timeZone = destinationTimeZone
        return destinationCalendar.date(from: components) ?? date
    }

    func finishDraftEditing() {
        factDraft = CareFactDraft()
        draftSaveState = .idle
    }

    func prepareToConfirm(_ fact: CareFact) {
        guard canConfirmInformation, fact.state == .draft else { return }
        confirmationState = .idle
        confirmationReviewIssues = Self.confirmationReviewIssues(for: fact, among: facts)
    }

    var confirmationHasBlockingIssue: Bool {
        confirmationReviewIssues.contains(where: \.preventsConfirmation)
    }

    static func confirmationReviewIssues(
        for fact: CareFact,
        among facts: [CareFact],
        now: Date = Date()
    ) -> [ConfirmationReviewIssue] {
        var issues: [ConfirmationReviewIssue] = []

        if fact.validUntil <= now {
            issues.append(ConfirmationReviewIssue(kind: .expired, relatedFactID: nil, relatedSummary: nil))
        }
        if fact.start < now, !fact.wasCompleted {
            issues.append(ConfirmationReviewIssue(kind: .pastIncomplete, relatedFactID: nil, relatedSummary: nil))
        }

        let overlappingFacts = facts
            .filter { other in
                other.id != fact.id
                    && other.id != fact.correctionOfEventID
                    && other.correctionOfEventID != fact.id
                    && other.residentID == fact.residentID
                    && other.type == fact.type
                    && (other.state == .draft || other.state == .confirmed)
                    && other.validUntil > now
                    && fact.start < other.end
                    && other.start < fact.end
            }
            .sorted { $0.start < $1.start }

        issues.append(contentsOf: overlappingFacts.map { other in
            ConfirmationReviewIssue(
                kind: .overlapping,
                relatedFactID: other.id,
                relatedSummary: other.residentSummary
            )
        })
        return issues
    }

    func confirm(_ fact: CareFact) {
        guard canConfirmInformation, fact.state == .draft, !confirmationHasBlockingIssue,
              confirmationState != .publishing else {
            return
        }

        confirmationState = .publishing
        let caregiver = caregiverAccessContext?.profileDisplayName ?? "Authorized caregiver"
        Task {
            do {
                try await service.confirmFact(
                    id: fact.id,
                    expectedRevision: fact.revision,
                    caregiver: caregiver
                )
                confirmationState = .published
                loadCaregiver()
            } catch ConfirmationError.conflict, ConfirmationError.invalidState {
                confirmationState = .conflict
            } catch {
                confirmationState = .failed
            }
        }
    }

    func finishConfirmation() {
        confirmationState = .idle
        confirmationReviewIssues = []
    }

    func transition(_ fact: CareFact, action: EventLifecycleAction, reason: String?) {
        guard canConfirmInformation, eventLifecycleState != .updating else { return }
        eventLifecycleState = .updating
        let caregiver = caregiverAccessContext?.profileDisplayName ?? "Authorized caregiver"
        Task {
            do {
                try await service.transitionFact(
                    id: fact.id,
                    expectedRevision: fact.revision,
                    action: action,
                    reason: reason,
                    caregiver: caregiver
                )
                eventLifecycleState = .completed
                loadCaregiver()
            } catch EventLifecycleError.conflict, EventLifecycleError.invalidState {
                eventLifecycleState = .conflict
            } catch {
                eventLifecycleState = .failed
            }
        }
    }

    func complete(_ fact: CareFact) {
        guard canConfirmInformation, fact.state == .confirmed, !fact.wasCompleted,
              eventLifecycleState != .updating else { return }
        eventLifecycleState = .updating
        let caregiver = caregiverAccessContext?.profileDisplayName ?? "Authorized caregiver"
        Task {
            do {
                try await service.completeFact(
                    id: fact.id,
                    expectedRevision: fact.revision,
                    caregiver: caregiver
                )
                eventLifecycleState = .completed
                loadCaregiver()
            } catch EventLifecycleError.conflict, EventLifecycleError.invalidState {
                eventLifecycleState = .conflict
            } catch {
                eventLifecycleState = .failed
            }
        }
    }

    func finishEventLifecycle() {
        eventLifecycleState = .idle
    }

    func uploadEventPhoto(to fact: CareFact, data: Data, mimeType: String) {
        guard canUploadEventPhotos, data.count <= 5_242_880,
              let service = service as? any EventPhotoUploadingService else {
            eventPhotoUploadState = .failed
            return
        }
        eventPhotoUploadState = .uploading
        Task {
            do {
                try await service.uploadEventPhoto(eventID: fact.id, data: data, mimeType: mimeType)
                eventPhotoUploadState = .uploaded
                loadCaregiver()
            } catch EventPhotoUploadError.consentRequired {
                eventPhotoUploadState = .consentRequired
            } catch {
                eventPhotoUploadState = .failed
            }
        }
    }

    func finishEventPhotoUpload() {
        eventPhotoUploadState = .idle
    }

    func update(_ request: HelpRequestStatus, to lifecycle: HelpRequestLifecycle) {
        guard selectedAccessGrant?.capabilities.contains(.manageHelpRequests) == true else { return }
        Task {
            try? await service.updateHelpRequest(
                id: request.id,
                lifecycle: lifecycle,
                response: lifecycle == .acknowledged ? "Erica is checking now." : nil
            )
            loadCaregiver()
        }
    }

    func restoreDemoData() {
        Task {
            try? await service.restoreDemoData()
            loadCaregiver()
        }
    }

    private func sendAutomaticHelpRequest(question: String) {
        guard !isHelpRequestInFlight, activeRequestID == nil else { return }

        isHelpRequestInFlight = true
        let key = helpIdempotencyKey ?? UUID()
        helpIdempotencyKey = key
        helpRequestTask = Task { [weak self] in
            guard let self else { return }
            defer { isHelpRequestInFlight = false }
            do {
                let status = try await service.createHelpRequest(
                    question: question,
                    idempotencyKey: key
                )
                guard !Task.isCancelled else { return }
                activeRequestID = status.id
            } catch {
                // The answer remains visible. The resident can retry escalation explicitly.
            }
        }
    }

    static func isTodayOverviewQuestion(_ question: String) -> Bool {
        let normalized = question
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.contains("today") else { return false }
        return [
            "what have i done", "what did i do", "done so far",
            "today so far", "show me today"
        ].contains { normalized.contains($0) }
    }

    private static func shouldAutomaticallyEscalate(_ question: String) -> Bool {
        let normalized = question.lowercased()
        return [
            "dinner", "supper", "wake", "woke", "call", "called",
            "medicine", "medication", "pill", "dose"
        ].contains { normalized.contains($0) }
    }

    private func startHelpPolling(requestID: UUID) {
        helpPollingTask?.cancel()
        helpPollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled,
                      activeRequestID == requestID,
                      case .waiting = residentState else {
                    return
                }
                guard let status = try? await service.helpRequest(id: requestID) else {
                    continue
                }
                guard !Task.isCancelled, activeRequestID == requestID else { return }
                residentState = .waiting(status)
                if status.lifecycle == .closed || status.lifecycle == .failed {
                    return
                }
            }
        }
    }

    private func refreshHelpStatus(requestID: UUID) async {
        guard let status = try? await service.helpRequest(id: requestID),
              !Task.isCancelled,
              activeRequestID == requestID else {
            return
        }
        residentState = .waiting(status)
        if status.lifecycle == .closed || status.lifecycle == .failed {
            stopHelpPolling()
        }
    }

    private func handleAuthenticationFailure(_ failure: ResidentFailure) {
        if failure.kind == .authentication {
            authenticationState = .signInRequired
        }
    }

    private func stopHelpPolling() {
        helpPollingTask?.cancel()
        helpPollingTask = nil
    }

    private func cancelResidentTasks() {
        residentLoadTask?.cancel()
        questionTask?.cancel()
        helpRequestTask?.cancel()
        helpStatusRefreshTask?.cancel()
        stopHelpPolling()
        residentLoadTask = nil
        questionTask = nil
        helpRequestTask = nil
        helpStatusRefreshTask = nil
        isHelpRequestInFlight = false
    }
}
