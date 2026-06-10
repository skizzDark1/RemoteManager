import Combine
import Foundation

enum ConnectionStatus: Equatable {
    case disconnected
    case connecting
    case connected(ServerProfile)
    case failed(String)

    var title: String {
        switch self {
        case .disconnected:
            "Disconnected"
        case .connecting:
            "Connecting..."
        case .connected(let profile):
            "Connected to \(profile.name)"
        case .failed:
            "Connection failed"
        }
    }
}

@MainActor
final class ConnectionViewModel: ObservableObject {
    @Published private(set) var status: ConnectionStatus = .disconnected
    @Published private(set) var provider: (any RemoteFileProvider)?
    @Published var errorMessage: String?

    private let credentialsManager: CredentialsManager
    private let providerFactory: RemoteProviderFactory

    init(credentialsManager: CredentialsManager, providerFactory: RemoteProviderFactory) {
        self.credentialsManager = credentialsManager
        self.providerFactory = providerFactory
    }

    func connect(to profile: ServerProfile) async {
        status = .connecting
        errorMessage = nil

        do {
            let password = try await credentialsManager.password(for: profile)
            let provider = try providerFactory.makeProvider(for: profile, password: password)
            try await provider.connect()
            self.provider = provider
            status = .connected(profile)
        } catch {
            provider = nil
            errorMessage = error.localizedDescription
            status = .failed(error.localizedDescription)
        }
    }

    func disconnect() async {
        await provider?.disconnect()
        provider = nil
        status = .disconnected
    }
}
