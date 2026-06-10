import Foundation

enum RemoteProtocolKind: String, CaseIterable, Codable, Identifiable {
    case sftp
    case ftp
    case ftps
    case webDAV
    case s3

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sftp: "SFTP"
        case .ftp: "FTP"
        case .ftps: "FTPS"
        case .webDAV: "WebDAV"
        case .s3: "S3"
        }
    }

    var defaultPort: Int {
        switch self {
        case .sftp: 22
        case .ftp: 21
        case .ftps: 990
        case .webDAV: 443
        case .s3: 443
        }
    }
}
