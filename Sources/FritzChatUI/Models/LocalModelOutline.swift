import AppKit
import SwiftUI

enum LocalModelOutlineRow {
    case heading(LocalModelResults.Group.ID, String, Int)
    case model(LocalModelRow)
    case details(String)
}

/// AppKit owns navigation, disclosure and scrolling. Each model has one
/// nonselectable child for the host's SwiftUI setup controls.
struct LocalModelOutline<Content: View>: NSViewRepresentable {
    let groups: [LocalModelResults.Group]
    @Binding var selection: String?
    @Binding var lineInsets: EdgeInsets
    @ViewBuilder let content: (LocalModelOutlineRow) -> Content

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let outline = ModelOutlineView()
        outline.setAccessibilityLabel("Local Models")
        outline.style = .inset
        outline.headerView = nil
        outline.floatsGroupRows = true
        outline.autoresizingMask = [.width]
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.indentationPerLevel = 0
        outline.usesAutomaticRowHeights = true
        outline.rowHeight = 26
        let column = NSTableColumn(identifier: .init("model"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.delegate = context.coordinator
        outline.dataSource = context.coordinator
        scroll.documentView = outline
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let outline = scroll.documentView as? ModelOutlineView else { return }
        outline.lineInsets = $lineInsets
        context.coordinator.update(outline, parent: self, environment: context.environment)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let outline = scroll.documentView as? ModelOutlineView else { return }
        outline.delegate = nil
        outline.dataSource = nil
        outline.lineInsets = nil
    }

    @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private var parent: LocalModelOutline
        private var environment = EnvironmentValues()
        private var roots: [Item] = []
        private var models: [String: Item] = [:]
        private var expanded: Item?
        private var updating = false

        init(_ parent: LocalModelOutline) { self.parent = parent }

        func update(_ outline: NSOutlineView, parent: LocalModelOutline, environment: EnvironmentValues) {
            updating = true
            defer { updating = false }
            self.parent = parent
            self.environment = environment

            // Preserve the live SwiftUI controls and scroll position during
            // progress updates. Only a different set or order needs a reload.
            if !rootsMatch(parent.groups) {
                models.removeAll(keepingCapacity: true)
                roots = parent.groups.flatMap { group -> [Item] in
                    let children = group.rows.map { row in
                        let model = Item(.model(row), children: [Item(.details(row.id))])
                        models[row.id] = model
                        return model
                    }
                    guard let title = group.title else { return children }
                    return [Item(.heading(group.id, title, children.count), children: children)]
                }
                expanded = nil
                outline.usesAlternatingRowBackgroundColors = !roots.isEmpty
                outline.reloadData()
                for item in roots where item.isHeading { outline.expandItem(item) }
            } else {
                for group in parent.groups {
                    for row in group.rows { models[row.id]?.row = .model(row) }
                }
                outline.enumerateAvailableRowViews { view, index in
                    guard index >= 0, index < outline.numberOfRows, let item = outline.item(atRow: index) as? Item,
                          let cell = view.view(atColumn: 0) as? HostedCell else { return }
                    cell.update(self.parent.content(item.row), environment: environment)
                }
            }

            applySelection(parent.selection.flatMap { models[$0] }, in: outline)
        }

        private func applySelection(_ selected: Item?, in outline: NSOutlineView) {
            let reveal = selected !== expanded
            if reveal, let expanded { outline.collapseItem(expanded) }
            expanded = selected
            guard let selected else {
                if outline.selectedRow >= 0 { outline.deselectAll(nil) }
                return
            }
            let row = outline.row(forItem: selected)
            guard row >= 0 else { return }
            if outline.selectedRow != row {
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            if !outline.isItemExpanded(selected) { outline.expandItem(selected) }
            guard reveal else { return }

            // Bring an offscreen child into the view hierarchy before measuring
            // its SwiftUI height. Keep the summary below any pinned heading.
            outline.scrollRowToVisible(row + 1)
            DispatchQueue.main.async { [weak outline, weak selected] in
                guard let outline, let selected, outline.isItemExpanded(selected),
                      outline.row(forItem: selected) == outline.selectedRow else { return }
                outline.layoutSubtreeIfNeeded()
                let row = outline.selectedRow
                var rect = outline.rect(ofRow: row).union(outline.rect(ofRow: row + 1))
                if let heading = outline.parent(forItem: selected) {
                    let height = outline.rect(ofRow: outline.row(forItem: heading)).height
                    rect.origin.y -= height
                    rect.size.height += height
                }
                rect.size.height = min(rect.height, outline.visibleRect.height)
                outline.scrollToVisible(rect)
            }
        }

        private func rootsMatch(_ groups: [LocalModelResults.Group]) -> Bool {
            if groups.count == 1, let group = groups.first, group.title == nil {
                return roots.elementsEqual(group.rows) { $0.modelID == $1.id }
            }
            return roots.elementsEqual(groups) { item, group in
                guard case let .heading(id, title, _) = item.row, id == group.id, title == group.title else { return false }
                return item.children.elementsEqual(group.rows) { $0.modelID == $1.id }
            }
        }

        private func children(of item: Any?) -> [Item] {
            (item as? Item)?.children ?? roots
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            children(of: item).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            children(of: item)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !children(of: item).isEmpty
        }

        func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
            (item as? Item)?.isHeading == true
        }

        func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
            (item as? Item)?.modelID != nil
        }

