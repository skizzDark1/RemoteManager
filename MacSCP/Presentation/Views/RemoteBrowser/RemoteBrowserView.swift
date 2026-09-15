import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct RemoteBrowserView: View {
    @ObservedObject var viewModel: RemoteBrowserViewModel
    @ObservedObject var transferManager: TransferManager

    /// Everything the source picker offers. Passed in rather than owned, because the
    /// same lists will feed two pickers once there are two panes.
    let localFolders: [LocalFolderAccess.Folder]
    let serverProfiles: [ServerProfile]
    let onSelectLocal: (URL) -> Void
    let onSelectServer: (ServerProfile) -> Void
    let onGrantFolder: () -> Void

    /// Shell chrome that used to own a row of its own. It lives here now because the
    /// path row is the only row at the top with content in every state — a row that
    /// exists solely to hold one button is a row that is empty most of the time.
    let sidebarVisible: Bool
    let onToggleSidebar: () -> Void
    /// `nil` when nothing is connected, which is also when there is nothing to eject.
    let connectionLabel: String?
    let onDisconnect: (() -> Void)?

    @State private var isShowingSourceMenu = false
    @State private var isDropTargeted = false

    @State private var moveDestination = ""
    @State private var isShowingMoveDialog = false

    @State private var renameTarget: RemoteFileItem?
    @State private var renameText = ""
    @State private var isShowingRenameDialog = false

    @State private var newFolderName = ""
    @State private var isShowingNewFolderDialog = false

    @State private var isShowingDeleteConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            pathBar
            Divider().overlay(Theme.borderSoft)
            toolbar
            Divider().overlay(Theme.borderSoft)
            FileListHeader(field: $viewModel.sortField, ascending: $viewModel.sortAscending)
            Divider().overlay(Theme.borderSoft)
            fileList
        }
        // No `navigationTitle`: the window has no title bar to put it in, and the
        // path is shown in our own bar instead.
        .sheet(isPresented: $isShowingMoveDialog) { moveSheet }
        .sheet(isPresented: $isShowingRenameDialog) { renameSheet }
        .sheet(isPresented: $isShowingNewFolderDialog) { newFolderSheet }
        .confirmationDialog(
            "Delete \(viewModel.selectedItems.count) item(s)?",
            isPresented: $isShowingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task { await viewModel.deleteSelectedItems() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently removes the selected items from the server.")
        }
        .alert("Remote Browser Error", isPresented: errorBinding) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var fileList: some View {
        RemoteFileTableView(
            items: viewModel.filteredItems,
            selection: $viewModel.selectedItemIDs,
            onOpen: { item in Task { await viewModel.open(item) } },
            onRename: { item in
                renameTarget = item
                renameText = item.name
                isShowingRenameDialog = true
            },
            onMove: {
                moveDestination = viewModel.currentPath
                isShowingMoveDialog = true
            },
            onDelete: { isShowingDeleteConfirm = true },
            onDownload: { viewModel.enqueueDownloadSelected(using: transferManager) },
            onNewFolder: {
                newFolderName = ""
                isShowingNewFolderDialog = true
            },
            onRefresh: { Task { await viewModel.loadCurrentDirectory() } }
        )
        .overlay { loadingOrEmptyState }
        .overlay { dropTargetOverlay }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    @ViewBuilder
    private var loadingOrEmptyState: some View {
        if viewModel.isLoading {
            ProgressView("Loading...")
        } else if viewModel.filteredItems.isEmpty {
            ContentUnavailableView(
                "No Files",
                systemImage: "folder",
                description: Text("This directory is empty or filtered.")
            )
        }
    }

    @ViewBuilder
    private var dropTargetOverlay: some View {
        if isDropTargeted {
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                .padding(14)
        }
    }

    private var moveSheet: some View {
        promptSheet(
            title: "Move to directory…",
            message: "Move \(viewModel.selectedItems.count) selected item(s) into a directory on the server, keeping their names.",
            placeholder: "/destination/directory",
            text: $moveDestination,
            confirmTitle: "Move",
            isPresented: $isShowingMoveDialog
        ) {
            Task { await viewModel.moveSelectedItems(toDirectory: moveDestination) }
        }
    }

    private var renameSheet: some View {
        promptSheet(
            title: "Rename",
            message: renameTarget.map { "Enter a new name for “\($0.name)”." } ?? "Enter a new name.",
            placeholder: "New name",
            text: $renameText,
            confirmTitle: "Rename",
            isPresented: $isShowingRenameDialog
        ) {
            if let item = renameTarget {
                Task { await viewModel.renameItem(item, to: renameText) }
            }
        }
    }

    private var newFolderSheet: some View {
        promptSheet(
            title: "New Folder",
            message: "Create a new folder in \(viewModel.currentPath).",
            placeholder: "Folder name",
            text: $newFolderName,
            confirmTitle: "Create",
            isPresented: $isShowingNewFolderDialog
        ) {
            Task { await viewModel.createFolder(named: newFolderName) }
        }
    }

    /// A reusable wide sheet with a single text field and confirm/cancel buttons.
    private func promptSheet(
        title: String,
        message: String,
        placeholder: String,
        text: Binding<String>,
        confirmTitle: String,
        isPresented: Binding<Bool>,
        confirm: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { isPresented.wrappedValue = false }
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle) {
                    isPresented.wrappedValue = false
                    confirm()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    // MARK: - Location

    /// Where you are, and nothing else. Kept separate from the action row because
    /// "which folder" and "do something to the selection" are different questions,
    /// and mixing them is what made the old single row hard to scan.
    private var pathBar: some View {
        HStack(spacing: 8) {
            Button(action: onToggleSidebar) {
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(ChromeButtonStyle(tint: sidebarVisible ? Theme.accent : Theme.textSecondary))
            .keyboardShortcut("s", modifiers: [.command, .option])
            .help("Show or hide the sidebar")

            sourcePicker

            iconButton("arrow.up", help: "Go up") {
                Task { await viewModel.goUp() }
            }
            .disabled(viewModel.currentPath == "/")

            breadcrumbs

            Spacer(minLength: 8)

            // Finder puts the item count above the list; ours rides at the end of the
            // path row, and gives way to the selection count when there is one.
            Text(countSummary)
                .font(Typography.numeric)
                .foregroundStyle(viewModel.hasSelection ? Theme.accent : Theme.textMuted)

            if let connectionLabel, let onDisconnect {
                Divider().frame(height: 16)

                HStack(spacing: 7) {
                    Circle().fill(Theme.good).frame(width: 6, height: 6)
                    Text(connectionLabel)
                        .font(Typography.numeric)
                        .foregroundStyle(Theme.textSecondary)
                }

                Button(action: onDisconnect) {
                    Image(systemName: "eject")
                        .font(.system(size: 11))
                        .frame(width: 28, height: 26)
                }
                .buttonStyle(ChromeButtonStyle())
                .help("Disconnect")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /// Where the pane is pointed. Both kinds of source live in one menu on purpose:
    /// to the pane they are the same thing, and separating them into two controls
    /// would imply a difference that isn't there.
    /// A plain `Button` with a `popover`, deliberately not a `Menu`.
    ///
    /// `Menu` under `menuStyle(.borderlessButton)` sizes its label by whatever it
    /// decides and ignores the rest: a `frame` on the label did nothing, a `frame` on
    /// the Menu re-centred the contents, a `Spacer` collapsed to zero, and a
    /// definite-width spacer changed nothing either. Only `padding` ever had an
    /// effect. Four attempts is enough evidence that the control is not going to be
    /// argued with — a Button obeys a frame, so the chip is a Button.
    private var sourcePicker: some View {
        Button {
            isShowingSourceMenu = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: viewModel.source?.symbol ?? "questionmark.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.accent)
                    // Sized to the glyph. The wider column was padding the gap the
                    // spacing was already providing.
                    .frame(width: 14)

                Text(viewModel.source?.displayName ?? "—")
                    .font(Typography.controlStrong)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                // Keeps the chevron off the name even when the chip is at its
                // narrowest — below this the two would touch.
                Spacer(minLength: 12)

                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            // Grows with the name between a floor and a ceiling: the floor stops a
            // short name producing a stub, the ceiling stops one long folder pushing
            // the breadcrumb off the bar. `fixedSize` is what makes it size to the
            // name at all — without it the flexible Spacer inside would let the chip
            // stretch to the maximum every time.
            .frame(minWidth: 160, maxWidth: 300)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(ChromeButtonStyle())
        .popover(isPresented: $isShowingSourceMenu, arrowEdge: .bottom) {
            sourceMenu
        }
    }

    /// Both kinds of source in one list on purpose: to the pane they are the same
    /// thing, and splitting them into two controls would imply a difference that
    /// isn't there.
    private var sourceMenu: some View {
        VStack(alignment: .leading, spacing: 1) {
            menuHeading("This Mac")

            ForEach(localFolders) { folder in
                SourceMenuRow(title: folder.name, symbol: "folder") {
                    isShowingSourceMenu = false
                    onSelectLocal(folder.url)
                }
            }

            SourceMenuRow(title: "Add Folder…", symbol: "plus") {
                isShowingSourceMenu = false
                onGrantFolder()
            }

            if !serverProfiles.isEmpty {
                Divider()
                    .overlay(Theme.borderSoft)
                    .padding(.vertical, 5)

                menuHeading("Servers")

                ForEach(serverProfiles) { profile in
                    SourceMenuRow(
                        title: profile.name,
                        symbol: "externaldrive.connected.to.line.below"
                    ) {
                        isShowingSourceMenu = false
                        onSelectServer(profile)
                    }
                }
            }
        }
        .padding(8)
        .frame(width: 240)
        .background(Theme.surface)
    }

    private func menuHeading(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Typography.label)
            .tracking(0.8)
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 3)
    }

    /// Its own view so each row owns its hover state — a `@State` in a `ForEach` body
    /// would be shared and every row would light up together.
    private struct SourceMenuRow: View {
        let title: String
        let symbol: String
        let action: () -> Void

        @State private var isHovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 9) {
                    Image(systemName: symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(isHovering ? Theme.accentBright : Theme.textSecondary)
                        .frame(width: 16)
                    Text(title)
                        .font(Typography.control)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isHovering ? Theme.surfaceHigh : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
        }
    }

    private var countSummary: String {
        if viewModel.hasSelection {
            return "\(viewModel.selectedItemIDs.count) selected"
        }
        let count = viewModel.filteredItems.count
        return count == 1 ? "1 item" : "\(count) items"
    }

    private var breadcrumbs: some View {
        // Each component is a jump target, so going three levels up is one click.
        let parts = viewModel.currentPath.split(separator: "/").map(String.init)

        return HStack(spacing: 3) {
            crumb("/", path: "/")

            ForEach(Array(parts.enumerated()), id: \.offset) { index, name in
                Text("/")
                    .font(Typography.numeric)
                    .foregroundStyle(Theme.textMuted.opacity(0.5))
                crumb(name, path: "/" + parts[0...index].joined(separator: "/"))
            }
        }
    }

    private func crumb(_ label: String, path: String) -> some View {
        let isCurrent = path == viewModel.currentPath

        return Button {
            Task { await viewModel.navigate(to: path) }
        } label: {
            Text(label)
                .font(Typography.numeric)
                .foregroundStyle(isCurrent ? Theme.textPrimary : Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .disabled(isCurrent)
    }

    // MARK: - Actions

    private var toolbar: some View {
        HStack(spacing: 6) {
            iconButton("arrow.clockwise", help: "Refresh") {
                Task { await viewModel.loadCurrentDirectory() }
            }
            iconButton("folder.badge.plus", help: "New folder") {
                newFolderName = ""
                isShowingNewFolderDialog = true
            }

            TextField("Filter", text: $viewModel.filterText)
                .textFieldStyle(.plain)
                .font(Typography.control)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.border, lineWidth: 1))
                .frame(maxWidth: 200)

            Toggle("Hidden", isOn: $viewModel.showsHiddenFiles)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(Typography.control)
                .foregroundStyle(Theme.textSecondary)

            Spacer(minLength: 12)

            // Selection actions, grouped and on the right — they only mean anything
            // once something is selected, and their disabled state says so.
            textButton("Download", symbol: "arrow.down", tint: Theme.download,
                       enabled: viewModel.hasDownloadableSelection) {
                viewModel.enqueueDownloadSelected(using: transferManager)
            }
            textButton("Move to…", symbol: "arrow.right", tint: Theme.textSecondary,
                       enabled: viewModel.hasSelection) {
                moveDestination = viewModel.currentPath
                isShowingMoveDialog = true
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Typography.control)
                .frame(width: 28, height: 26)
        }
        .buttonStyle(ChromeButtonStyle())
        .help(help)
    }

    private func textButton(
        _ title: String,
        symbol: String,
        tint: Color,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11))
                Text(title).font(Typography.control)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
        }
        .buttonStyle(ChromeButtonStyle(tint: tint))
        .disabled(!enabled)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                guard let url else { return }
                Task { @MainActor in
                    viewModel.enqueueUpload(localURL: url, using: transferManager)
                }
            }
        }
        return true
    }
}
