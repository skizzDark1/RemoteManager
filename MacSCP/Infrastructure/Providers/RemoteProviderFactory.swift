import Foundation

struct RemoteProviderFactory {
    func makeProvider(for profile: ServerProfile, password: String?) throws -> any RemoteFileProvider {
        switch profile.protocolKind {
        case .sftp:
            SFTPProvider(profile: profile, password: password)
        default:
            throw RemoteProviderError.unsupportedProtocol(profile.protocolKind)
        }
    }
}
