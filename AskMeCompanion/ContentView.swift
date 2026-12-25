import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    let mode: AppMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch model.authenticationState {
            case .notRequired, .authenticated:
                appContent
            case .checking:
                ProgressView("Restoring this device…")
                    .controlSize(.large)
            case .signInRequired, .authenticating, .failed(_):
                DeviceConnectionView(model: model, mode: mode)
            }
        }
        .task {
            model.restoreAuthentication()
        }
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
            }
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
    let mode: AppMode
    @State private var showingPasswordRecovery = false
    @State private var showingRegistration = false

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
                    Label(
                        mode == .caregiver ? "Caregiver sign in" : "Resident device setup",
                        systemImage: mode == .caregiver ? "person.badge.key.fill" : "ipad.and.iphone"
                    )
                        .font(.title2.bold())
                    Text(
                        mode == .caregiver
                            ? "Sign in with an account that has access to the resident's care information."
                            : "A caregiver or administrator needs to connect this device before the resident can use it."
                    )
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
                    TextField("Invitation code (if provided)", text: $model.invitationToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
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
                            Text(mode == .caregiver ? "Sign in" : "Connect this device")
                        }
                    }
                    .disabled(
                        model.authenticationState == .authenticating
                            || model.signInEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || model.signInPassword.isEmpty
                    )

                    Button("Create account") {
                        showingRegistration = true
                    }
                    .disabled(model.authenticationState == .authenticating)

                    Button("Forgot password?") {
                        showingPasswordRecovery = true
                    }
                    .disabled(model.authenticationState == .authenticating)
                } footer: {
                    Text("The account is used only to authorize this device. Its session is stored securely in Keychain so the resident does not need to sign in each time.")
                }
            }
            .navigationTitle(mode == .caregiver ? "Care Team" : "Connect device")
            .sheet(isPresented: $showingPasswordRecovery) {
                PasswordRecoveryView(model: model)
            }
            .sheet(isPresented: $showingRegistration) {
                AccountRegistrationView(model: model)
            }
        }
    }
}

private struct AccountRegistrationView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Creating an account does not grant access to a resident. An authorized invitation is still required.")
                        .foregroundStyle(.secondary)
                }
                Section("Account") {
                    TextField("Display name", text: $model.registrationDisplayName)
                        .textContentType(.name)
                    TextField("Email", text: $model.signInEmail)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $model.signInPassword)
                        .textContentType(.newPassword)
                    Text("Use at least 8 characters.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Create account") { model.register() }
                        .disabled(
                            model.accountCreationState == .creating
                                || model.registrationDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || model.signInEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || model.signInPassword.count < 8
                        )
                }
                if model.accountCreationState == .emailConfirmationRequired {
                    Section {
                        Label("Check your email to confirm the account, then sign in and enter your invitation code.", systemImage: "envelope.badge.fill")
                            .foregroundStyle(.green)
                    }
                } else if model.accountCreationState == .failed {
                    Section {
                        Label("The account could not be created.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Create account")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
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
                case .sent, .completing:
                    Section {
                        Label(
                            "If an account matches that email, a recovery code has been sent.",
                            systemImage: "envelope.badge.fill"
                        )
                        .foregroundStyle(.green)
                        TextField("Recovery code", text: $model.passwordRecoveryToken)
                            .textContentType(.oneTimeCode)
                        SecureField("New password", text: $model.recoveredPassword)
                            .textContentType(.newPassword)
                        Button("Set new password") { model.completePasswordRecovery() }
                            .disabled(
                                model.passwordRecoveryState == .completing
                                    || model.passwordRecoveryToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || model.recoveredPassword.count < 8
                            )
                    }
                case .completed:
                    Section {
                        Label("Your password has been updated and this device is signed in.", systemImage: "checkmark.circle.fill")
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
