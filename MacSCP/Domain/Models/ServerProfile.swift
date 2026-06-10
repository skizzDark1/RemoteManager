import Foundation

struct ServerProfile: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var protocolKind: RemoteProtocolKind
    var host: String
    var port: Int
    var username: String
    var remoteStartPath: String
    var credentialReference: CredentialReference
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        protocolKind: RemoteProtocolKind = .sftp,
        host: String,
        port: Int? = nil,
        username: String,
        remoteStartPath: String = "/",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.protocolKind = protocolKind
        self.host = host
        self.port = port ?? protocolKind.defaultPort
        self.username = username
        self.remoteStartPath = remoteStartPath.isEmpty ? "/" : remoteStartPath
        self.credentialReference = CredentialReference(profileID: id, username: username)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct CredentialReference: Codable, Equatable, Hashable {
    static let service = "com.macscp.credentials"

    var service: String
    var account: String
    var username: String

    init(profileID: UUID, username: String, service: String = Self.service) {
        self.service = service
        self.account = profileID.uuidString
        self.username = username
    }
}
