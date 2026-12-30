//
//  SunburstView.swift
//  Diskly
//
//  Three rings of the current folder, with a legend that is the keyboard and
//  VoiceOver path.
//

import SwiftUI
import AppKit   // NSApp: click count for double-click

struct SunburstView: View {
    let model: AppModel

    var body: some View {
        if let folder = model.current {
            HStack(spacing: 0) {
                SunburstChart(model: model, folder: folder)
                    .padding(16)
                Legend(model: model, folder: folder)
                    .frame(width: 320)
            }
        }
    }
}

// MARK: - Geometry

private struct Slice {
    let node: FileNode
    let ring: Int               // 0 = innermost
    let start, end: Double      // turns, clockwise from the top
    let hue: Int?
}

private enum Sunburst {
    /// Outer radius of the hole and of each ring, as a share of the radius.
    static let radii: [CGFloat] = [0.34, 0.61, 0.85, 1]
    static let smallest = 0.5 / 360

    static func slices(of folder: FileNode, _ model: AppModel, found: Double) -> [Slice] {
        var out: [Slice] = []
        let hues = model.hues(folder)
        func add(_ node: FileNode, _ ring: Int, _ start: Double, _ span: Double, _ hue: Int?) {
            let children = model.shown(node)
            // A folder still being scanned holds bytes not yet in any child.
            let total = Double(max(node.size, children.reduce(Int64(0)) { $0 + $1.size }))
            guard total > 0 else { return }
            var at = start
            for child in children {
                let share = Double(child.size) / total * span
                defer { at += share }
                guard share >= smallest else { continue }
                let hue = ring == 0 ? hues[child.id] : hue
                out.append(Slice(node: child, ring: ring, start: at, end: at + share, hue: hue))
                if ring < 2, child.isDirectory { add(child, ring + 1, at, share, hue) }
            }
        }
        add(folder, 0, 0, found, nil)
        return out
    }

    static func path(_ slice: Slice, center: CGPoint, radius: CGFloat) -> Path {
        path(ring: slice.ring, from: slice.start, to: slice.end, center: center, radius: radius)
    }

    static func path(ring: Int, from start: Double, to end: Double,
                     center: CGPoint, radius: CGFloat) -> Path {
        let inner = radius * radii[ring], outer = radius * radii[ring + 1]
        let from = Angle.degrees(start * 360 - 90), to = Angle.degrees(end * 360 - 90)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: from, endAngle: to, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: to, endAngle: from, clockwise: true)
        path.closeSubpath()
        return path
    }
}

private final class SliceCache {
    private var key = ""
    private var slices: [Slice] = []

    func slices(_ folder: FileNode, _ model: AppModel) -> (key: String, slices: [Slice]) {
        let k = "\(folder.id)|\(model.version)"
        if k != key {
            slices = Sunburst.slices(of: folder, model, found: model.parts(of: folder).found)
            key = k
        }
        return (key, slices)
    }
}

// MARK: - Chart

private struct SunburstChart: View {
    let model: AppModel
    let folder: FileNode

    @State private var cache = SliceCache()
    @FocusState private var focused: Bool

