import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PaperLensCore

/// The library as an outline: folders that fold with an animation, and rows that can be dragged to
/// reorder them or to move a paper into or out of a folder.
struct SidebarOutline: NSViewRepresentable {
    @EnvironmentObject var store: AppStore

    /// Rows are laid out here instead of by AppKit: no disclosure triangle (the folder row draws its own),
    /// papers in a folder a little to the right.
    final class Outline: NSOutlineView {
        static let side: CGFloat = 12, step: CGFloat = 14

        static func cellWidth(column: CGFloat, level: Int) -> CGFloat { max(80, column - 2 * side - CGFloat(max(0, level)) * step) }

        override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }
        override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
            let r = rect(ofRow: row), indent = CGFloat(max(0, level(forRow: row))) * Self.step
            return NSRect(x: Self.side + indent, y: r.minY, width: Self.cellWidth(column: r.width, level: level(forRow: row)), height: r.height)
        }
    }

    /// The selected paper is a white card; the row under the pointer gets a light ground.
    final class RowView: NSTableRowView {
        private var over = false { didSet { if over != oldValue { needsDisplay = true } } }
        private var tracking: NSTrackingArea?

        // Keeps the text dark on the white card, also while the list has the keyboard.
        override var isEmphasized: Bool { get { false } set {} }
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
        override var isSelected: Bool { didSet { needsDisplay = true } }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            tracking = area
        }
        override func mouseEntered(with event: NSEvent) { over = true }
        override func mouseExited(with event: NSEvent) { over = false }
        override func prepareForReuse() { super.prepareForReuse(); over = false }

        private var card: NSBezierPath {
            let frame = subviews.first { $0 is NSTableCellView }?.frame ?? bounds.insetBy(dx: Outline.side, dy: 0)
            return NSBezierPath(roundedRect: NSRect(x: frame.minX, y: 1.5, width: frame.width, height: bounds.height - 4), xRadius: 11, yRadius: 11)
        }

        override func drawBackground(in dirtyRect: NSRect) {
            guard over, !isSelected else { return }
            PL.hoverNS.setFill()
            card.fill()
        }

        override func drawSelection(in dirtyRect: NSRect) {
            let path = card
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.1)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 2
            shadow.set()
            PL.cardNS.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            PL.lineNS.setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
            PL.accentNS.withAlphaComponent(0.12).setFill()
            PL.accentNS.setStroke()
            let path = card
            path.fill()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = Outline()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .plain
        outline.intercellSpacing = .zero
        outline.rowSizeStyle = .custom
        outline.usesAutomaticRowHeights = false
        outline.postsFrameChangedNotifications = true
        outline.indentationPerLevel = 0
        outline.backgroundColor = .clear
        outline.allowsEmptySelection = true
        outline.autosaveExpandedItems = false
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.action = #selector(Coordinator.rowClicked(_:))
        outline.registerForDraggedTypes([Coordinator.rowType, .fileURL, .URL, .string])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        let menu = NSMenu()
        menu.delegate = context.coordinator
        outline.menu = menu
        context.coordinator.outline = outline
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.frameChanged(_:)),
                                               name: NSView.frameDidChangeNotification, object: outline)

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 14, right: 0)
        scroll.scrollerStyle = .overlay
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        // With a mouse attached, macOS turns it into a bar that always takes room.
        if nsView.scrollerStyle != .overlay { nsView.scrollerStyle = .overlay }
        context.coordinator.sync()
    }

    final class Node: NSObject {
        let id: String
        let isFolder: Bool
        init(id: String, isFolder: Bool) { self.id = id; self.isFolder = isFolder }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        static let rowType = NSPasteboard.PasteboardType("com.paperlens.sidebar-row")

        let store: AppStore
        weak var outline: NSOutlineView?
        private var nodes: [String: Node] = [:]
        private var structure = LibraryFolders()
        private var loaded = false
        private var syncing = false

        init(store: AppStore) { self.store = store }

        private func node(_ id: String, folder: Bool) -> Node {
            let key = (folder ? "f:" : "p:") + id
            if let n = nodes[key] { return n }
            let n = Node(id: id, isFolder: folder)
            nodes[key] = n
            return n
        }

        private func node(for item: LibraryFolders.Item) -> Node {
            switch item {
            case .paper(let id): return node(id, folder: false)
            case .folder(let f): return node(f.id, folder: true)
            }
        }

        /// Brings the outline in line with the store: rows, folded state, row contents, selection.
        func sync() {
            guard let outline else { return }
            syncing = true
            defer { syncing = false }
            var flat = store.folders
            flat.setAllCollapsed(false)
            if !loaded || flat != structure {
                structure = flat
                loaded = true
                outline.reloadData()
            }
            for folder in store.folders.folders {
                let n = node(folder.id, folder: true)
                if folder.collapsed, outline.isItemExpanded(n) { outline.collapseItem(n) }
                if !folder.collapsed, !outline.isItemExpanded(n) { outline.expandItem(n) }
            }
            for row in 0..<outline.numberOfRows {
                guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? HostCell,
                      let n = outline.item(atRow: row) as? Node else { continue }
                cell.host.rootView = rowView(n)
            }
            // Titles wrap and progress bars come and go: measure every row again.
            if outline.numberOfRows > 0 {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
                }
            }
            let wanted = store.selectedID.map { outline.row(forItem: node($0, folder: false)) } ?? -1
            if wanted != outline.selectedRow {
                if wanted >= 0 {
                    outline.selectRowIndexes([wanted], byExtendingSelection: false)
                    // Opened from somewhere else, such as the search: show where it is.
                    outline.scrollRowToVisible(wanted)
                } else { outline.deselectAll(nil) }
            }
        }

        private func rowView(_ n: Node) -> AnyView {
            if n.isFolder {
                let f = store.folders.folder(n.id)
                return AnyView(FolderRow(name: f?.name ?? "", count: f?.papers.count ?? 0, open: f?.collapsed == false))
            }
            guard let entry = store.entry(n.id) else { return AnyView(EmptyView()) }
            return AnyView(LibraryRow(entry: entry, active: store.activeTaskIDs.contains(n.id), selected: store.selectedID == n.id, notes: store.noteCounts[n.id], note: store.rowNote(entry),
                                      bookmark: store.bookmarks[n.id]))
        }

        // MARK: Data

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let n = item as? Node else { return store.folders.items.count }
            return n.isFolder ? (store.folders.folder(n.id)?.papers.count ?? 0) : 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let n = item as? Node else {
                let items = store.folders.items
                return index < items.count ? node(for: items[index]) : Node(id: "", isFolder: false)
            }
            let papers = store.folders.folder(n.id)?.papers ?? []
            return index < papers.count ? node(papers[index], folder: false) : Node(id: "", isFolder: false)
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.isFolder == true }

        // MARK: Rows

        private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
        private var lastWidth: CGFloat = 0

        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            guard let n = item as? Node else { return 24 }
            let column = outlineView.tableColumns.first?.width ?? outlineView.bounds.width
            let width = Outline.cellWidth(column: column, level: outlineView.level(forItem: item))
            sizer.rootView = rowView(n)
            return max(22, ceil(sizer.sizeThatFits(in: CGSize(width: width, height: 10_000)).height))
        }

        @objc func frameChanged(_ note: Notification) {
            guard let outline, abs(outline.bounds.width - lastWidth) > 0.5, outline.numberOfRows > 0 else { return }
            lastWidth = outline.bounds.width
            outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
        }

        final class HostCell: NSTableCellView {
            let host = NSHostingView(rootView: AnyView(EmptyView()))
            override init(frame: NSRect) {
                super.init(frame: frame)
                host.translatesAutoresizingMaskIntoConstraints = false
                addSubview(host)
                NSLayoutConstraint.activate([
                    host.leadingAnchor.constraint(equalTo: leadingAnchor), host.trailingAnchor.constraint(equalTo: trailingAnchor),
                    host.topAnchor.constraint(equalTo: topAnchor), host.bottomAnchor.constraint(equalTo: bottomAnchor),
                ])
            }
            required init?(coder: NSCoder) { fatalError() }
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let n = item as? Node else { return nil }
            let id = NSUserInterfaceItemIdentifier("row")
            let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? HostCell ?? {
                let c = HostCell(frame: .zero)
                c.identifier = id
                return c
            }()
            cell.host.rootView = rowView(n)
            return cell
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { RowView() }

        /// Only papers can be selected, and a click on a folder or on empty space leaves the open paper selected.
        func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
            guard let row = proposed.first, (outlineView.item(atRow: row) as? Node)?.isFolder == false else { return outlineView.selectedRowIndexes }
            return [row]
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let outline, let n = outline.item(atRow: outline.selectedRow) as? Node, !n.isFolder else { return }
            if store.selectedID != n.id { store.selectedID = n.id }
        }

        /// A click anywhere on a folder row folds or unfolds it.
        @objc func rowClicked(_ sender: Any?) {
            guard let outline, let n = outline.item(atRow: outline.clickedRow) as? Node, n.isFolder else { return }
            if outline.isItemExpanded(n) { outline.animator().collapseItem(n) } else { outline.animator().expandItem(n) }
        }

        func outlineViewItemDidExpand(_ notification: Notification) { folded(notification, false) }
        func outlineViewItemDidCollapse(_ notification: Notification) { folded(notification, true) }

        private func folded(_ notification: Notification, _ collapsed: Bool) {
            guard !syncing, let n = notification.userInfo?["NSObject"] as? Node, n.isFolder else { return }
            store.changeFolders { $0.setCollapsed(collapsed, folder: n.id) }
        }

        // MARK: Drag and drop

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let n = item as? Node, !n.id.isEmpty else { return nil }
            let pb = NSPasteboardItem()
            pb.setString((n.isFolder ? "f:" : "p:") + n.id, forType: Self.rowType)
            return pb
        }

        private func dragged(_ info: NSDraggingInfo) -> (folder: Bool, id: String)? {
            guard let s = info.draggingPasteboard.string(forType: Self.rowType), s.count > 2 else { return nil }
            return (s.hasPrefix("f:"), String(s.dropFirst(2)))
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                         proposedChildIndex index: Int) -> NSDragOperation {
            guard let drag = dragged(info) else {
                // A file, link or text from outside: the whole list is the target.
                outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return .copy
            }
            let target = item as? Node
            let rootCount = store.folders.items.count
            if drag.folder {
                // Folders stay at the top level.
                if let target {
                    let top = target.isFolder ? target : (outlineView.parent(forItem: target) as? Node ?? target)
                    if top.id == drag.id { return [] }
                    outlineView.setDropItem(nil, dropChildIndex: outlineView.childIndex(forItem: top) + 1)
                } else if index == NSOutlineViewDropOnItemIndex {
                    outlineView.setDropItem(nil, dropChildIndex: rootCount)
                }
                return .move
            }
            if let target, !target.isFolder {
                // Dropped on a paper: put it right after that paper, in the same place.
                let parent = outlineView.parent(forItem: target)
                outlineView.setDropItem(parent, dropChildIndex: outlineView.childIndex(forItem: target) + 1)
            } else if target == nil, index == NSOutlineViewDropOnItemIndex {
                // Empty space below the rows: top level, at the end.
                outlineView.setDropItem(nil, dropChildIndex: rootCount)
            }
            return .move
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            guard let drag = dragged(info) else { return acceptExternal(info.draggingPasteboard) }
            let target = item as? Node
            let at: Int? = index == NSOutlineViewDropOnItemIndex ? nil : index
            if drag.folder {
                store.changeFolders { $0.moveFolder(drag.id, at: at ?? $0.items.count) }
            } else if let target, target.isFolder {
                store.changeFolders { f in
                    f.movePaper(drag.id, toFolder: target.id, at: at)
                    f.setCollapsed(false, folder: target.id)
                }
            } else {
                store.changeFolders { $0.movePaper(drag.id, toFolder: nil, at: at ?? $0.items.count) }
            }
            return true
        }

        private func acceptExternal(_ pb: NSPasteboard) -> Bool {
            if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
                urls.forEach { store.addPaper($0.isFileURL ? $0.path : $0.absoluteString) }
                return true
            }
            if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                store.addPaper(text)
                return true
            }
            return false
        }

        // MARK: Menu

        private final class Item: NSMenuItem {
            var run: (() -> Void)?
            convenience init(_ title: String, enabled: Bool = true, _ run: @escaping () -> Void) {
                self.init(title: title, action: #selector(fire), keyEquivalent: "")
                self.run = run
                target = self
                isEnabled = enabled
            }
            @objc func fire() { run?() }
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            menu.autoenablesItems = false
            guard let outline else { return }
            let store = self.store
            guard let n = outline.item(atRow: outline.clickedRow) as? Node else {
                menu.addItem(Item(L("New Folder...")) { store.newFolder() })
                menu.addItem(Item(L("Open All Folders"), enabled: !store.folders.folders.isEmpty) { store.changeFolders { $0.setAllCollapsed(false) } })
                menu.addItem(Item(L("Close All Folders"), enabled: !store.folders.folders.isEmpty) { store.changeFolders { $0.setAllCollapsed(true) } })
                return
            }
            if n.isFolder {
                menu.addItem(Item(L("Rename...")) { store.renameFolder(n.id) })
                menu.addItem(Item(L("Remove Folder Only (Keep Papers)")) { store.changeFolders { $0.removeFolder(n.id) } })
                return
            }
            let id = n.id
            let active = store.activeTaskIDs.contains(id)
            menu.addItem(Item(L("Start or Continue Translation"), enabled: !active) { store.translate(id) })
            menu.addItem(Item(L("Cancel translation"), enabled: active) { store.cancel(id) })
            menu.addItem(Item(store.saveLabel, enabled: store.settings.keepFiles != "app") { store.saveFiles(id) })
            menu.addItem(.separator())
            let move = NSMenuItem(title: L("Move to Folder"), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.autoenablesItems = false
            let current = store.folders.folder(containing: id)?.id
            for f in store.folders.folders {
                let item = Item(f.name, enabled: f.id != current) { store.changeFolders { $0.movePaper(id, toFolder: f.id); $0.setCollapsed(false, folder: f.id) } }
                item.state = f.id == current ? .on : .off
                sub.addItem(item)
            }
            if !store.folders.folders.isEmpty { sub.addItem(.separator()) }
            sub.addItem(Item(L("Out of the Folder"), enabled: current != nil) { store.changeFolders { $0.movePaper(id, toFolder: nil) } })
            sub.addItem(Item(L("New Folder...")) { store.newFolder(with: [id]) })
            move.submenu = sub
            menu.addItem(move)
            menu.addItem(.separator())
            menu.addItem(Item(L("Show in Finder")) { store.selectedID = id; store.revealSelected() })
            if let note = store.entry(id)?.vaultNotePath {
                menu.addItem(Item(L("Open Obsidian Note")) { NSWorkspace.shared.open(URL(fileURLWithPath: note)) })
            }
            menu.addItem(.separator())
            menu.addItem(Item(L("Delete from Library")) { store.confirmRemove(id) })
        }
    }
}
