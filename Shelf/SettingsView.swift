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
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var didLoadFields = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var confirmSignOut = false

    private var account: StoredSession? {
        model.accounts.first(where: { $0.id == accountId }) ?? (model.session?.id == accountId ? model.session : nil)
    }

    private var isActive: Bool {
        accountId == model.session?.id
    }

    private var hasEdits: Bool {
        guard let account else { return false }
        return server.trimmingCharacters(in: .whitespacesAndNewlines) != account.serverURL
            || username != account.username
            || password != account.password
    }

    private var canSave: Bool {
        hasEdits
            && !isSaving
            && !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var body: some View {
        Form {
            if let account {
                Section {
                    LabeledContent("Source", value: account.sourceTitle)
                    TextField("Server", text: $server)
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
                    if let version = account.kavitaVersion, !version.isEmpty {
                        LabeledContent("Version", value: version)
                    }
                } footer: {
                    Text("Saving checks the new server and password, then updates this source in the Keychain.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save Changes")
                        }
                    }
                    .disabled(!canSave)

                    if isActive {
                        LabeledContent("Preferred", value: "Default for new actions")
                    } else {
                        Button("Make Preferred Source") {
                            Task { await model.switchAccount(id: account.id) }
                        }
                        .disabled(hasEdits)
                    }
                } footer: {
                    Text("Shelf shows libraries and on-deck items from every signed-in source at once. Preferred only picks the default when an action doesn’t specify a source.")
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
        .onAppear {
            guard !didLoadFields, let account else { return }
            server = account.serverURL
            username = account.username
            password = account.password
            didLoadFields = true
        }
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

    private func save() {
        errorMessage = nil
        isSaving = true
        Task {
            do {
                try await model.updateAccount(
                    id: accountId,
                    server: server,
                    username: username,
                    password: password
                )
                if let updated = model.accounts.first(where: { $0.id == accountId }) ?? model.session {
                    server = updated.serverURL
                    username = updated.username
                    password = updated.password
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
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
