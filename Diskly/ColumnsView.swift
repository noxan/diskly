//
//  ColumnsView.swift
//  Diskly
//
//  One list per folder from the scan root down, plus the selected folder.
//

import SwiftUI

struct ColumnsView: View {
    let model: AppModel
    @FocusState private var focused: ObjectIdentifier?
    /// On screen during the scan: keeps the scan's order when it ends.
    @State private var kept: Bool

    init(model: AppModel) {
        self.model = model
        _kept = State(initialValue: model.isLive)
    }

    private func items(_ folder: FileNode) -> [FileNode] { model.listed(folder, kept: kept) }

    var body: some View {
        let _ = model.version
        // An "Other" folder has no column: the one before it lists everything.
        let folders = model.breadcrumbs.filter { !$0.isAggregate }
        let selected = folders.last.flatMap {
            FileNode.standIn(for: model.selected, among: items($0))
        }
        let preview = selected.flatMap { $0.isDirectory && !items($0).isEmpty ? $0 : nil }
        let columns = folders + [preview].compactMap { $0 }

        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(columns.enumerated()), id: \.element.id) { i, folder in
                        column(folder, at: i, in: columns,
                               highlighted: i + 1 < folders.count ? folders[i + 1]
                                   : i + 1 == folders.count ? selected : nil)
                        Divider()
                    }
                }
            }
            .onChange(of: columns.last?.id, initial: true) { _, last in
                // After layout, or there is nothing to scroll to yet.
                Task { proxy.scrollTo(last, anchor: .trailing) }
            }
        }
        .onAppear { focused = folders.last?.id }
    }

    private func column(_ folder: FileNode, at i: Int, in columns: [FileNode],
                        highlighted: FileNode?) -> some View {
        let rows = items(folder)
        func row(_ ids: Set<FileNode.ID>) -> FileNode? { rows.first { ids.contains($0.id) } }
        /// Selecting in a column makes its folder the current one.
        func select(_ node: FileNode) {
            model.path = Array(columns[0...i].dropFirst())
            model.selected = node
            model.hovered = nil
        }
        func enter() {
            guard let highlighted, highlighted.canOpen else { return }
            model.drill(into: highlighted)
            model.selected = items(highlighted).first
            Task { focused = highlighted.id }
        }
        return List(selection: Binding(
            get: { highlighted?.id },
            // A list also reports "nothing" when its selected row goes away:
            // that must not navigate.
            set: { id in if let node = rows.first(where: { $0.id == id }) { select(node) } }
        )) {
            ForEach(rows) { node in
                NodeRow(node: node, marked: model.isDoomed(node), chevron: node.isDirectory,
                        busy: model.isLive && model.unfinished.contains(node.id)) {
                    Image(systemName: node.isDirectory ? "folder.fill" : "doc")
                        .rowTint(.tint)
                }
                .listRowSeparator(.hidden)
            }
        }
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: FileNode.ID.self) { ids in
            if let node = row(ids) { nodeContextMenu(model, node) }
        } primaryAction: { ids in
            if let node = row(ids) { model.drill(into: node) }
        }
        .focused($focused, equals: folder.id)
        .onKeyPress(.leftArrow) {
            if i > 0 {
                model.path = Array(columns[0..<i].dropFirst())
                model.selected = folder
                focused = columns[i - 1].id
            }
            return .handled
        }
        .onKeyPress(.rightArrow) { enter(); return .handled }
        .onKeyPress(.return) { enter(); return .handled }
        .nodeKeys(model) { highlighted }
        .accessibilityLabel("Contents of \(folder.name)")
        .frame(width: 240)
        .id(folder.id)
    }
}