    var body: some View {
        let (key, slices) = cache.slices(folder, model)
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = max(0, min(geo.size.width, geo.size.height) / 2)
            let selected = highlighted(in: slices)
            let hovered = slices.first { $0.node === model.hovered }
            let shown = hovered?.node ?? folder

            ZStack {
                SunburstCanvas(key: key, slices: slices,
                               reserved: model.parts(of: folder).reserved, selectedID: selected?.id,
                               markedIDs: Set(model.marked.keys))
                    .equatable()
                // Hover is one overlaid shape; the canvas does not redraw.
                if let hovered {
                    Sunburst.path(hovered, center: center, radius: radius)
                        .fill(.white.opacity(0.22))
                        .allowsHitTesting(false)
                }
                VStack(spacing: 2) {
                    Text(size(of: shown)).font(.title.weight(.bold)).monospacedDigit()
                    Text(shown.title).foregroundStyle(.secondary)
                        .lineLimit(2).multilineTextAlignment(.center)
                    if shown === model.root, let disk = model.disk {
                        Text("of \(disk.capacity.byteString)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .minimumScaleFactor(0.5)
                .frame(width: radius * Sunburst.radii[0] * 1.6)
                .allowsHitTesting(false)
            }
            .contentShape(Circle())
            .gesture(SpatialTapGesture().onEnded { tap in
                focused = true
                if distance(tap.location, center) < radius * Sunburst.radii[0] {
                    model.goUp()
                } else if let slice = hit(slices, tap.location, center, radius) {
                    if NSApp.currentEvent?.clickCount == 2 { model.drill(into: slice.node) }
                    else { model.selected = slice.node }
                } else {
                    model.selected = nil
                }
            })
            .onContinuousHover { phase in
                let node: FileNode? = if case .active(let p) = phase {
                    hit(slices, p, center, radius)?.node
                } else { nil }
                if model.hovered !== node { model.hovered = node }
            }
            .contextMenu {
                if let target = model.hovered { nodeContextMenu(model, target) }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.upArrow) { step(slices, -1) }
        .onKeyPress(.downArrow) { step(slices, 1) }
        .onKeyPress(.leftArrow) { ascend(slices) }
        .onKeyPress(.rightArrow) { descend(slices) }
        .onKeyPress(.return) {
            if let node = highlighted(in: slices) { model.drill(into: node) }
            return .handled
        }
        .nodeKeys(model) { highlighted(in: slices) }
        .accessibilityElement()
        .accessibilityLabel(summary)
    }

    private var summary: String {
        let largest = folder.sortedChildren.prefix(3)
            .map { "\($0.name), \($0.size.byteString)" }.joined(separator: "; ")
        return "Sunburst chart of \(folder.name), \(size(of: folder)). "
            + "Largest: \(largest). The list beside it has every item."
            + model.reserved(for: folder).map { " \($0.name): \($0.size.byteString)." }.joined()
    }

    private func size(of node: FileNode) -> String { model.sizeText(node) }

    private func highlighted(in slices: [Slice]) -> FileNode? {
        FileNode.standIn(for: model.selected, among: slices.map(\.node))
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private func hit(_ slices: [Slice], _ p: CGPoint, _ center: CGPoint,
                     _ radius: CGFloat) -> Slice? {
        let r = distance(p, center) / radius
        guard let ring = (0..<3).first(where: {
            r >= Sunburst.radii[$0] && r < Sunburst.radii[$0 + 1]
        }) else { return nil }
        var turn = atan2(p.x - center.x, center.y - p.y) / (2 * .pi)
        if turn < 0 { turn += 1 }
        return slices.first { $0.ring == ring && turn >= $0.start && turn < $0.end }
    }

    // Keyboard: up/down walk the slices of one folder, left/right change ring.
    private func current(_ slices: [Slice]) -> Slice? {
        let node = highlighted(in: slices)
        return slices.first { $0.node === node }
    }

    private func parent(of slice: Slice, in slices: [Slice]) -> Slice? {
        slices.first { $0.ring == slice.ring - 1 && $0.start <= slice.start && $0.end >= slice.end - 1e-9 }
    }

    private func step(_ slices: [Slice], _ by: Int) -> KeyPress.Result {
        guard let at = current(slices) else {
            model.selected = slices.first?.node
            return .handled
        }
        let up = parent(of: at, in: slices)?.node
        let siblings = slices.filter { $0.ring == at.ring && parent(of: $0, in: slices)?.node === up }
        if let i = siblings.firstIndex(where: { $0.node === at.node }) {
            model.selected = siblings[(i + by + siblings.count) % siblings.count].node
        }
        return .handled
    }

    private func ascend(_ slices: [Slice]) -> KeyPress.Result {
        if let at = current(slices), let up = parent(of: at, in: slices) { model.selected = up.node }
        else { model.goUp() }
        return .handled
    }

    private func descend(_ slices: [Slice]) -> KeyPress.Result {
        if let at = current(slices),
           let child = slices.first(where: { $0.ring == at.ring + 1 && parent(of: $0, in: slices)?.node === at.node }) {
            model.selected = child.node
        }
        return .handled
    }
}

/// The rings. Equatable so hovering never redraws them.
private struct SunburstCanvas: View, Equatable {
    let key: String
    let slices: [Slice]
    let reserved: [(space: ReservedSpace, from: Double, to: Double)]     // inner ring
    let selectedID: ObjectIdentifier?
    let markedIDs: Set<ObjectIdentifier>

    static func == (l: SunburstCanvas, r: SunburstCanvas) -> Bool {
        l.key == r.key && l.selectedID == r.selectedID && l.markedIDs == r.markedIDs
    }

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = max(0, min(size.width, size.height) / 2)
            let background = GraphicsContext.Shading.color(Color(nsColor: .windowBackgroundColor))
            var selection: Path?
            for part in reserved {
                let path = Sunburst.path(ring: 0, from: part.from, to: part.to,
                                         center: center, radius: radius)
                ctx.fill(path, with: .color(Palette.color(part.space.kind)))
                ctx.stroke(path, with: background, lineWidth: 1.5)
            }
            for slice in slices {
                let path = Sunburst.path(slice, center: center, radius: radius)
                let marked = slice.node.isWithin(markedIDs)
                let color = marked ? Color.red : Palette.color(slice.hue)
                ctx.fill(path, with: .color(color.opacity([1, 0.55, 0.3][slice.ring])))
                ctx.stroke(path, with: background, lineWidth: slice.ring == 0 ? 1.5 : 2)
                if slice.node.id == selectedID { selection = path }
            }
            if let selection { ctx.stroke(selection, with: .color(.primary), lineWidth: 2) }
        }
    }
}

// MARK: - Legend

private struct Legend: View {
    let model: AppModel
    let folder: FileNode

    @FocusState private var focused: Bool

    var body: some View {
        let _ = model.version
        let rows = model.listed(folder)
        let hues = model.hues(folder)
        let highlighted = FileNode.standIn(for: model.selected, among: rows)
        let reserved = model.reserved(for: folder)
        VStack(spacing: 0) {
            List(selection: Binding(
                get: { highlighted?.id },
                set: { id in model.selected = rows.first { $0.id == id } }
            )) {
                ForEach(rows) { node in
                    NodeRow(node: node, marked: model.isDoomed(node)) {
                        if node.isSharedOnly {
                            Circle().strokeBorder(.secondary, lineWidth: 1.5).frame(width: 9, height: 9)
                        } else {
                            LegendDot(color: Palette.color(hues[node.id]))
                        }
                    }
                    .listRowSeparator(.hidden)
                }
            }
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: FileNode.ID.self) { ids in
                if let node = rows.first(where: { ids.contains($0.id) }) {
                    nodeContextMenu(model, node)
                }
            } primaryAction: { ids in
                if let node = rows.first(where: { ids.contains($0.id) }) { model.drill(into: node) }
            }
            .focused($focused)
            .onKeyPress(.return) {
                if let highlighted { model.drill(into: highlighted) }
                return .handled
            }
            .onKeyPress(.leftArrow) { model.goUp(); return .handled }
            .onKeyPress(.rightArrow) {
                if let highlighted { model.drill(into: highlighted) }
                return .handled
            }
            .nodeKeys(model) { highlighted }
            .accessibilityLabel("Contents of \(folder.name)\(model.isOrdered(folder) ? "" : ", largest first")")
            .onAppear { focused = true }
            if !reserved.isEmpty {
                Divider()
                ReservedRows(spaces: reserved).padding(.horizontal, 18).padding(.vertical, 10)
            }
        }
    }
}
