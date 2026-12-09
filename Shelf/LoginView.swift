import SwiftUI
import ShelfCore

struct LoginView: View {
    @Environment(ShelfModel.self) private var model
    @State private var kind: SourceKind = .kavita
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isSigningIn = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Source", selection: $kind) {
                        ForEach(SourceKind.allCases) { source in
                            Text(source.title).tag(source)
                        }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(kind == .kavita
                          ? "Comics, EPUBs, and PDFs from a Kavita server."
                          : "Audiobooks from an Audiobookshelf server. Generic OPDS is not included yet.")
                }

                Section {
                    TextField("Server", text: $server, prompt: Text(kind.serverPrompt))
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                } header: {
                    Text(kind.title)
                } footer: {
                    Text("Shelf stores each server account in the iOS Keychain. You can add more sources later from Settings.")
                }

                Section {
                    Toggle("Allow untrusted certificates", isOn: Bindable(model).allowUntrustedCertificates)
                } footer: {
                    Text("Turn this on for a server that uses a self-signed HTTPS certificate.")
                }

                if let message = errorMessage ?? model.loginMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Shelf")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sign In") { signIn() }
                        .disabled(!canSubmit)
                }
            }
            .overlay {
                if isSigningIn {
                    ProgressView("Signing in")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .onAppear {
                kind = model.prefilledSource
                if server.isEmpty { server = model.prefilledServer }
                if username.isEmpty { username = model.prefilledUsername }
            }
            .onChange(of: kind) { _, newKind in
                if server.isEmpty || server == SourceKind.kavita.serverPrompt || server == SourceKind.audiobookshelf.serverPrompt {
                    // Keep whatever the user typed; only swap empty prompt context.
                    _ = newKind
                }
            }
        }
    }

    private var canSubmit: Bool {
        !isSigningIn
            && !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    private func signIn() {
        errorMessage = nil
        isSigningIn = true
        Task {
            do {
                try await model.signIn(server: server, username: username, password: password, kind: kind)
            } catch {
                errorMessage = error.localizedDescription
            }
            isSigningIn = false
        }
    }
}
