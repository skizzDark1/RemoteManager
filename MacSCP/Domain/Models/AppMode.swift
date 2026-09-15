import Foundation

/// Which of the two apps this is, today.
///
/// The same code can be a Finder replacement or a transfer tool, and the difference
/// is almost entirely what the sidebar offers. Making it a setting rather than
/// picking one means neither use has to carry the other's clutter: a file manager
/// wants every volume on the machine, a transfer tool wants the two folders you
/// actually send from and nothing else in the way.
enum AppMode: String, CaseIterable, Identifiable, Codable {
    /// Everything on this Mac — standard folders, mounted volumes — plus servers.
    case fileManager
    /// Downloads and whatever you added by hand, plus servers. Nothing else.
    case remoteManager

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fileManager:   "File manager"
        case .remoteManager: "Remote transfers"
        }
    }

    var summary: String {
        switch self {
        case .fileManager:
            "Every standard folder, mounted volume and server in the sidebar. One pane."
        case .remoteManager:
            "Downloads, folders you add yourself, and servers. One or two panes."
        }
    }

    /// Only the transfer-focused mode offers a second pane. In file-manager mode the
    /// sidebar is the navigation, and a split view competes with it.
    var allowsDualPane: Bool { self == .remoteManager }
}

/// How many panes the browser shows. Only meaningful in `remoteManager`.
enum PaneLayout: String, CaseIterable, Identifiable, Codable {
    case single
    case dual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: "One pane"
        case .dual:   "Two panes"
        }
    }
}
