import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct RemoteBrowserView: View {
    @ObservedObject var viewModel: RemoteBrowserViewModel
    @ObservedObject var transferManager: TransferManager

    /// Synchronous on purpose. An escaping `async` closure stored in a View struct is
    /// what corrupted `ServerProfile` in the profile editor — the caller owns the
    /// Task here, for the same reason.
    let onDisconnect: () -> Void

    @State private var isShowingDisconnectConfirm = false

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
            toolbar
            Divider()
            fileList
        }
        .navigationTitle(viewModel.currentPath)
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
        .confirmationDialog(
            "Disconnect while transfers are running?",
            isPresented: $isShowingDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button("Pause and Disconnect") { onDisconnect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Transfers in progress will be paused. They keep their place and can be resumed once you reconnect.")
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

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button {
                Task { await viewModel.goUp() }
            } label: {
                Label("Up", systemImage: "arrow.up")
            }

            Button {
                Task { await viewModel.loadCurrentDirectory() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }

            Button {
                newFolderName = ""
                isShowingNewFolderDialog = true
            } label: {
                Label("New Folder", systemImage: "folder.badge.plus")
            }

            TextField("Filter files", text: $viewModel.filterText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)

            Toggle("Hidden", isOn: $viewModel.showsHiddenFiles)
                .toggleStyle(.switch)

            Spacer()

            if viewModel.hasSelection {
                Text("\(viewModel.selectedItemIDs.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                viewModel.enqueueDownloadSelected(using: transferManager)
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
            .disabled(!viewModel.hasDownloadableSelection)

            Button {
                moveDestination = viewModel.currentPath
                isShowingMoveDialog = true
            } label: {
                Label("Move to…", systemImage: "arrow.right.doc.on.clipboard")
            }
            .disabled(!viewModel.hasSelection)

            Divider()
                .frame(height: 16)

            // Asks first only when there is actually something to lose. A dialog that
            // appears every time teaches people to dismiss it without reading.
            Button {
                if transferManager.hasActiveJobs {
                    isShowingDisconnectConfirm = true
                } else {
                    onDisconnect()
                }
            } label: {
                Label("Disconnect", systemImage: "eject")
            }
        }
        .padding(12)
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
