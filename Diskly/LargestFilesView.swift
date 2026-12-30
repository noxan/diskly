//
//  LargestFilesView.swift
//  Diskly
//
//  The 100 largest files below the current folder.
//

import SwiftUI
import UniformTypeIdentifiers

struct LargestFilesView: View {
    let model: AppModel

    @AppStorage(ViewMode.key) private var mode = ViewMode.sunburst
    @State private var result: Result?
    @FocusState private var focused: Bool

    private struct Result {
        let folder: FileNode
        let version: Int
        let files: [FileNode]
        /// `parent` is unowned: whatever a row hangs off must stay alive, even
        /// after the tree has dropped it.
        let ancestors: [FileNode]
    }

    private struct Request: Equatable {
        let folder: ObjectIdentifier
        let version: Int
        let scanning: Bool
    }

    var body: some View {
        if let folder = model.current {
            content(folder)
                .task(id: Request(folder: folder.id, version: model.version,
                                  scanning: model.isScanning)) {
                    let version = model.version, tree = model.treeID
                    guard let found = await model.largestFiles(below: folder),
                          tree == model.treeID, version == model.version else { return }   // tree changed
                    result = Result(folder: folder, version: version, files: found.files,
                                    ancestors: found.ancestors)
                }
        }
    }

    @ViewBuilder private func content(_ folder: FileNode) -> some View {
        if model.isScanning {
            ContentUnavailableView("Largest files appear when the scan finishes",
                                   systemImage: "doc.text.magnifyingglass")
        } else if let result, result.folder === folder {
            // Rows from before a tree change stay up, minus what it removed, so
            // nothing flickers while the new list is being computed.
            let files = result.version == model.version ? result.files
                : result.files.filter(isInTree)
            if files.isEmpty {
                ContentUnavailableView("No files", systemImage: "doc")
            } else {
                table(files, below: folder)
            }
        } else {
            ProgressView()
        }
    }

    private func table(_ files: [FileNode], below folder: FileNode) -> some View {
        let highlighted = files.first { $0 === model.selected }
        func file(_ ids: Set<FileNode.ID>) -> FileNode? { files.first { ids.contains($0.id) } }
        func show(_ node: FileNode) {
            model.showInEnclosingFolder(node)
            mode = .columns
        }
        return Table(files, selection: Binding(
            get: { highlighted?.id },
            set: { id in model.selected = files.first { $0.id == id } }
        )) {
            TableColumn("Name") { node in
                let marked = model.isDoomed(node)
                HStack(spacing: 8) {
                    Image(systemName: marked ? "trash" : icon(node))
                        .rowTint(marked ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(node.name).lineLimit(1).truncationMode(.middle)
                        .strikethrough(marked)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(marked ? "Marked for deletion" : "")
            }
            TableColumn("Where") { node in
                let path = location(node, below: folder)
                Text(path).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
                    .help(path)
            }
            TableColumn("Size") { node in
                Text(node.size.byteString).monospacedDigit()
            }
            .width(90)
            .alignment(.trailing)
        }
        .contextMenu(forSelectionType: FileNode.ID.self) { ids in
            if let node = file(ids) {
                Button("Show in Enclosing Folder") { show(node) }
                nodeContextMenu(model, node)
            }
        } primaryAction: { ids in
            if let node = file(ids) { show(node) }
        }
        .focused($focused)
        .onKeyPress(.return) {
            if let highlighted { show(highlighted) }
            return .handled
        }
        .nodeKeys(model) { highlighted }
        .onAppear { focused = true }
    }

    private func ancestors(_ node: FileNode) -> [FileNode] {
        var out: [FileNode] = []
        var n = node.parent
        while let c = n { out.append(c); n = c.parent }
        return out
    }

    private func isInTree(_ node: FileNode) -> Bool {
        var n = node
        while let parent = n.parent {
            if !parent.children.contains(n) { return false }
            n = parent
        }
        return n === model.root
    }

    private func location(_ node: FileNode, below folder: FileNode) -> String {
        let base = folder.isAggregate ? folder.parent : folder
        return ancestors(node).prefix { $0 !== base }.reversed()
            .map(\.name).joined(separator: " › ")
    }

    private func icon(_ node: FileNode) -> String {
        guard let type = UTType(filenameExtension: (node.name as NSString).pathExtension)
        else { return "doc" }
        if type.conforms(to: .movie) { return "film" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .diskImage) { return "externaldrive" }
        if type.conforms(to: .archive) { return "archivebox" }
        return "doc"
    }
}
