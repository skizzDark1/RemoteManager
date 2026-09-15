import SwiftUI

/// Column geometry, in one place so the header and the rows cannot drift apart.
/// A header whose columns don't line up with its rows is worse than no header.
enum FileColumn {
    static let icon: CGFloat = 20
    static let size: CGFloat = 84
    static let date: CGFloat = 152
    static let spacing: CGFloat = 10
    static let horizontalPadding: CGFloat = 12
}

struct RemoteFileRow: View {
    let item: RemoteFileItem

    var body: some View {
        HStack(spacing: FileColumn.spacing) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(item.isDirectory ? Theme.accent : Theme.textSecondary)
                .frame(width: FileColumn.icon)

            Text(item.name)
                .font(Typography.row)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(item.isHidden ? 0.55 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)

            // "--" rather than blank, the way Finder marks a value that does not apply
            // to a folder. Blank reads as missing data; this reads as deliberate.
            Text(sizeText)
                .font(Typography.numeric)
                .monospacedDigit()
                .foregroundStyle(Theme.textMuted)
                .frame(width: FileColumn.size, alignment: .trailing)

            Text(dateText)
                .font(Typography.numeric)
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
                .frame(width: FileColumn.date, alignment: .leading)
        }
        .padding(.horizontal, FileColumn.horizontalPadding)
        .frame(maxHeight: .infinity)
        // Permissions lost their column to Date Modified, which is the more useful of
        // the two most of the time. They are a hover away rather than gone.
        .help(item.permissions ?? "")
    }

    private var sizeText: String {
        guard !item.isDirectory, let size = item.size else { return "--" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private var dateText: String {
        guard let modifiedAt = item.modifiedAt else { return "--" }
        return modifiedAt.formatted(date: .numeric, time: .shortened)
    }

    private var symbol: String {
        switch item.kind {
        case .directory:    "folder.fill"
        case .symbolicLink: "arrow.turn.up.right"
        default:            "doc"
        }
    }
}

/// The sortable column header. Clicking a column sorts by it; clicking the active
/// one flips the direction — the same contract as every list view on the platform.
struct FileListHeader: View {
    @Binding var field: FileSortField
    @Binding var ascending: Bool

    var body: some View {
        HStack(spacing: FileColumn.spacing) {
            Color.clear.frame(width: FileColumn.icon, height: 1)

            column("Name", .name, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            column("Size", .size, alignment: .trailing)
                .frame(width: FileColumn.size, alignment: .trailing)

            column("Date Modified", .dateModified, alignment: .leading)
                .frame(width: FileColumn.date, alignment: .leading)
        }
        .padding(.horizontal, FileColumn.horizontalPadding)
        .frame(height: 24)
        .background(Theme.surface)
    }

    private func column(_ title: String, _ target: FileSortField, alignment: HorizontalAlignment) -> some View {
        Button {
            if field == target {
                ascending.toggle()
            } else {
                field = target
                ascending = true
            }
        } label: {
            HStack(spacing: 4) {
                if alignment == .trailing { Spacer(minLength: 0) }

                Text(title)
                    .font(Typography.numeric)
                    .foregroundStyle(field == target ? Theme.textSecondary : Theme.textMuted)

                // Only the active column carries an arrow. Showing one on every column
                // makes none of them mean anything.
                Image(systemName: ascending ? "chevron.up" : "chevron.down")
                    .font(.system(size: 7, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .opacity(field == target ? 1 : 0)

                if alignment == .leading { Spacer(minLength: 0) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
