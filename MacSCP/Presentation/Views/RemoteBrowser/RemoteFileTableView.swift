import SwiftUI
import AppKit

// MARK: - AppKit-backed file table with context menu

/// NSTableView subclass that builds the right-click context menu, selecting the
/// clicked row first if it isn't already part of the selection (macOS norm).
private final class FileNSTableView: NSTableView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let clicked = row(at: point)
        if clicked >= 0, !selectedRowIndexes.contains(clicked) {
            selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        }
        return (delegate as? RemoteFileTableView.Coordinator)?.contextMenu(forClickedRow: clicked)
    }
}

/// An NSTableView wrapper that hosts the SwiftUI `RemoteFileRow` in each cell,
/// giving correct full-row hit testing, native multi-selection, full-row
/// double-click, and a right-click context menu.
struct RemoteFileTableView: NSViewRepresentable {
    var items: [RemoteFileItem]
    @Binding var selection: Set<RemoteFileItem.ID>
    var onOpen: (RemoteFileItem) -> Void
    var onRename: (RemoteFileItem) -> Void
    var onMove: () -> Void
    var onDelete: () -> Void
    var onDownload: () -> Void
    var onNewFolder: () -> Void
    var onRefresh: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = FileNSTableView()
        tableView.headerView = nil
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        // 46 was sized for a two-line row that no longer exists. At one line it was
        // mostly empty space — and empty space here costs exactly what the list is
        // for: how many files you can see without scrolling.
        // Finder's list view row. 46 was sized for a two-line layout that no longer
        // exists; this is simply what the system uses for one line of 13 pt text.
        tableView.rowHeight = 24
        tableView.style = .inset
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.intercellSpacing = NSSize(width: 0, height: 0)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        context.coordinator.tableView = tableView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.items = items

        guard let tableView = coordinator.tableView else { return }

        coordinator.isApplyingExternalUpdate = true
        tableView.reloadData()
        let desired = IndexSet(
            items.enumerated().compactMap { selection.contains($0.element.id) ? $0.offset : nil }
        )
        if tableView.selectedRowIndexes != desired {
            tableView.selectRowIndexes(desired, byExtendingSelection: false)
        }
        coordinator.isApplyingExternalUpdate = false
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: RemoteFileTableView
        var items: [RemoteFileItem]
        weak var tableView: NSTableView?
        var isApplyingExternalUpdate = false
        private var clickedItem: RemoteFileItem?

        init(_ parent: RemoteFileTableView) {
            self.parent = parent
            self.items = parent.items
        }

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < items.count else { return nil }
            let item = items[row]
            let identifier = NSUserInterfaceItemIdentifier("RemoteFileCell")
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSHostingView<RemoteFileRow> {
                reused.rootView = RemoteFileRow(item: item)
                return reused
            }
            let hosting = NSHostingView(rootView: RemoteFileRow(item: item))
            hosting.identifier = identifier
            return hosting
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isApplyingExternalUpdate, let tableView else { return }
            let ids = tableView.selectedRowIndexes.compactMap { index -> RemoteFileItem.ID? in
                index < items.count ? items[index].id : nil
            }
            parent.selection = Set(ids)
        }

        @objc func handleDoubleClick(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0, row < items.count else { return }
            parent.onOpen(items[row])
        }

        // MARK: Context menu

        func contextMenu(forClickedRow row: Int) -> NSMenu {
            let selectedCount = tableView?.selectedRowIndexes.count ?? 0
            let menu = NSMenu()

            guard row >= 0, row < items.count else {
                addItem(to: menu, "New Folder…", #selector(menuNewFolder))
                addItem(to: menu, "Refresh", #selector(menuRefresh))
                clickedItem = nil
                return menu
            }

            let item = items[row]
            clickedItem = item

            if item.isDirectory {
                addItem(to: menu, "Open", #selector(menuOpen))
            } else {
                addItem(to: menu, "Download", #selector(menuDownload))
            }
            menu.addItem(.separator())

            if selectedCount <= 1 {
                addItem(to: menu, "Rename…", #selector(menuRename))
            }
            addItem(to: menu, selectedCount > 1 ? "Move \(selectedCount) Items…" : "Move to…", #selector(menuMove))
            menu.addItem(.separator())
            addItem(to: menu, selectedCount > 1 ? "Delete \(selectedCount) Items" : "Delete", #selector(menuDelete))
            menu.addItem(.separator())
            addItem(to: menu, "New Folder…", #selector(menuNewFolder))
            addItem(to: menu, "Refresh", #selector(menuRefresh))
            return menu
        }

        private func addItem(to menu: NSMenu, _ title: String, _ action: Selector) {
            let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
            menuItem.target = self
            menu.addItem(menuItem)
        }

        @objc private func menuOpen() { if let clickedItem { parent.onOpen(clickedItem) } }
        @objc private func menuRename() { if let clickedItem { parent.onRename(clickedItem) } }
        @objc private func menuMove() { parent.onMove() }
        @objc private func menuDelete() { parent.onDelete() }
        @objc private func menuDownload() { parent.onDownload() }
        @objc private func menuNewFolder() { parent.onNewFolder() }
        @objc private func menuRefresh() { parent.onRefresh() }
    }
}
