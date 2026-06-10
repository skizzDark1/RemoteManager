import SwiftUI

struct RemoteFileRow: View {
    let item: RemoteFileItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.isDirectory ? "folder" : "doc")
                .foregroundStyle(item.isDirectory ? .blue : .secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.body)

                HStack(spacing: 10) {
                    Text(item.permissions ?? "---------")
                    if let modifiedAt = item.modifiedAt {
                        Text(modifiedAt, style: .date)
                    }
                    if let size = item.size, !item.isDirectory {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }
}
