import SwiftUI
import ShelfCore

struct SettingsView: View {
    @Environment(ShelfModel.self) private var model
    @State private var confirmSignOutAll = false
    @State private var showAddSource = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Sources") {
                    ForEach(model.accounts) { account in
                        NavigationLink {
                            SourceDetailView(accountId: account.id)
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
                                Spacer(minLength: 8)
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

                if model.accounts.count > 1 {
                    Section {
                        Button("Sign Out of All Sources", role: .destructive) {
                            confirmSignOutAll = true
                        }
                    }
                }
            }
            .navigationTitle("Settings")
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

private struct SourceDetailView: View {
    var accountId: String

    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmSignOut = false
    @State private var showPassword = false

    private var account: StoredSession? {
        model.accounts.first(where: { $0.id == accountId }) ?? (model.session?.id == accountId ? model.session : nil)
    }

    private var isActive: Bool {
        accountId == model.session?.id
    }

    var body: some View {
        Form {
            if let account {
                Section("Account") {
                    LabeledContent("Source", value: account.sourceTitle)
                    LabeledContent("Server", value: account.serverURL)
                    LabeledContent("Username", value: account.username)
                    HStack {
                        Text("Password")
                        Spacer()
                        if showPassword {
                            Text(account.password)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        } else {
                            Text(String(repeating: "•", count: max(account.password.count, 8)))
                                .foregroundStyle(.secondary)
                        }
                        Button(showPassword ? "Hide" : "Show") {
                            showPassword.toggle()
                        }
                        .font(.subheadline)
                    }
                    if let version = account.kavitaVersion, !version.isEmpty {
                        LabeledContent("Version", value: version)
                    }
                }

                Section {
                    if isActive {
                        LabeledContent("Status", value: "Active")
                    } else {
                        Button("Use This Source") {
                            Task {
                                await model.switchAccount(id: account.id)
                            }
                        }
                    }
                }

                Section {
                    Button("Sign Out", role: .destructive) {
                        confirmSignOut = true
                    }
                }
            } else {
                ContentUnavailableView("Source removed", systemImage: "trash")
            }
        }
        .navigationTitle(account?.accountLabel ?? "Source")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Sign out of this source?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                model.removeAccount(id: accountId)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Shelf removes this account from the Keychain. Other saved sources stay signed in.")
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
