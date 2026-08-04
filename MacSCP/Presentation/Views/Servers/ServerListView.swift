import SwiftUI

struct ServerListView: View {
    @ObservedObject var viewModel: ServerListViewModel
    @State private var editorSession: EditorSession?

    /// Carries what the editor sheet needs. `profile == nil` means "add new".
    private struct EditorSession: Identifiable {
        let id = UUID()
        let profile: ServerProfile?
        let password: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $viewModel.selectedProfileID) {
                ForEach(viewModel.profiles) { profile in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.name)
                            .font(.headline)
                        Text("\(profile.protocolKind.displayName) • \(profile.username)@\(profile.host):\(profile.port)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 4)
                    .tag(profile.id)
                    .contextMenu {
                        Button("Edit") { editSelected(profile) }
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    editorSession = EditorSession(profile: nil, password: nil)
                } label: {
                    Label("Add", systemImage: "plus")
                }

                Button {
                    guard let profile = viewModel.selectedProfile else { return }
                    editSelected(profile)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .disabled(viewModel.selectedProfile == nil)

                Button(role: .destructive) {
                    Task { await viewModel.deleteSelectedProfile() }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(viewModel.selectedProfile == nil)
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
        .navigationTitle("Servers")
        .sheet(item: $editorSession) { session in
            ServerProfileEditorView(profile: session.profile, existingPassword: session.password) { profile, password in
                // Dismiss synchronously, then persist. The Task is created here rather
                // than inside the editor so `profile` is copied on the MainActor
                // instead of travelling through an async closure thunk (which was
                // corrupting the struct and crashing in swift_retain).
                editorSession = nil
                Task { await viewModel.save(profile: profile, password: password) }
            }
        }
        .alert("Server Error", isPresented: errorBinding) {
            Button("OK") {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("Saved Servers Incomplete", isPresented: warningBinding) {
            Button("OK") {
                viewModel.loadWarning = nil
            }
        } message: {
            Text(viewModel.loadWarning ?? "")
        }
    }

    private func editSelected(_ profile: ServerProfile) {
        Task {
            let password = await viewModel.storedPassword(for: profile)
            editorSession = EditorSession(profile: profile, password: password)
        }
    }

    private var warningBinding: Binding<Bool> {
        Binding(
            get: { viewModel.loadWarning != nil },
            set: { if !$0 { viewModel.loadWarning = nil } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }
}
