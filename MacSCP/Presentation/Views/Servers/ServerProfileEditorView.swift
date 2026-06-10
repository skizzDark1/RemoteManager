import SwiftUI

struct ServerProfileEditorView: View {
    @Environment(\.dismiss) private var dismiss

    /// The profile being edited, or `nil` when creating a new one. When editing,
    /// its `id` (and therefore its Keychain entry) is preserved on save.
    private let editingProfile: ServerProfile?

    @State private var name: String
    @State private var protocolKind: RemoteProtocolKind
    @State private var host: String
    @State private var port: String
    @State private var username: String
    @State private var password: String
    @State private var remoteStartPath: String

    let onSave: (ServerProfile, String?) async -> Void

    init(
        profile: ServerProfile? = nil,
        existingPassword: String? = nil,
        onSave: @escaping (ServerProfile, String?) async -> Void
    ) {
        self.editingProfile = profile
        self.onSave = onSave
        _name = State(initialValue: profile?.name ?? "")
        _protocolKind = State(initialValue: profile?.protocolKind ?? .sftp)
        _host = State(initialValue: profile?.host ?? "")
        _port = State(initialValue: profile.map { String($0.port) } ?? String(RemoteProtocolKind.sftp.defaultPort))
        _username = State(initialValue: profile?.username ?? "")
        _password = State(initialValue: existingPassword ?? "")
        _remoteStartPath = State(initialValue: profile?.remoteStartPath ?? "/")
    }

    private var isEditing: Bool { editingProfile != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(isEditing ? "Edit Server" : "New Server")
                .font(.title2.weight(.semibold))

            Form {
                TextField("Name", text: $name)

                Picker("Protocol", selection: $protocolKind) {
                    ForEach(RemoteProtocolKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .onChange(of: protocolKind) {
                    // Only auto-fill the default port when adding; don't clobber a
                    // custom port the user already saved on an existing profile.
                    if !isEditing {
                        port = String(protocolKind.defaultPort)
                    }
                }

                TextField("Host", text: $host)
                TextField("Port", text: $port)
                TextField("Username", text: $username)
                SecureField("Password", text: $password)
                TextField("Remote start path", text: $remoteStartPath)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                Button("Save") {
                    Task { await save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .padding(24)
        .frame(width: 420)
    }

    private var isValid: Bool {
        !name.isEmpty && !host.isEmpty && !username.isEmpty && Int(port) != nil
    }

    private func save() async {
        let parsedPort = Int(port)
        let profile: ServerProfile

        if var existing = editingProfile {
            // Preserve id / createdAt / credentialReference so the existing Keychain
            // entry is updated in place instead of orphaned.
            existing.name = name
            existing.protocolKind = protocolKind
            existing.host = host
            existing.port = parsedPort ?? protocolKind.defaultPort
            existing.username = username
            existing.remoteStartPath = remoteStartPath.isEmpty ? "/" : remoteStartPath
            profile = existing
        } else {
            profile = ServerProfile(
                name: name,
                protocolKind: protocolKind,
                host: host,
                port: parsedPort,
                username: username,
                remoteStartPath: remoteStartPath
            )
        }

        await onSave(profile, password.isEmpty ? nil : password)
    }
}
