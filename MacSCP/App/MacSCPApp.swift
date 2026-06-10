import SwiftUI

@main
struct MacSCPApp: App {
    private let profileStore = ServerProfileStore()
    private let credentialsManager = CredentialsManager()
    private let providerFactory = RemoteProviderFactory()

    var body: some Scene {
        WindowGroup {
            MainShellView(
                serverListViewModel: ServerListViewModel(
                    profileStore: profileStore,
                    credentialsManager: credentialsManager
                ),
                connectionViewModel: ConnectionViewModel(
                    credentialsManager: credentialsManager,
                    providerFactory: providerFactory
                ),
                transferManager: TransferManager()
            )
            .frame(minWidth: 980, minHeight: 640)
        }
        .windowStyle(.titleBar)
    }
}
