import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    let mode: AppMode

    var body: some View {
        Group {
            switch model.authenticationState {
            case .notRequired, .authenticated:
                appContent
            case .checking:
                ProgressView("Restoring this device…")
                    .controlSize(.large)
            case .signInRequired, .authenticating, .failed(_):
                DeviceConnectionView(model: model)
            }
        }
        .task {
            model.restoreAuthentication()
        }
    }

    @ViewBuilder
    private var appContent: some View {
        switch mode {
        case .resident:
            ResidentRootView(model: model)
        case .caregiver:
            CaregiverRootView(model: model)
        }
    }
}

private struct DeviceConnectionView: View {
    @Bindable var model: AppModel
    @State private var showingPasswordRecovery = false

    private var failureMessage: LocalizedStringResource? {
        guard case .failed(let failure) = model.authenticationState else { return nil }
        return switch failure {
        case .invalidCredentials:
            "The email or password was not accepted."
        case .offline:
            "This device is offline. Check the network connection and try again."
        case .server:
            "The account service is temporarily unavailable. Please try again."
        case .unavailable:
            "This device could not be connected. Please try again."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Caregiver setup", systemImage: "person.badge.key.fill")
                        .font(.title2.bold())
                    Text("A caregiver or administrator needs to connect this device before the resident can use it.")
                        .foregroundStyle(.secondary)
                }

                Section("Authorized account") {
                    TextField("Email", text: $model.signInEmail)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $model.signInPassword)
                        .textContentType(.password)
                }

                if let failureMessage {
                    Section {
                        Label(failureMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    Button {
                        model.signIn()
                    } label: {
                        if model.authenticationState == .authenticating {
                            HStack {
                                ProgressView()
                                Text("Connecting…")
                            }
                        } else {
                            Text("Connect this device")
                        }
                    }
                    .disabled(
                        model.authenticationState == .authenticating
                            || model.signInEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || model.signInPassword.isEmpty
                    )

                    Button("Forgot password?") {
                        showingPasswordRecovery = true
                    }
                    .disabled(model.authenticationState == .authenticating)
                } footer: {
                    Text("The account is used only to authorize this device. Its session is stored securely in Keychain so the resident does not need to sign in each time.")
                }
            }
            .navigationTitle("Connect device")
            .sheet(isPresented: $showingPasswordRecovery) {
                PasswordRecoveryView(model: model)
            }
        }
    }
}

private struct PasswordRecoveryView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Enter the authorized caregiver or administrator account email.")
                        .foregroundStyle(.secondary)
                    TextField("Email", text: $model.signInEmail)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                }

                switch model.passwordRecoveryState {
                case .idle, .sending:
                    Section {
                        Button {
                            model.requestPasswordReset()
                        } label: {
                            if model.passwordRecoveryState == .sending {
                                HStack {
                                    ProgressView()
                                    Text("Sending…")
                                }
                            } else {
                                Text("Send recovery email")
                            }
                        }
                        .disabled(
                            model.passwordRecoveryState == .sending
                                || model.signInEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                case .sent:
                    Section {
                        Label(
                            "If an authorized account matches that email, recovery instructions have been sent.",
                            systemImage: "envelope.badge.fill"
                        )
                        .foregroundStyle(.green)
                    }
                case .failed:
                    Section {
                        Label(
                            "Recovery instructions could not be requested. Check the network and try again.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.orange)
                        Button("Try again") {
                            model.resetPasswordRecovery()
                        }
                    }
                }
            }
            .navigationTitle("Recover account")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onDisappear {
                model.resetPasswordRecovery()
            }
        }
    }
}

@MainActor
private enum PreviewFactory {
    static func model() -> AppModel {
        do {
            return AppModel(service: try LocalCompanionService(inMemory: true))
        } catch {
            fatalError("Unable to create preview database: \(error)")
        }
    }
}

#Preview("Resident") {
    ContentView(model: PreviewFactory.model(), mode: .resident)
}

#Preview("Caregiver") {
    ContentView(model: PreviewFactory.model(), mode: .caregiver)
}
