import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class CaregiverNotificationRegistration {
    static let shared = CaregiverNotificationRegistration()

    var onDeviceToken: ((Data) -> Void)?
    var onRegistrationFailure: (() -> Void)?
    private(set) var currentDeviceToken: Data?

    private init() {}

    func requestAuthorizationAndRegister() async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        let authorized = try await center.requestAuthorization(options: [.alert, .sound])
        guard authorized else { return false }
        UIApplication.shared.registerForRemoteNotifications()
        return true
    }

    func receive(deviceToken: Data) {
        currentDeviceToken = deviceToken
        onDeviceToken?(deviceToken)
    }

    func unregister() {
        UIApplication.shared.unregisterForRemoteNotifications()
        currentDeviceToken = nil
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in
            CaregiverNotificationRegistration.shared.receive(deviceToken: deviceToken)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
        Task { @MainActor in
            CaregiverNotificationRegistration.shared.onRegistrationFailure?()
        }
    }
}

@main
struct MyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel?
    private let mode = AppMode.current
    private let startupError: String?

    init() {
        do {
            #if DEBUG
            if ProcessInfo.processInfo.environment["ASKME_UI_TESTING_RESET_SESSION"] == "1" {
                try AuthenticatedSessionStore().clear()
            }
            #endif
            let configuration = try AppConfiguration.loadForCurrentProcess()
            let isRunningUITests = ProcessInfo.processInfo.environment["ASKME_UI_TESTING"] == "1"
            let service = try AppDependencyFactory.makeService(
                configuration: configuration,
                useInMemoryLocalStore: isRunningUITests
            )
            let appModel = AppModel(
                service: service,
                notificationDeliveryMode: configuration.notificationDeliveryMode
            )
            _model = State(initialValue: appModel)
            CaregiverNotificationRegistration.shared.onDeviceToken = { [weak appModel] token in
                appModel?.registerCaregiverDeviceToken(token)
            }
            CaregiverNotificationRegistration.shared.onRegistrationFailure = { [weak appModel] in
                appModel?.remoteNotificationRegistrationFailed()
            }
            startupError = nil
        } catch {
            _model = State(initialValue: nil)
            startupError = error.localizedDescription
        }
    }

    var body: some Scene {
        WindowGroup {
            if let model {
                ContentView(model: model, mode: mode)
            } else {
                ConfigurationIssueView(message: startupError ?? "The app could not be configured.")
            }
        }
    }
}

private struct ConfigurationIssueView: View {
    let message: String

    var body: some View {
        ContentUnavailableView(
            "Configuration needed",
            systemImage: "gearshape.fill",
            description: Text(message)
        )
    }
}
