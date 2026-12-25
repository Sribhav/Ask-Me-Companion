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
        case completing
        case completed
        case failed
    }

    enum AccountCreationState: Equatable {
        case idle
        case creating
        case emailConfirmationRequired
        case failed
    }

    enum AccessAdministrationState: Equatable {
        case idle
        case loading
        case ready
        case saving
        case failed
    }

    enum CaregiverAccessState: Equatable {
        case idle
        case loading
        case ready
        case denied
        case failed
    }

    enum CaregiverLiveStatus: Equatable {
        case connecting
        case live
        case paused
    }

    enum HelpRequestActionState: Equatable {
        case idle
        case saving
        case saved
        case failed
    }

    enum NotificationRegistrationState: Equatable {
        case idle
        case requesting
        case registered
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

    enum PhotoConsentState: Equatable {
        case idle
        case loading
        case ready
        case saving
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
        case followUp
        case capturing
        case resolving(String)
        case answer(ResidentAnswer)
        case conversation(ConversationTurnResponse)
        case today
        case waiting(HelpRequestStatus)
        case failure(ResidentFailure)
    }

    let service: any CompanionService
    let conversationCoordinator: ConversationCoordinator?
    let notificationDeliveryMode: NotificationDeliveryMode
    var authenticationState: AuthenticationState
    var signInEmail = ""
    var signInPassword = ""
    var registrationDisplayName = ""
    var accountCreationState: AccountCreationState = .idle
    var invitationToken = ""
    var passwordRecoveryToken = ""
    var recoveredPassword = ""
    var passwordRecoveryState: PasswordRecoveryState = .idle
    var accessAdministrationState: AccessAdministrationState = .idle
    var managedAccess: [ManagedResidentAccess] = []
    var accessInvitations: [AccessInvitation] = []
    var createdAccessInvitation: CreatedAccessInvitation?
    var snapshot: ResidentSnapshot?
    var snapshotState: ResidentSnapshotState = .idle
    var residentState: ResidentState = .idle
    var question = ""
    var caregiverAccessState: CaregiverAccessState = .idle
    var caregiverAccessContext: CaregiverAccessContext?
    var selectedAccessGrant: ResidentAccessGrant?
    var caregiverLiveStatus: CaregiverLiveStatus = .connecting
    var isCaregiverAvailable = true
    var helpRequestActionState: HelpRequestActionState = .idle
    var notificationRegistrationState: NotificationRegistrationState = .idle
    var facts: [CareFact] = []
    var residentSafeFacts: [CareFact] = []
    var upcomingShifts: [CaregiverShift] = []
    var confirmationReviewIssues: [ConfirmationReviewIssue] = []
    var decisionHistory: [StaffDecisionHistoryItem] = []
    var unresolvedDecisions: [StaffDecisionHistoryItem] = []
    var requests: [HelpRequestStatus] = []
    var notificationDeliveryAttempts: [UUID: [NotificationDeliveryAttempt]] = [:]
    var helpTransferTargets: [HelpTransferTarget] = []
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
    var photoConsentState: PhotoConsentState = .idle
    var isPhotoConsentEnabled = false
    var imageQuestionConsentState: PhotoConsentState = .idle
    var isImageQuestionConsentEnabled = false
    var imageQuestionAuthorizationState: PhotoConsentState = .idle
    var areImageQuestionsAuthorized = false

    private let conversationSessionID = UUID()
    private var helpIdempotencyKey: UUID?
    private var activeRequestID: UUID?
    private var isHelpRequestInFlight = false
    private var residentLoadTask: Task<Void, Never>?
    private var questionTask: Task<Void, Never>?
    private var helpRequestTask: Task<Void, Never>?
    private var helpStatusRefreshTask: Task<Void, Never>?
    private var helpPollingTask: Task<Void, Never>?
    private var caregiverLiveRefreshTask: Task<Void, Never>?
    private var caregiverRefreshGeneration = 0

    var hasActiveHelpRequest: Bool {
        activeRequestID != nil
    }

    static func upcomingShifts(from shifts: [CaregiverShift], now: Date = Date()) -> [CaregiverShift] {
        shifts
            .filter { $0.endsAt > now && $0.endsAt > $0.startsAt }
            .sorted { $0.startsAt < $1.startsAt }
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

    var canAdministerAccess: Bool {
        service is any AccessAdministrationService
            && selectedAccessGrant?.capabilities.contains(.administerAccess) == true
    }

    var canAdministerPhotoConsent: Bool {
        service is any PhotoConsentAdministrationService
            && selectedAccessGrant?.capabilities.contains(.administerAccess) == true
    }

    var canAdministerImageQuestionConsent: Bool {
        service is any ImageQuestionConsentAdministrationService
            && selectedAccessGrant?.capabilities.contains(.administerAccess) == true
    }

    init(
        service: any CompanionService,
        notificationDeliveryMode: NotificationDeliveryMode = .inAppOnly
    ) {
        self.service = service
        self.conversationCoordinator = service is any ConversationService
            ? ConversationCoordinator(
                service: service,
                conversationService: service as? any ConversationService
            )
            : nil
        self.notificationDeliveryMode = notificationDeliveryMode
        authenticationState = service is any DeviceAuthenticationService ? .checking : .notRequired
    }

    var arePushNotificationsEnabled: Bool {
        notificationDeliveryMode == .apns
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
                let pendingInvitation = invitationToken.trimmingCharacters(in: .whitespacesAndNewlines)
                if !pendingInvitation.isEmpty,
                   let accessService = service as? any AccessAdministrationService {
                    try await accessService.acceptAccessInvitation(
                        token: pendingInvitation,
                        deviceIdentifierHash: nil
                    )
                    invitationToken = ""
                }
                signInPassword = ""
                authenticationState = .authenticated
                loadResident()
            } catch {
                signInPassword = ""
                authenticationState = .failed(Self.authenticationFailure(for: error))
            }
        }
    }

    func register() {
        guard let authenticationService = service as? any DeviceAuthenticationService,
              accountCreationState != .creating else { return }
        let email = signInEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = registrationDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !name.isEmpty, signInPassword.count >= 8 else { return }

        accountCreationState = .creating
        let password = signInPassword
        Task { [weak self] in
            guard let self else { return }
            do {
                let outcome = try await authenticationService.register(
                    email: email,
                    password: password,
                    displayName: name
                )
                signInPassword = ""
                switch outcome {
                case .authenticated:
                    authenticationState = .authenticated
                    accountCreationState = .idle
                case .emailConfirmationRequired:
                    accountCreationState = .emailConfirmationRequired
                }
            } catch {
                signInPassword = ""
                accountCreationState = .failed
            }
        }
    }

    func acceptInvitation() {
        guard let accessService = service as? any AccessAdministrationService else { return }
        let token = invitationToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        accessAdministrationState = .saving
        Task { [weak self] in
            guard let self else { return }
            do {
                try await accessService.acceptAccessInvitation(token: token, deviceIdentifierHash: nil)
                invitationToken = ""
                accessAdministrationState = .ready
                loadCaregiver()
            } catch {
                accessAdministrationState = .failed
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

    func completePasswordRecovery() {
        guard let authenticationService = service as? any DeviceAuthenticationService,
              passwordRecoveryState != .completing else { return }
        let email = signInEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = passwordRecoveryToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !token.isEmpty, recoveredPassword.count >= 8 else { return }

        passwordRecoveryState = .completing
        let password = recoveredPassword
        Task { [weak self] in
            guard let self else { return }
            do {
                try await authenticationService.completePasswordRecovery(
                    email: email,
                    token: token,
                    newPassword: password
                )
                passwordRecoveryToken = ""
                recoveredPassword = ""
                passwordRecoveryState = .completed
                authenticationState = .authenticated
            } catch {
                recoveredPassword = ""
                passwordRecoveryState = .failed
            }
        }
    }

    func resetPasswordRecovery() {
        passwordRecoveryToken = ""
        recoveredPassword = ""
        passwordRecoveryState = .idle
    }

    func prepareForSignIn() {
        authenticationState = .signInRequired
    }

    func deactivateAccount() {
        guard let authenticationService = service as? any DeviceAuthenticationService else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                if arePushNotificationsEnabled,
                   let notificationService = service as? any NotificationEndpointService,
                   let tokenData = CaregiverNotificationRegistration.shared.currentDeviceToken {
                    try? await notificationService.revokeNotificationEndpoint(
                        deviceToken: Self.deviceTokenString(tokenData)
                    )
                }
                try await authenticationService.deactivateAccount()
                if arePushNotificationsEnabled {
                    CaregiverNotificationRegistration.shared.unregister()
                }
                cancelResidentTasks()
                snapshot = nil
                clearCaregiverData()
                authenticationState = .signInRequired
            } catch {
                authenticationState = .failed(Self.authenticationFailure(for: error))
            }
        }
    }

    func signOut() {
        guard let authenticationService = service as? any DeviceAuthenticationService else { return }
        if arePushNotificationsEnabled,
           let notificationService = service as? any NotificationEndpointService,
           let tokenData = CaregiverNotificationRegistration.shared.currentDeviceToken {
            let token = Self.deviceTokenString(tokenData)
            Task { [weak self] in
                try? await notificationService.revokeNotificationEndpoint(deviceToken: token)
                self?.completeSignOut(using: authenticationService)
            }
            return
        }
        completeSignOut(using: authenticationService)
    }

    private func completeSignOut(using authenticationService: any DeviceAuthenticationService) {
        do {
            try authenticationService.signOut()
            if arePushNotificationsEnabled {
                CaregiverNotificationRegistration.shared.unregister()
            }
            cancelResidentTasks()
            stopCaregiverLiveUpdates()
            snapshot = nil
            snapshotState = .idle
            residentState = .idle
            clearCaregiverData()
            signInEmail = ""
            signInPassword = ""
            authenticationState = .signInRequired
        } catch {
            authenticationState = .failed(.unavailable)
        }
    }

    private static func deviceTokenString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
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
                await loadImageQuestionAuthorization()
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
        guard residentState == .idle || residentState == .followUp else { return }
        residentState = .capturing
    }

    func updateTranscript(_ transcript: String) {
        question = transcript
        if (residentState == .idle || residentState == .followUp) && !transcript.isEmpty {
            residentState = .capturing
        }
    }

    func submit(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        questionTask?.cancel()
        stopHelpPolling()
        helpRequestTask?.cancel()
        helpIdempotencyKey = nil
        activeRequestID = nil
        question = trimmed
        if Self.isTodayOverviewQuestion(trimmed) {
            showToday()
            return
        }
        residentState = .resolving(trimmed)
        questionTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let conversationCoordinator {
                    let response = try await conversationCoordinator.send(
                        utterance: trimmed,
                        sessionID: conversationSessionID,
                        residentTimeZoneIdentifier: TimeZone.current.identifier
                    )
                    guard !Task.isCancelled else { return }
                    if response.intent == .todaySummary,
                       response.queryPlan?.dateScope == .today {
                        showToday()
                        return
                    }
                    if let answer = response.residentAnswer {
                        residentState = .answer(answer)
                        if answer.nextAction == .askPerson,
                           Self.shouldAutomaticallyEscalate(trimmed) {
                            sendAutomaticHelpRequest(question: trimmed)
                        }
                    } else {
                        residentState = .conversation(response)
                    }
                } else {
                    let answer = try await service.ask(trimmed)
                    guard !Task.isCancelled else { return }
                    residentState = .answer(answer)
                    if answer.nextAction == .askPerson,
                       Self.shouldAutomaticallyEscalate(trimmed) {
                        sendAutomaticHelpRequest(question: trimmed)
                    }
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

    func submitImageQuestion(_ jpegData: Data) {
        guard residentState == .idle else { return }
        questionTask?.cancel()
        stopHelpPolling()
        helpRequestTask?.cancel()
        helpIdempotencyKey = nil
        activeRequestID = nil
        question = "What is this?"
        residentState = .resolving(question)

        questionTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let authorizationService = service as? any ImageQuestionAuthorizationService,
                      try await authorizationService.imageQuestionsAuthorized() else {
                    areImageQuestionsAuthorized = false
                    imageQuestionAuthorizationState = .ready
                    residentState = .answer(imageQuestionAnswer(
                        text: "Image questions haven’t been authorized for you yet.",
                        detail: "An administrator can record permission after checking with you or your authorized representative.",
                        needsHuman: true
                    ))
                    return
                }

                let result = try await ImageQuestionAnalyzer.classify(jpegData: jpegData)
                guard !Task.isCancelled else { return }
                switch result {
                case .identified(let label):
                    residentState = .answer(imageQuestionAnswer(
                        text: "This looks like \(label).",
                        detail: "The picture was checked on this device and was not saved.",
                        needsHuman: false
                    ))
                case .needsHuman(let message):
                    residentState = .answer(imageQuestionAnswer(
                        text: message,
                        detail: "The picture was checked on this device and was not saved.",
                        needsHuman: true
                    ))
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                residentState = .answer(imageQuestionAnswer(
                    text: "I couldn’t identify that picture safely.",
                    detail: "I can ask a caregiver to look with you.",
                    needsHuman: true
                ))
            }
        }
    }

    private func loadImageQuestionAuthorization() async {
        guard let authorizationService = service as? any ImageQuestionAuthorizationService else {
            areImageQuestionsAuthorized = false
            imageQuestionAuthorizationState = .idle
            return
        }
        imageQuestionAuthorizationState = .loading
        do {
            areImageQuestionsAuthorized = try await authorizationService.imageQuestionsAuthorized()
            imageQuestionAuthorizationState = .ready
        } catch {
            areImageQuestionsAuthorized = false
            imageQuestionAuthorizationState = .failed
        }
    }

    private func imageQuestionAnswer(
        text: String,
        detail: String,
        needsHuman: Bool
    ) -> ResidentAnswer {
        ResidentAnswer(
            decisionID: UUID(),
            outcome: needsHuman ? .needsHuman : .confirmed,
            residentText: text,
            residentDetail: detail,
            location: nil,
            confirmationSource: nil,
            confirmationTime: nil,
            freshness: ServiceFreshness(dataAsOf: Date(), source: .local, isStale: false),
            nextAction: needsHuman ? .askPerson : .none
        )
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

    func editCurrentQuestion() {
        cancelResidentTasks()
        helpIdempotencyKey = nil
        activeRequestID = nil
        residentState = .idle
    }

    func startFollowUp() {
        cancelResidentTasks()
        question = ""
        helpIdempotencyKey = nil
        activeRequestID = nil
        residentState = .followUp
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
        stopCaregiverLiveUpdates()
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
                isCaregiverAvailable = (try? await service.caregiverAvailability()) ?? true
                caregiverAccessState = .ready
                startCaregiverLiveUpdates(for: grant)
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

    private func refreshCaregiverData() {
        guard let grant = selectedAccessGrant, grant.isActive() else {
            loadCaregiver()
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await loadCaregiverData(for: grant)
                caregiverLiveStatus = .live
            } catch SupabaseServiceError.caregiverOperationUnavailable {
                loadCaregiver()
            } catch {
                caregiverLiveStatus = .paused
            }
        }
    }

    func selectCaregiverResident(_ grant: ResidentAccessGrant) {
        guard grant.isActive(),
              caregiverAccessContext?.grants.contains(where: { $0.id == grant.id }) == true,
              grant.id != selectedAccessGrant?.id else {
            return
        }

        stopCaregiverLiveUpdates()
        selectedAccessGrant = grant
        caregiverAccessState = .loading
        Task {
            do {
                try service.selectCaregiverResident(grant.residentID)
                try await loadCaregiverData(for: grant)
                isCaregiverAvailable = (try? await service.caregiverAvailability()) ?? true
                caregiverAccessState = .ready
                startCaregiverLiveUpdates(for: grant)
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
        if let shiftService = service as? any CaregiverShiftService {
            let loadedShifts = try await shiftService.caregiverShifts()
            upcomingShifts = Self.upcomingShifts(from: loadedShifts)
        } else {
            upcomingShifts = []
        }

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
                await loadNotificationDeliveryAttempts()
                await loadHelpTransferTargets()
            } catch SupabaseServiceError.caregiverOperationUnavailable {
                requests = []
                notificationDeliveryAttempts = [:]
                helpTransferTargets = []
            }
        } else {
            requests = []
            notificationDeliveryAttempts = [:]
            helpTransferTargets = []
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

        if grant.capabilities.contains(.administerAccess),
           let accessService = service as? any AccessAdministrationService {
            accessAdministrationState = .loading
            do {
                managedAccess = try await accessService.managedResidentAccess()
                accessInvitations = try await accessService.accessInvitations()
                accessAdministrationState = .ready
            } catch {
                managedAccess = []
                accessInvitations = []
                accessAdministrationState = .failed
            }
        } else {
            managedAccess = []
            accessInvitations = []
            accessAdministrationState = .idle
        }

        if grant.capabilities.contains(.administerAccess),
           let consentService = service as? any PhotoConsentAdministrationService {
            photoConsentState = .loading
            do {
                isPhotoConsentEnabled = try await consentService.photoConsentEnabled()
                photoConsentState = .ready
            } catch {
                isPhotoConsentEnabled = false
                photoConsentState = .failed
            }
        } else {
            isPhotoConsentEnabled = false
            photoConsentState = .idle
        }


        if grant.capabilities.contains(.administerAccess),
           let consentService = service as? any ImageQuestionConsentAdministrationService {
            imageQuestionConsentState = .loading
            do {
                isImageQuestionConsentEnabled = try await consentService.imageQuestionConsentEnabled()
                imageQuestionConsentState = .ready
            } catch {
                isImageQuestionConsentEnabled = false
                imageQuestionConsentState = .failed
            }
        } else {
            isImageQuestionConsentEnabled = false
            imageQuestionConsentState = .idle
        }
    }

    private func loadNotificationDeliveryAttempts() async {
        guard let deliveryService = service as? any NotificationDeliveryAttemptService else {
            notificationDeliveryAttempts = [:]
            return
        }
        var attemptsByRequest: [UUID: [NotificationDeliveryAttempt]] = [:]
        for request in requests {
            attemptsByRequest[request.id] = (try? await deliveryService.notificationDeliveryAttempts(for: request.id)) ?? []
        }
        notificationDeliveryAttempts = attemptsByRequest
    }

    private func loadHelpTransferTargets() async {
        guard let transferService = service as? any HelpRequestTransferService else {
            helpTransferTargets = []
            return
        }
        helpTransferTargets = (try? await transferService.eligibleHelpTransferTargets()) ?? []
    }

    func createAccessInvitation(
        email: String,
        relationship: AccessRelationship,
        capabilities: Set<ResidentCapability>
    ) {
        guard let accessService = service as? any AccessAdministrationService,
              canAdministerAccess else { return }
        accessAdministrationState = .saving
        Task { [weak self] in
            guard let self else { return }
            do {
                createdAccessInvitation = try await accessService.createAccessInvitation(
                    email: email,
                    relationship: relationship,
                    capabilities: capabilities
                )
                managedAccess = try await accessService.managedResidentAccess()
                accessInvitations = try await accessService.accessInvitations()
                accessAdministrationState = .ready
            } catch {
                accessAdministrationState = .failed
            }
        }
    }

    func updateResidentAccess(_ access: ManagedResidentAccess, action: ResidentAccessAction) {
        guard let accessService = service as? any AccessAdministrationService,
              canAdministerAccess else { return }
        accessAdministrationState = .saving
        Task { [weak self] in
            guard let self else { return }
            do {
                try await accessService.updateResidentAccess(id: access.id, action: action)
                managedAccess = try await accessService.managedResidentAccess()
                accessAdministrationState = .ready
            } catch {
                accessAdministrationState = .failed
            }
        }
    }

    func revokeAccessInvitation(_ invitation: AccessInvitation) {
        guard let accessService = service as? any AccessAdministrationService,
              canAdministerAccess else { return }
        accessAdministrationState = .saving
        Task { [weak self] in
            guard let self else { return }
            do {
                try await accessService.revokeAccessInvitation(id: invitation.id)
                accessInvitations = try await accessService.accessInvitations()
                accessAdministrationState = .ready
            } catch {
                accessAdministrationState = .failed
            }
        }
    }

    func clearCreatedAccessInvitation() {
        createdAccessInvitation = nil
    }

    func setPhotoConsentEnabled(_ enabled: Bool) {
        guard let consentService = service as? any PhotoConsentAdministrationService,
              canAdministerPhotoConsent,
              photoConsentState != .saving else { return }
        photoConsentState = .saving
        Task { [weak self] in
            guard let self else { return }
            do {
                isPhotoConsentEnabled = try await consentService.setPhotoConsentEnabled(enabled)
                photoConsentState = .ready
            } catch {
                photoConsentState = .failed
            }
        }
    }

    func setImageQuestionConsentEnabled(_ enabled: Bool) {
        guard let consentService = service as? any ImageQuestionConsentAdministrationService,
              canAdministerImageQuestionConsent,
              imageQuestionConsentState != .saving else { return }
        imageQuestionConsentState = .saving
        Task { [weak self] in
            guard let self else { return }
            do {
                isImageQuestionConsentEnabled = try await consentService.setImageQuestionConsentEnabled(enabled)
                imageQuestionConsentState = .ready
            } catch {
                imageQuestionConsentState = .failed
            }
        }
    }

    func setCaregiverAvailability(_ isAvailable: Bool) {
        guard selectedAccessGrant?.capabilities.contains(.manageHelpRequests) == true else { return }
        let previousValue = isCaregiverAvailable
        isCaregiverAvailable = isAvailable
        Task { [weak self] in
            guard let self else { return }
            do {
                try await service.setCaregiverAvailability(isAvailable)
            } catch {
                isCaregiverAvailable = previousValue
            }
        }
    }

    func requestCaregiverNotifications() {
        guard arePushNotificationsEnabled,
              service is any NotificationEndpointService,
              notificationRegistrationState != .requesting else { return }
        notificationRegistrationState = .requesting
        Task { [weak self] in
            guard let self else { return }
            do {
                let authorized = try await CaregiverNotificationRegistration.shared.requestAuthorizationAndRegister()
                if !authorized {
                    notificationRegistrationState = .denied
                }
            } catch {
                notificationRegistrationState = .failed
            }
        }
    }

    func registerCaregiverDeviceToken(_ data: Data) {
        guard arePushNotificationsEnabled,
              authenticationState == .authenticated,
              let notificationService = service as? any NotificationEndpointService,
              let bundleID = Bundle.main.bundleIdentifier else { return }
        let token = Self.deviceTokenString(data)
        #if DEBUG
        let environment = APNsEnvironment.sandbox
        #else
        let environment = APNsEnvironment.production
        #endif
        Task { [weak self] in
            guard let self else { return }
            do {
                try await notificationService.registerNotificationEndpoint(
                    deviceToken: token,
                    environment: environment,
                    bundleID: bundleID
                )
                notificationRegistrationState = .registered
            } catch {
                notificationRegistrationState = .failed
            }
        }
    }

    func remoteNotificationRegistrationFailed() {
        guard arePushNotificationsEnabled else { return }
        notificationRegistrationState = .failed
    }

    private func startCaregiverLiveUpdates(for grant: ResidentAccessGrant) {
        stopCaregiverLiveUpdates()
        caregiverRefreshGeneration += 1
        let generation = caregiverRefreshGeneration
        caregiverLiveStatus = .connecting
        if let streamingService = service as? any CaregiverChangeStreamingService {
            caregiverLiveRefreshTask = Task { [weak self] in
                guard let self else { return }
                for await change in streamingService.caregiverChanges() {
                    guard !Task.isCancelled,
                          generation == caregiverRefreshGeneration,
                          selectedAccessGrant?.id == grant.id else { return }
                    switch change {
                    case .connected:
                        caregiverLiveStatus = .live
                    case .connectionLost:
                        caregiverLiveStatus = .paused
                        try? await Task.sleep(for: .seconds(5))
                        guard !Task.isCancelled,
                              generation == caregiverRefreshGeneration,
                              selectedAccessGrant?.id == grant.id else { return }
                        try? await loadCaregiverData(for: grant)
                    case .facts, .decisions, .requests, .audit, .access:
                        do {
                            try await loadCaregiverData(for: grant)
                            caregiverLiveStatus = .live
                        } catch {
                            caregiverLiveStatus = .paused
                        }
                    }
                }
            }
            return
        }

        caregiverLiveStatus = .live
        caregiverLiveRefreshTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled,
                          generation == caregiverRefreshGeneration,
                          selectedAccessGrant?.id == grant.id else { return }
                    try await loadCaregiverData(for: grant)
                    caregiverLiveStatus = .live
                } catch is CancellationError {
                    return
                } catch {
                    caregiverLiveStatus = .paused
                }
            }
        }
    }

    func pauseCaregiverLiveUpdates() {
        stopCaregiverLiveUpdates()
        if caregiverAccessState == .ready {
            caregiverLiveStatus = .connecting
        }
    }

    private func stopCaregiverLiveUpdates() {
        caregiverLiveRefreshTask?.cancel()
        caregiverLiveRefreshTask = nil
        (service as? any CaregiverChangeStreamingService)?.stopCaregiverChanges()
        caregiverRefreshGeneration += 1
    }

    private func clearCaregiverData() {
        stopCaregiverLiveUpdates()
        facts = []
        residentSafeFacts = []
        upcomingShifts = []
        decisionHistory = []
        unresolvedDecisions = []
        requests = []
        notificationDeliveryAttempts = [:]
        helpTransferTargets = []
        auditEntries = []
        managedAccess = []
        accessInvitations = []
        createdAccessInvitation = nil
        accessAdministrationState = .idle
        isPhotoConsentEnabled = false
        photoConsentState = .idle
        isImageQuestionConsentEnabled = false
        imageQuestionConsentState = .idle
        auditActorFilter = ""
        auditActionFilter = ""
        auditDateRange = .all
        caregiverLiveStatus = .connecting
        helpRequestActionState = .idle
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
                refreshCaregiverData()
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
                refreshCaregiverData()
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
                refreshCaregiverData()
            } catch EventLifecycleError.conflict, EventLifecycleError.invalidState {
                eventLifecycleState = .conflict
            } catch {
                eventLifecycleState = .failed
            }
        }
    }

    func complete(_ fact: CareFact, actualOccurrenceAt: Date? = nil) {
        guard canConfirmInformation, fact.state == .confirmed, !fact.wasCompleted,
              eventLifecycleState != .updating else { return }
        eventLifecycleState = .updating
        let caregiver = caregiverAccessContext?.profileDisplayName ?? "Authorized caregiver"
        Task {
            do {
                try await service.completeFact(
                    id: fact.id,
                    expectedRevision: fact.revision,
                    actualOccurrenceAt: actualOccurrenceAt,
                    caregiver: caregiver
                )
                eventLifecycleState = .completed
                refreshCaregiverData()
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
                refreshCaregiverData()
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

    func acknowledge(_ request: HelpRequestStatus) {
        performHelpRequestAction { try await self.service.acknowledgeHelpRequest(id: request.id) }
    }

    func respond(to request: HelpRequestStatus, with response: String) {
        let cleaned = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        performHelpRequestAction { try await self.service.respondToHelpRequest(id: request.id, response: cleaned) }
    }

    func transferToCareTeam(_ request: HelpRequestStatus) {
        performHelpRequestAction {
            try await self.service.transferHelpRequestToCareTeam(
                id: request.id,
                reason: "Transferred by caregiver"
            )
        }
    }

    func transfer(_ request: HelpRequestStatus, to target: HelpTransferTarget) {
        guard let transferService = service as? any HelpRequestTransferService else {
            helpRequestActionState = .failed
            return
        }
        performHelpRequestAction {
            try await transferService.transferHelpRequest(
                id: request.id,
                to: target.id,
                reason: "Transferred by caregiver"
            )
        }
    }

    func close(_ request: HelpRequestStatus) {
        performHelpRequestAction { try await self.service.closeHelpRequest(id: request.id) }
    }

    func resetHelpRequestActionState() {
        helpRequestActionState = .idle
    }

    private func performHelpRequestAction(_ operation: @escaping @MainActor () async throws -> Void) {
        guard selectedAccessGrant?.capabilities.contains(.manageHelpRequests) == true,
              helpRequestActionState != .saving else { return }
        helpRequestActionState = .saving
        Task { [weak self] in
            guard let self else { return }
            do {
                try await operation()
                if let grant = selectedAccessGrant {
                    try await loadCaregiverData(for: grant)
                }
                helpRequestActionState = .saved
            } catch {
                helpRequestActionState = .failed
            }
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
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let hasTodayScope = normalized.contains("today")
            || normalized.contains("my day")
            || normalized.contains("day so far")
        guard hasTodayScope else { return false }

        return [
            "what happened today",
            "what has happened today",
            "what have i done",
            "what did i do",
            "what did i do today",
            "what have i done today",
            "done so far",
            "today so far",
            "show me today",
            "show me my day",
            "tell me about my day",
            "how did my day go",
            "what's for today",
            "whats for today",
            "what is for today",
            "what do i have today",
            "what's happening today",
            "whats happening today",
            "what is happening today"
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
