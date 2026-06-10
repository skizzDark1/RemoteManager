import Foundation

struct RemoteFileItem: Identifiable, Codable, Equatable, Hashable {
    enum Kind: String, Codable {
        case file
        case directory
        case symbolicLink
        case unknown
    }

    var id: String { path }
    var name: String
    var path: String
    var kind: Kind
    var size: Int64?
    var modifiedAt: Date?
    var permissions: String?
    var isHidden: Bool

    var isDirectory: Bool { kind == .directory }
}
