import SwiftUI

struct MainShellView: View {
    @StateObject private var serverListViewModel: ServerListViewModel
    @StateObject private var connectionViewModel: ConnectionViewModel
    @StateObject private var transferManager: TransferManager
    @StateObject private var remoteBrowserViewModel = RemoteBrowserViewModel()

    /// The folders on this Mac the sandbox lets us touch. Owned here so both panes
    /// will share one list once there are two.
    @StateObject private var localFolders = LocalFolderAccess()

    /// Remembered across launches — a sidebar you have to hide again every morning
    /// is worse than one that never hides.
    /// Which app this is today. Drives what the sidebar offers; see `AppMode`.
    @AppStorage("appMode") private var appMode: AppMode = .remoteManager

    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @State private var isShowingDisconnectConfirm = false

    init(
        serverListViewModel: ServerListViewModel,
        connectionViewModel: ConnectionViewModel,
        transferManager: TransferManager
    ) {
        _serverListViewModel = StateObject(wrappedValue: serverListViewModel)
        _connectionViewModel = StateObject(wrappedValue: connectionViewModel)
        _transferManager = StateObject(wrappedValue: transferManager)
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationSplitView(columnVisibility: columnBinding) {
                SidebarView(
                    viewModel: serverListViewModel,
                    mode: appMode,
                    localFolders: sidebarFolders,
                    volumes: localFolders.volumes,
                    activeSource: remoteBrowserViewModel.source,
                    connectedProfileID: connectedProfileID,
                    onSelectServer: showServer,
                    onSelectLocal: showLocal,
                    onGrantFolder: { localFolders.grantFolder(startingAt: $0) },
                    onDisconnect: { Task { await disconnectAndShowLocal() } }
                )
                .navigationSplitViewColumnWidth(min: 210, ideal: 232)
                    // Must be attached to the sidebar's own content — on the split view
                    // itself it silently does nothing, which is why the duplicate
                    // button survived the last attempt.
                    .toolbar(removing: .sidebarToggle)
            } detail: {
                detail
            }
            .navigationSplitViewStyle(.balanced)
            // Note for later: do NOT add `.toolbar(.hidden, for: .windowToolbar)` here.
            // It does remove the duplicate button, but it takes the close, minimise and
            // zoom buttons with it — on macOS those live in the same toolbar.

            Divider().overlay(Theme.border)

            TransferQueueView(
                transferManager: transferManager,
                provider: connectionViewModel.provider
            )
            .frame(height: 190)
        }
        .background(Theme.surface)
        // The palette was chosen and validated against a dark surface. Letting the
        // system flip it to light would produce colours nobody checked.
        .preferredColorScheme(.dark)
        .task {
            await serverListViewModel.load()

            // Open on this Mac rather than on a connection screen. The pane always
            // shows *something*, which is also the only way the source picker is
            // reachable before you have connected to anything.
            if !remoteBrowserViewModel.isAttached, let first = firstAccessibleFolder {
                showLocal(first)
            }
        }
        .onChange(of: serverListViewModel.selectedProfileID) { previous, _ in
            // The first assignment happens while the profile list loads, not because
            // anyone clicked anything. Reacting to it would tear down the local folder
            // opened moments earlier in `.task` — a race that blanks the pane on
            // roughly every other launch.
            guard previous != nil else { return }

            // Switching servers is a disconnect too, and used to drop the connection
            // out from under any running transfer.
            Task { await disconnect() }
        }
        // Asked only when there is something to lose. A dialog that appears every
        // time teaches people to dismiss it without reading.
        .confirmationDialog(
            "Disconnect while transfers are running?",
            isPresented: $isShowingDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button("Pause and Disconnect") { Task { await disconnectAndShowLocal() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Transfers in progress will be paused. They keep their place and can be resumed once you reconnect.")
        }
    }

    // MARK: - Wiring

    /// What "Locations" means depends on the mode.
    ///
    /// File-manager mode lists every standard folder, because that is the job.
    /// Transfer mode lists Downloads and whatever you added by hand — the folders you
    /// actually send from — and leaves the rest out rather than making you scroll
    /// past Desktop and Pictures on the way to them.
    private var sidebarFolders: [LocalFolderAccess.Folder] {
        switch appMode {
        case .fileManager:
            return localFolders.folders
        case .remoteManager:
            return localFolders.folders.filter {
                $0.isSecurityScoped || $0.name == "Downloads"
            }
        }
    }

    /// The profile holding a live connection, so the sidebar can mark it.
    private var connectedProfileID: UUID? {
        if case .connected(let profile) = connectionViewModel.status { return profile.id }
        return nil
    }

    /// `user@host` while connected, `nil` otherwise. The pane draws it, because the
    /// row it belongs on is now the pane's.
    private var connectionLabel: String? {
        if case .connected(let profile) = connectionViewModel.status {
            return "\(profile.username)@\(profile.host)"
        }
        return nil
    }

    private var columnBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { sidebarVisible ? .all : .detailOnly },
            set: { sidebarVisible = ($0 != .detailOnly) }
        )
    }

    /// Tears the connection down and empties the pane. Deliberately says nothing
    /// about what should be shown next — each caller decides that, which is what
    /// keeps "disconnect" from quietly meaning three different things.
    private func disconnect() async {
        await transferManager.pauseAllAndWait()
        await connectionViewModel.disconnect()
        remoteBrowserViewModel.detach()
    }

    /// Disconnecting shouldn't leave you staring at nothing, so the pane falls back
    /// to this Mac. Reconnecting is then one trip through the source picker.
    private func disconnectAndShowLocal() async {
        await disconnect()
        if let first = firstAccessibleFolder {
            showLocal(first)
        }
    }

    /// The first folder we can actually read. Not simply the first one listed: the
    /// list now opens with Desktop and Documents, which sit locked until granted, and
    /// landing on one of those would greet the user with a permission error.
    private var firstAccessibleFolder: URL? {
        localFolders.folders.first(where: \.isAccessible)?.url
    }

    /// Points the pane at a folder on this Mac. No connection involved — the local
    /// provider is `FileManager` behind the shared protocol.
    private func showLocal(_ url: URL) {
        Task {
            await remoteBrowserViewModel.attachLocal(folder: url, provider: LocalFileProvider())
        }
    }

    /// Picking a server hands the pane back to the connection flow: detach first so
    /// the shell falls through to the connect screen for that profile.
    private func showServer(_ profile: ServerProfile) {
        Task {
            await disconnect()
            serverListViewModel.selectedProfileID = profile.id
        }
    }

    @ViewBuilder
    private var detail: some View {
        // Gated on "is anything attached", not on "are we connected" — a local folder
        // needs no connection, and the pane should never be empty.
        if remoteBrowserViewModel.isAttached {
            RemoteBrowserView(
                viewModel: remoteBrowserViewModel,
                transferManager: transferManager,
                localFolders: localFolders.folders,
                serverProfiles: serverListViewModel.profiles,
                onSelectLocal: showLocal,
                onSelectServer: showServer,
                onGrantFolder: { localFolders.grantFolder() },
                sidebarVisible: sidebarVisible,
                onToggleSidebar: { sidebarVisible.toggle() },
                connectionLabel: connectionLabel,
                onDisconnect: connectionLabel == nil ? nil : {
                    if transferManager.hasActiveJobs {
                        isShowingDisconnectConfirm = true
                    } else {
                        Task { await disconnectAndShowLocal() }
                    }
                }
            )
        } else {
            VStack(spacing: 0) {
                // The connection screen has no path row, so the toggle needs a home of
                // its own here — otherwise hiding the sidebar on this screen would
                // leave no way back except the keyboard.
                HStack {
                    Button { sidebarVisible.toggle() } label: {
                        Image(systemName: "sidebar.leading")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 28, height: 26)
                    }
                    .buttonStyle(ChromeButtonStyle(tint: sidebarVisible ? Theme.accent : Theme.textSecondary))
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .help("Show or hide the sidebar")

                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

                ConnectionView(
                    profile: serverListViewModel.selectedProfile,
                    viewModel: connectionViewModel
                ) { profile, provider in
                    await remoteBrowserViewModel.attach(profile: profile, provider: provider)
                }
            }
        }
    }
}
