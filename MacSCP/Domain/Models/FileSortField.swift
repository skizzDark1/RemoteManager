import Foundation

/// What a file list is ordered by.
///
/// Lives in the domain rather than the view because the sort is a property of what
/// the pane is showing, not of how it happens to be drawn — and because two panes
/// will each need their own.
enum FileSortField: String, CaseIterable, Codable {
    case name
    case size
    case dateModified

    var title: String {
        switch self {
        case .name:         "Name"
        case .size:         "Size"
        case .dateModified: "Date Modified"
        }
    }
}
