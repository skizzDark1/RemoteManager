import SwiftUI

/// Everywhere a pane can point, in one list.
///
/// Replaces the servers-only list. Keeping servers in the sidebar while local
/// folders lived only in the pane's own picker meant the two halves of the same
/// idea were in different places — and the Finder answer is the right one: group
/// them by kind and let a click move you.
struct SidebarView: View {
    @ObservedObject var viewModel: ServerListViewModel

    let mode: AppMode
    let localFolders: [LocalFolderAccess.Folder]
    /// Mounted disks. Only file-manager mode shows them.
    let volumes: [LocalFolderAccess.Folder]
    /// What the pane is showing, so the matching row can say so.
    let activeSource: PaneSource?
    /// Which profile currently holds a live connection, if any.
    let connectedProfileID: UUID?

    let onSelectServer: (ServerProfile) -> Void
    let onSelectLocal: (URL) -> Void
    let onGrantFolder: (URL?) -> Void
    let onDisconnect: () -> Void

    @State private var editorSession: EditorSession?

    /// Carries what the editor sheet needs. `profile == nil` means "add new".
    private struct EditorSession: Identifiable {
        let id = UUID()
        let profile: ServerProfile?
        let password: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    heading("Connections")

                    ForEach(viewModel.profiles) { profile in
                        SidebarRow(
                            title: profile.name,
                            subtitle: "\(profile.username)@\(profile.host)",
                            symbol: connectedProfileID == profile.id
                                ? "externaldrive.connected.to.line.below"
                                : "externaldrive",
                            isSelected: activeSource == .server(profile),
                            isLive: connectedProfileID == profile.id,
                            onSelect: { onSelectServer(profile) },
                            onEject: connectedProfileID == profile.id ? onDisconnect : nil
                        )
                        .contextMenu {
                            Button("Edit") { edit(profile) }
                            Button("Delete", role: .destructive) {
                                viewModel.selectedProfileID = profile.id
                                Task { await viewModel.deleteSelectedProfile() }
                            }
                        }
                    }

                    SidebarActionRow(title: "Add Server…", symbol: "plus") {
                        editorSession = EditorSession(profile: nil, password: nil)
                    }

                    heading(mode == .fileManager ? "Favourites" : "Locations")
                        .padding(.top, 14)

                    ForEach(localFolders) { folder in
                        SidebarRow(
                            title: folder.name,
                            subtitle: folder.isAccessible ? nil : "Click to grant access",
                            symbol: Self.symbol(for: folder.name),
                            isSelected: activeSource == .local(folder.url),
                            isLive: false,
                            isAccessible: folder.isAccessible,
                            // A locked folder's click opens the grant panel pointed at
                            // it, rather than doing nothing or failing to list.
                            onSelect: {
                                if folder.isAccessible {
                                    onSelectLocal(folder.url)
                                } else {
                                    onGrantFolder(folder.url)
                                }
                            },
                            onEject: nil
                        )
                    }

                    SidebarActionRow(title: "Add Folder…", symbol: "plus") { onGrantFolder(nil) }

