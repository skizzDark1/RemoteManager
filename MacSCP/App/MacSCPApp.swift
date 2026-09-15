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
        // The app draws its own title bar, so the system one would just be a grey
        // strip above it. Hiding it lets the content run to the top edge; the traffic
        // lights stay, floating over our bar, which is why it carries a leading inset.
        .windowStyle(.hiddenTitleBar)

        // Gives the app a Settings… item at ⌘, for free, in the place every Mac user
        // already looks for it.
        Settings {
            SettingsView()
        }
    }
}
