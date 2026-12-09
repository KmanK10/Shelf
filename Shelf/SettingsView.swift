import SwiftUI
import ShelfCore

struct SettingsView: View {
    @Environment(ShelfModel.self) private var model
    @State private var confirmSignOut = false
    @State private var confirmSignOutAll = false
    @State private var showAddSource = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Sources") {
                    ForEach(model.accounts) { account in
                        Button {
                            Task { await model.switchAccount(id: account.id) }
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: account.kind == .kavita ? "books.vertical" : "headphones")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.accountLabel)
                                        .foregroundStyle(.primary)
                                    Text(account.serverURL)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if account.id == model.session?.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }

                    Button {
                        showAddSource = true
                    } label: {
                        Label("Add Source", systemImage: "plus.circle")
                    }
                }

                if let session = model.session {
                    Section("Active account") {
                        LabeledContent("Username", value: session.username)
                        LabeledContent("Server", value: session.serverURL)
                        LabeledContent("Source", value: session.sourceTitle)
                        if let version = session.kavitaVersion, !version.isEmpty {
                            LabeledContent("Version", value: version)
                        }
                    }
                }

                Section {
                    Picker("Appearance", selection: Bindable(model).appearance) {
                        ForEach(AppAppearance.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } header: {
                    Text("Display")
                } footer: {
                    Text("System follows your phone. Choose Light if you want white book pages while the phone stays in Dark Mode.")
                }

                if model.isKavitaSession {
                    Section {
                        Picker("Reading direction", selection: Bindable(model).readingDirection) {
                            ForEach(ReadingDirection.allCases) { direction in
                                Text(direction.title).tag(direction)
                            }
                        }
                    } header: {
                        Text("Comics and PDF")
                    } footer: {
                        Text("Right to left is for manga. EPUBs follow the book’s own order. Progress is saved through Kavita’s KOReader sync, so a Kindle running KOReader stays on the same page.")
                    }
                }

                Section {
                    Toggle("Allow untrusted certificates", isOn: Bindable(model).allowUntrustedCertificates)
                } footer: {
                    Text("Use this for a self-signed HTTPS certificate on your server.")
                }

                Section {
                    Button("Sign Out", role: .destructive) {
                        confirmSignOut = true
                    }
                    if model.accounts.count > 1 {
                        Button("Sign Out of All Sources", role: .destructive) {
                            confirmSignOutAll = true
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Sign out of this source?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) { model.signOut() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Shelf removes this account from the Keychain. Other saved sources stay signed in.")
            }
            .confirmationDialog("Sign out of every source?", isPresented: $confirmSignOutAll, titleVisibility: .visible) {
                Button("Sign Out All", role: .destructive) { model.signOutAll() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Shelf removes every saved server, password, and token from the Keychain.")
            }
            .sheet(isPresented: $showAddSource) {
                AddSourceSheet()
            }
        }
    }
}

private struct AddSourceSheet: View {
    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: SourceKind = .audiobookshelf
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
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sign In") { signIn() }
                        .disabled(isSigningIn || server.isEmpty || username.isEmpty || password.isEmpty)
                }
            }
            .overlay {
                if isSigningIn {
                    ProgressView("Signing in")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    private func signIn() {
        errorMessage = nil
        isSigningIn = true
        Task {
            do {
                try await model.signIn(server: server, username: username, password: password, kind: kind)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSigningIn = false
        }
    }
}
