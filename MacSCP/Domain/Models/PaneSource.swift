import Foundation

/// What a file pane is currently showing.
///
/// A pane is "a provider and a path". This is the *identity* of that provider, kept
/// separate from the provider itself so the picker and the header can describe it
/// without having to ask an actor anything — and so the same pane type can hold
/// either side of a transfer.
enum PaneSource: Equatable, Identifiable {
    case local(URL)
    case server(ServerProfile)

    var id: String {
        switch self {
        case .local(let url):     "local:\(url.path)"
        case .server(let profile): "server:\(profile.id.uuidString)"
        }
    }

    var displayName: String {
        switch self {
        case .local(let url):      url.lastPathComponent
        case .server(let profile): profile.name
        }
    }

    /// Local and remote read as different kinds of place at a glance, before the
    /// name is read at all.
    var symbol: String {
        switch self {
        case .local:  "internaldrive"
        case .server: "externaldrive.connected.to.line.below"
        }
    }

    var startPath: String {
        switch self {
        case .local(let url):      url.path
        case .server(let profile): profile.remoteStartPath
        }
    }

    var isLocal: Bool {
        if case .local = self { return true }
        return false
    }
}