        func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
            (item as? Item)?.modelID != nil
        }

        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            (item as? Item)?.modelID != nil
        }

        func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?,
                         item: Any) -> String? {
            guard let item = item as? Item, case .model(let row) = item.row else { return nil }
            return row.name
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let outline = notification.object as? NSOutlineView else { return }
            let row = outline.selectedRow
            let id = row >= 0 ? (outline.item(atRow: row) as? Item)?.modelID : nil
            if parent.selection != id { parent.selection = id }
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !updating, let id = (notification.userInfo?["NSObject"] as? Item)?.modelID else { return }
            if parent.selection != id { parent.selection = id }
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !updating, let id = (notification.userInfo?["NSObject"] as? Item)?.modelID else { return }
            if parent.selection == id { parent.selection = nil }
        }

        // Each host is a separate SwiftUI root. Forward the scene environment
        // for actions such as opening the Model Storage preference.
        private struct Cell: View {
            let content: Content
            let environment: EnvironmentValues
            var body: some View { content.environment(\.self, environment) }
        }

        private final class HostedCell: NSTableCellView {
            private let host: NSHostingView<Cell>

            init(_ content: Content, environment: EnvironmentValues) {
                host = NSHostingView(rootView: Cell(content: content, environment: environment))
                super.init(frame: .zero)
                host.sceneBridgingOptions = []
                host.sizingOptions = .intrinsicContentSize
                host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                host.translatesAutoresizingMaskIntoConstraints = false
                addSubview(host)
                NSLayoutConstraint.activate([
                    host.topAnchor.constraint(equalTo: topAnchor),
                    host.bottomAnchor.constraint(equalTo: bottomAnchor),
                    host.leadingAnchor.constraint(equalTo: leadingAnchor),
                    host.trailingAnchor.constraint(equalTo: trailingAnchor),
                ])
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }

            // AppKit updates this when focus moves between the list and search.
            override var backgroundStyle: NSView.BackgroundStyle {
                didSet {
                    if oldValue != backgroundStyle {
                        update(host.rootView.content, environment: host.rootView.environment)
                    }
                }
            }

            func update(_ content: Content, environment: EnvironmentValues) {
                var environment = environment
                environment.backgroundProminence = backgroundStyle == .emphasized ? .increased : .standard
                host.rootView = Cell(content: content, environment: environment)
            }
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("LocalModelCell")
            let content = parent.content(item.row)
            if let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? HostedCell {
                cell.update(content, environment: environment)
                return cell
            }
            let cell = HostedCell(content, environment: environment)
            cell.identifier = identifier
            return cell
        }
    }
}

private final class Item: NSObject {
    var row: LocalModelOutlineRow
    let children: [Item]

    init(_ row: LocalModelOutlineRow, children: [Item] = []) {
        self.row = row
        self.children = children
    }

    var isHeading: Bool {
        if case .heading = row { return true }
        return false
    }

    var modelID: String? {
        if case .model(let model) = row { return model.id }
        return nil
    }
}

private final class ModelOutlineView: NSOutlineView {
    var lineInsets: Binding<EdgeInsets>?
    private var lastInsets: EdgeInsets?

    // Match the SwiftUI sort buttons to the actual summary column, including
    // the disclosure gutter and the user's scrollbar preference.
    override func layout() {
        super.layout()
        guard let scroll = enclosingScrollView, numberOfRows > 0 else { return }
        let first = (item(atRow: 0) as? Item)?.isHeading == true ? 1 : 0
        guard first < numberOfRows else { return }
        let frame = convert(frameOfCell(atColumn: 0, row: first), to: scroll)
        guard frame.width > 0, frame.maxX <= scroll.bounds.width else { return }
        let left = frame.minX
        let right = scroll.bounds.width - frame.maxX
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let insets = EdgeInsets(top: 0, leading: rtl ? right : left, bottom: 0, trailing: rtl ? left : right)
        guard lastInsets != insets else { return }
        lastInsets = insets
        DispatchQueue.main.async { [weak self] in
            guard let self, lastInsets == insets else { return }
            lineInsets?.wrappedValue = insets
        }
    }

    override func cancelOperation(_ sender: Any?) {
        guard selectedRow >= 0 else { return super.cancelOperation(sender) }
        deselectAll(sender)
    }
}