                    // Volumes belong to the file-manager reading of the app. In
                    // transfer mode they are noise: you send from a couple of folders,
                    // not from whatever happens to be plugged in.
                    if mode == .fileManager, !volumes.isEmpty {
                        heading("Volumes")
                            .padding(.top, 14)

                        ForEach(volumes) { volume in
                            SidebarRow(
                                title: volume.name,
                                subtitle: volume.isAccessible ? nil : "Click to grant access",
                                symbol: "externaldrive.fill",
                                isSelected: activeSource == .local(volume.url),
                                isLive: false,
                                isAccessible: volume.isAccessible,
                                onSelect: {
                                    if volume.isAccessible {
                                        onSelectLocal(volume.url)
                                    } else {
                                        onGrantFolder(volume.url)
                                    }
                                },
                                onEject: nil
                            )
                        }
                    }
                }
                .padding(.horizontal, 8)
                // Top inset now lives on the panel itself, which is what clears the
                // traffic lights — they float over this column, not over the browser.
                .padding(.vertical, 10)
            }
        }
        // Flush, not a panel inside a panel. `NavigationSplitView` already draws the
        // rounded container — adding a second one nested a card inside a card, which
        // is the double border you spotted.
        //
        // `.underWindowBackground` is the thinnest of the system materials, so more of
        // what sits behind the window comes through than with `.sidebar`. The black
        // tint on top brings it back to the app's darkness without closing it up:
        // the tint darkens, the material decides how much you see through. Push the
        // opacity higher and it goes darker *and* flatter, so 0.3 is roughly where
        // both still hold.
        .background {
            VisualEffectBackground(material: .underWindowBackground)
                .overlay(Color.black.opacity(0.3))
        }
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

    /// Finder's section titles: small, quiet, and with real air above them. The gap
    /// is what separates the groups — there are no rules or boxes doing that job.
    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, 7)
            .padding(.bottom, 4)
    }

    private func edit(_ profile: ServerProfile) {
        Task {
            let password = await viewModel.storedPassword(for: profile)
            editorSession = EditorSession(profile: profile, password: password)
        }
    }

    /// Familiar folders get their familiar glyph, the way the Finder does it — the
    /// icon is read before the word, so a generic folder for all of them throws away
    /// the faster of the two.
    private static func symbol(for folderName: String) -> String {
        switch folderName.lowercased() {
        case "downloads":  "arrow.down.circle"
        case "documents":  "doc"
        case "desktop":    "menubar.dock.rectangle"
        case "pictures":   "photo"
        case "movies":     "film"
        case "music":      "music.note"
        default:           "folder"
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

// MARK: - Rows

/// One destination. Its own view so the hover state has somewhere to live: a
/// `@State` inside a `ForEach` body is shared by every row, and they would all
/// light up together.
private struct SidebarRow: View {
    let title: String
    let subtitle: String?
    let symbol: String
    let isSelected: Bool
    /// A live connection, drawn with the accent so "selected" and "connected" stay
    /// distinguishable — you can be looking at a server you are not connected to.
    let isLive: Bool
    /// False for a standard folder the sandbox has not granted yet. It is listed
    /// anyway, with a lock, because hiding it would be a worse kind of confusing.
    var isAccessible: Bool = true
    let onSelect: () -> Void
    let onEject: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(isAccessible ? Theme.accent : Theme.textMuted)
                .frame(width: 20)

            Text(title)
                .font(Typography.row)
                .foregroundStyle(isAccessible ? Theme.textPrimary : Theme.textMuted)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if !isAccessible {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.textMuted)
            }

            // Finder marks a mounted server with an eject button and nothing else —
            // the affordance *is* the status, so no second indicator is needed.
            if let onEject {
                Button(action: onEject) {
                    Image(systemName: "eject.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(isHovering ? Theme.accentBright : Theme.textMuted)
                }
                .buttonStyle(.plain)
                .help("Disconnect")
            }
        }
        .padding(.horizontal, 7)
        // Finder's sidebar row height, now that the second line is gone.
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(fill)
        )
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
        // The address moved here from a second line. Finder's rows are one line, and
        // the host is on screen anyway while connected.
        .help(subtitle ?? "")
    }

    /// Three levels, deliberately: hover is weaker than selection so pointing at a
    /// row never looks like having chosen it. Both are white at low opacity rather
    /// than fixed greys — over vibrancy, a solid fill kills the blur underneath.
    private var fill: Color {
        if isSelected { return .white.opacity(0.14) }
        return isHovering ? .white.opacity(0.06) : .clear
    }
}

/// "Add …" rows. Quieter than a destination, because they are not places.
private struct SidebarActionRow: View {
    let title: String
    let symbol: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .frame(width: 20)
                Text(title)
                    .font(Typography.row)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovering ? Theme.accentBright : Theme.textMuted)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isHovering ? .white.opacity(0.06) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .onHover { isHovering = $0 }
    }
}
