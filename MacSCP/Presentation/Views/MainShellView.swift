import SwiftUI

struct MainShellView: View {
    @StateObject private var serverListViewModel: ServerListViewModel
    @StateObject private var connectionViewModel: ConnectionViewModel
    @StateObject private var transferManager: TransferManager
    @StateObject private var remoteBrowserViewModel = RemoteBrowserViewModel()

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
            NavigationSplitView {
                ServerListView(viewModel: serverListViewModel)
                    .navigationSplitViewColumnWidth(min: 240, ideal: 280)
            } detail: {
                detail
            }

            Divider()

            TransferQueueView(
                transferManager: transferManager,
                provider: connectionViewModel.provider
            )
            .frame(height: 180)
        }
        .task {
            await serverListViewModel.load()
        }
        .onChange(of: serverListViewModel.selectedProfileID) {
            // Switching servers is a disconnect too, and used to drop the connection
            // out from under any running transfer.
            Task { await disconnect() }
        }
    }

    /// The one way the connection is torn down, whether the user pressed Disconnect
    /// or simply picked a different server.
    private func disconnect() async {
        await transferManager.pauseAllAndWait()
        await connectionViewModel.disconnect()
        remoteBrowserViewModel.detach()
    }

    @ViewBuilder
    private var detail: some View {
        if case .connected = connectionViewModel.status {
            RemoteBrowserView(
                viewModel: remoteBrowserViewModel,
                transferManager: transferManager
            ) {
                Task { await disconnect() }
            }
        } else {
            ConnectionView(
                profile: serverListViewModel.selectedProfile,
                viewModel: connectionViewModel
            ) { profile, provider in
                await remoteBrowserViewModel.attach(profile: profile, provider: provider)
            }
        }
    }
}
