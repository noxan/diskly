//
//  NodeViews.swift
//  Diskly
//
//  What the scan views share: colours, rows, keys.
//

import SwiftUI

enum ViewMode: String, CaseIterable, Identifiable {
    case sunburst, map, columns, largest   // the order shown everywhere
    var id: Self { self }

    static let key = "viewMode"

    var title: String {
        switch self {
        case .sunburst: "Sunburst"
        case .columns: "Columns"
        case .map: "Map"
        case .largest: "Largest Files"
        }
    }

    var icon: String {
        switch self {
        case .sunburst: "chart.pie"
        case .columns: "rectangle.split.3x1"
        case .map: "square.grid.3x3"
        case .largest: "doc.text.magnifyingglass"
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .sunburst: "1"
        case .columns: "3"
        case .map: "2"
        case .largest: "4"
        }
    }

    var help: String { "\(title) (⌘\(shortcut.character))" }
}

/// View menu entries, Cmd-1...4.
struct ViewModeCommands: Commands {
    @AppStorage(ViewMode.key) private var mode = ViewMode.sunburst

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            ForEach(ViewMode.allCases) { m in
                Toggle(m.title, isOn: Binding(get: { mode == m }, set: { _ in mode = m }))
                    .keyboardShortcut(m.shortcut, modifiers: .command)
            }
            Divider()
        }
    }
}

/// File menu entries, acting on the key window.
struct OpenCommands: Commands {
    @FocusedValue(AppModel.self) private var model

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Choose Folder…") { model?.open() }
                .keyboardShortcut("o")
                .disabled(model == nil)
            Menu("Open Recent") {
                ForEach(model?.recents ?? []) { recent in
                    let path = recent.url.path
                    Button(path == "/" ? displayName(for: recent.url)
                           : (path as NSString).abbreviatingWithTildeInPath) {
                        model?.scanRecent(recent)
                    }
                }
            }
            .disabled(model?.recents.isEmpty != false)
        }
    }
}

// MARK: - Colours

/// Sunburst and Map: a child of the current folder has the hue of its place, six
/// in turn; "Other" and what is lumped into it are grey.
enum Palette {
    private static let hues: [Color] = [
        (0x257de0, 0x338ced), (0xf47230, 0xe76624), (0x00b894, 0x00a888),
        (0xf2a600, 0xd28e05), (0xee7fac, 0xe24d8b), (0x008a17, 0x0aac23),
    ].map { dynamic(light: $0.0, dark: $0.1) }
    private static let grey = dynamic(light: 0x999999, dark: 0x7f7f7f)

    static func color(_ index: Int?) -> Color {
        guard let index, hues.indices.contains(index) else { return grey }
        return hues[index]
    }

    /// Neutral, apart from the grey of small folders and from each other.
    static func color(_ reserved: ReservedSpace.Kind) -> Color {
        switch reserved {
        case .unscanned: dynamic(light: 0xcdcdcd, dark: 0x4d4d4d)
        case .trashed: dynamic(light: 0xbdbdbd, dark: 0x606060)
        case .free: dynamic(light: 0xe9e9e9, dark: 0x303030)
        }
    }

    private static func dynamic(light: Int, dark: Int) -> Color {
        func rgb(_ v: Int) -> NSColor {
            NSColor(srgbRed: Double(v >> 16 & 0xff) / 255, green: Double(v >> 8 & 0xff) / 255,
                    blue: Double(v & 0xff) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light)
        })
    }
}

extension AppModel {
    func sizeText(_ node: FileNode) -> String {
        if isRescanningFolder && scanningNode === node { return scannedBytes.byteStringFixed }
        return isLive && unfinished.contains(node.id) ? node.size.byteStringFixed : node.sizeText
    }
}

extension FileNode {
    var title: String { isAggregate ? "Other — \(aggregatedCount) items" : name }
    var canOpen: Bool { isDirectory && !children.isEmpty }
    var isSharedOnly: Bool { size == 0 && isShared }
    var sizeText: String { isSharedOnly ? "Shared" : size.byteString }

    static let sharedHelp =
        "Stored once and counted elsewhere. Deleting this frees little or no space."
}

// MARK: - Row

extension View {
    /// An icon's colour, or white on the accent fill of a highlighted row.
    func rowTint(_ style: some ShapeStyle) -> some View {
        modifier(RowTint(style: AnyShapeStyle(style)))
    }
}

private struct RowTint: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence
    let style: AnyShapeStyle

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased ? AnyShapeStyle(.white) : style)
    }
}

/// A legend colour dot, ringed in white on a highlighted row so that it stays
/// visible when its hue is close to the accent.
struct LegendDot: View {
    @Environment(\.backgroundProminence) private var prominence
    let color: Color

    var body: some View {
        Circle().fill(color)
            .overlay { if prominence == .increased { Circle().strokeBorder(.white, lineWidth: 1.5) } }
            .frame(width: 9, height: 9)
    }
}

/// Icon, name, size: the legend and the columns.
struct NodeRow<Icon: View>: View {
    let node: FileNode
    let marked: Bool
    let chevron: Bool
    let busy: Bool          // still being scanned
    let icon: Icon
    // Copied out of the node: a scan changes a node in place, and a row given
    // only the reference would not be redrawn.
    private let title: String
    private let size: String
    private let canOpen: Bool

    init(node: FileNode, marked: Bool, chevron: Bool = false, busy: Bool = false,
         @ViewBuilder icon: () -> Icon) {
        self.node = node
        self.marked = marked
        self.chevron = chevron
        self.busy = busy
        self.icon = icon()
        title = node.title
        size = node.sizeText
        canOpen = node.canOpen
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if marked { Image(systemName: "trash").rowTint(.red) }
                else { icon }
            }
            .frame(width: 16)
            .accessibilityHidden(true)
            Text(title)
                .lineLimit(1).truncationMode(.middle)
                .strikethrough(marked)
            Spacer(minLength: 8)
            if busy {
                ProgressView().controlSize(.mini).accessibilityLabel("Scanning")
            }
            Text(size)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(canOpen ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 3)
        .help(node.isSharedOnly ? FileNode.sharedHelp : "")
        .accessibilityElement(children: .combine)
        .accessibilityValue(marked ? "Marked for deletion" : "")
    }
}

/// The reserved parts, below the items in the legend: text, not rows.
struct ReservedRows: View {
    let spaces: [ReservedSpace]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(spaces) { space in
                HStack(spacing: 8) {
                    Circle().fill(Palette.color(space.kind))
                        .strokeBorder(.secondary, lineWidth: 0.5)
                        .frame(width: 9, height: 9)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(space.name)
                    Spacer(minLength: 8)
                    Text(space.size.byteString).monospacedDigit()
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Keys

extension View {
    /// Space previews and Delete toggles the mark of whatever the view highlights.
    func nodeKeys(_ model: AppModel, _ highlighted: @escaping () -> FileNode?) -> some View {
        func mark() -> KeyPress.Result {
            guard let node = highlighted() else { return .ignored }
            model.toggleMark(node)
            return .handled
        }
        return onKeyPress(.space) {
            if model.previewing { model.closePreview() }
            else if let node = highlighted() { model.startPreview(node) }
            return .handled
        }
        // The Delete key sends DEL, which `.delete` (backspace) does not match.
        .onKeyPress(keys: [.delete, .deleteForward, "\u{7F}"]) { _ in mark() }
    }
}
