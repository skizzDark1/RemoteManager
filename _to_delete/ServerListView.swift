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
            Text("Servers")
                .font(Typography.label)
                .tracking(0.9)
                .foregroundStyle(Theme.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(viewModel.profiles) { profile in
                        row(for: profile)
                    }
                }
                .padding(.horizontal, 8)
            }

            Divider().overlay(Theme.borderSoft)

            HStack(spacing: 4) {
                iconButton("plus", help: "Add server") {
                    editorSession = EditorSession(profile: nil, password: nil)
                }
                iconButton("pencil", help: "Edit server", enabled: viewModel.selectedProfile != nil) {
                    guard let profile = viewModel.selectedProfile else { return }
                    editSelected(profile)
                }
                iconButton("trash", help: "Delete server", enabled: viewModel.selectedProfile != nil) {
                    Task { await viewModel.deleteSelectedProfile() }
                }
                Spacer()
            }
            .padding(8)
        }
        .background(Color.black.opacity(0.16))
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
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("Saved Servers Incomplete", isPresented: warningBinding) {
            Button("OK") { viewModel.loadWarning = nil }
        } message: {
            Text(viewModel.loadWarning ?? "")
        }
    }

    // MARK: - Pieces

    private func row(for profile: ServerProfile) -> some View {
        let isSelected = viewModel.selectedProfileID == profile.id

        return ServerRow(profile: profile, isSelected: isSelected) {
            viewModel.selectedProfileID = profile.id
        } onEdit: {
            editSelected(profile)
        }
    }

    /// Its own view so the hover state has somewhere to live — a `@State` inside a
    /// `ForEach` body would be shared by every row.
    private struct ServerRow: View {
        let profile: ServerProfile
        let isSelected: Bool
        let onSelect: () -> Void
        let onEdit: () -> Void

        @State private var isHovering = false

        var body: some View {
            HStack(spacing: 9) {
            // A 2px accent bar rather than a filled row: with a list this short, a
            // full highlight shouts louder than the selection deserves.
            RoundedRectangle(cornerRadius: 1)
                .fill(isSelected ? Theme.accent : Color.clear)
                .frame(width: 2, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .font(Typography.rowStrong)
                    .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                Text("\(profile.username)@\(profile.host)")
                    .font(Typography.numeric)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.trailing, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(fill)
            )
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.13), value: isHovering)
            .onHover { isHovering = $0 }
            .onTapGesture(perform: onSelect)
            .contextMenu {
                Button("Edit", action: onEdit)
            }
        }

        /// Hover sits between "nothing" and "selected", so pointing at a row never
        /// looks like having chosen it.
        private var fill: Color {
            if isSelected { return Theme.surfaceHigh }
            return isHovering ? Theme.surfaceRaised : .clear
        }
    }

    private func iconButton(
        _ symbol: String,
        help: String,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Typography.control)
                .frame(width: 28, height: 26)
        }
        .buttonStyle(ChromeButtonStyle())
        .disabled(!enabled)
        .help(help)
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
