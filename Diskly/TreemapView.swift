//
//  TreemapView.swift
//  Diskly
//
//  Map: squarified treemap of a folder, two levels deep.
//

import SwiftUI
import AppKit   // NSApp — read click count for double-click drilling

struct Tile {
    let node: FileNode
    let rect: CGRect
}

enum Treemap {
    /// Squarified treemap layout (Bruls et al.). Keeps tiles near square so
    /// sizes stay visually comparable.
    /// `sorted: false` keeps the given order, which a scan holds fixed.
    static func layout(_ nodes: [FileNode], in rect: CGRect, sorted: Bool = true) -> [Tile] {
        var positive = nodes.filter { $0.size > 0 }
        if sorted { positive.sort { $0.size > $1.size } }
        let total = Double(positive.reduce(Int64(0)) { $0 + $1.size })
        guard total > 0, rect.width > 1, rect.height > 1 else { return [] }

        let fullArea = Double(rect.width * rect.height)
        let items = positive.map { (node: $0, area: Double($0.size) / total * fullArea) }

        var tiles: [Tile] = []
        var free = rect
        var row: [(node: FileNode, area: Double)] = []

        func side() -> Double { Double(min(free.width, free.height)) }

        // Worst (largest) aspect ratio of a row.
        var sum = 0.0                              // area of `row`
        func worst(_ sum: Double, _ largest: Double, _ smallest: Double, _ w: Double) -> Double {
            guard sum > 0, smallest > 0, w > 0 else { return .infinity }
            let w2 = w * w, s2 = sum * sum
            return max(w2 * largest / s2, s2 / (w2 * smallest))
        }

        func placeRow() {
            let s = sum
            sum = 0
            let w = side()
            guard s > 0, w > 0 else { row = []; return }
            let thickness = s / w
            if free.width <= free.height {           // pack across the top
                var x = free.minX
                for item in row {
                    let width = item.area / s * w
                    tiles.append(Tile(node: item.node,
                        rect: CGRect(x: x, y: free.minY, width: width, height: thickness)))
                    x += width
                }
                free = CGRect(x: free.minX, y: free.minY + thickness,
                              width: free.width, height: free.height - thickness)
            } else {                                  // pack down the left
                var y = free.minY
                for item in row {
                    let height = item.area / s * w
                    tiles.append(Tile(node: item.node,
                        rect: CGRect(x: free.minX, y: y, width: thickness, height: height)))
                    y += height
                }
                free = CGRect(x: free.minX + thickness, y: free.minY,
                              width: free.width - thickness, height: free.height)
            }
            row = []
        }

        var i = 0
        var largest = 0.0, smallest = 0.0          // of `row`
        while i < items.count {
            let item = items[i]
            let w = side()
            if row.isEmpty || worst(sum, largest, smallest, w)
                >= worst(sum + item.area, max(largest, item.area), min(smallest, item.area), w) {
                largest = row.isEmpty ? item.area : max(largest, item.area)
                smallest = row.isEmpty ? item.area : min(smallest, item.area)
                row.append(item)
                sum += item.area
                i += 1
            } else {
                placeRow()
            }
        }
        if !row.isEmpty { placeRow() }
        return tiles
    }
}

private struct MapTile {
    let node: FileNode
    let rect: CGRect
    let hue: Int?
    let nested: Bool        // inside a folder's frame
    var framed = false      // a folder showing its contents

    static let header: CGFloat = 22

    /// Where arrows aim: a framed folder is its header.
    var target: CGRect {
        framed ? CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: Self.header) : rect
    }
}

private typealias SpaceTile = (space: ReservedSpace, rect: CGRect)

private final class MapCache {
    private var key = ""
    private var tiles: [MapTile] = []
    private(set) var spaces: [SpaceTile] = []

    func tiles(_ folder: FileNode, _ model: AppModel, _ size: CGSize) -> (key: String, tiles: [MapTile]) {
        let k = "\(folder.id)|\(model.version)|\(Int(size.width))x\(Int(size.height))"
        if k != key {
            tiles = layout(folder, model, size)
            key = k
        }
        return (key, tiles)
    }

    private func layout(_ folder: FileNode, _ model: AppModel, _ size: CGSize) -> [MapTile] {
        let hues = model.hues(folder)
        // Too small to see is too small to hit or announce.
        func visible(_ r: CGRect) -> Bool { r.width >= 4 && r.height >= 4 }
        var out: [MapTile] = []
        // Reserved parts are strips along the longer side, after the items.
        let parts = model.parts(of: folder)
        let wide = size.width >= size.height
        func strip(_ from: Double, _ to: Double) -> CGRect {
            wide ? CGRect(x: size.width * from, y: 0, width: size.width * (to - from), height: size.height)
                : CGRect(x: 0, y: size.height * from, width: size.width, height: size.height * (to - from))
        }
        spaces = parts.reserved.map { ($0.space, strip($0.from, $0.to).insetBy(dx: 2, dy: 2)) }
            .filter { visible($0.1) }
        for tile in Treemap.layout(model.shown(folder), in: strip(0, parts.found),
                                   sorted: !model.isOrdered(folder)) {
            let rect = tile.rect.insetBy(dx: 2, dy: 2), node = tile.node
            guard visible(rect) else { continue }
            var top = MapTile(node: node, rect: rect, hue: hues[node.id], nested: false)
            var inner: [Tile] = []
            // A folder whose contents are only partly known is not framed: its
            // few known files would seem to fill it.
            if node.isDirectory, !node.isAggregate, rect.width >= 80, rect.height >= 64,
               !model.isLive || node.children.reduce(0, { $0 + $1.size }) == node.size {
                inner = Treemap.layout(model.shown(node), in: CGRect(
                    x: rect.minX + 3, y: rect.minY + MapTile.header,
                    width: rect.width - 6, height: rect.height - MapTile.header - 3),
                                       sorted: !model.isOrdered(node))
            }
            top.framed = !inner.isEmpty
            out.append(top)
            for child in inner {
                let rect = child.rect.insetBy(dx: 1.5, dy: 1.5)
                if visible(rect) {
                    out.append(MapTile(node: child.node, rect: rect, hue: top.hue, nested: true))
                }
            }
        }
        return out
    }
}

struct MapView: View {
    let model: AppModel

    @State private var cache = MapCache()
    @FocusState private var focused: Bool

    private enum Move { case left, right, up, down }

    var body: some View {
        if let folder = model.current {
            GeometryReader { geo in
                chart(cache.tiles(folder, model, geo.size))
            }
            .padding(8)
        }
    }

    private func chart(_ layout: (key: String, tiles: [MapTile])) -> some View {
        let tiles = layout.tiles
        let selected = highlighted(in: tiles)
        return ZStack(alignment: .topLeading) {
            // Heavy layer: never redrawn on hover (Equatable gate below).
            MapCanvas(key: layout.key, tiles: tiles, spaces: cache.spaces, selectedID: selected?.id,
                      markedIDs: Set(model.marked.keys), focused: focused)
                .equatable()
            if let r = tiles.last(where: { $0.node === model.hovered })?.rect {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.white.opacity(0.18))
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .accessibilityRepresentation {
            ForEach(tiles, id: \.node.id) { tile in
                let node = tile.node
                Button(tile.nested ? "\(node.title), in \(node.parent?.name ?? "")" : node.title) {
                    model.selected = node
                }
                .accessibilityValue(node.size.byteString
                                    + (model.isDoomed(node) ? ", marked for deletion" : ""))
                .accessibilityAction(named: node.canOpen ? "Open" : "Preview") {
                    if node.canOpen { model.drill(into: node) } else { model.startPreview(node) }
                }
                .accessibilityAction(named: "Mark for Deletion") { model.toggleMark(node) }
            }
            ForEach(cache.spaces, id: \.space.id) { Text("\($0.space.name), \($0.space.size.byteString)") }
        }
        // Right-click acts on the tile under the cursor (tracked via hover).
        .contextMenu {
            if let target = model.hovered { nodeContextMenu(model, target) }
        }
        // One tap gesture, so selection fires instantly — a separate count:2
        // gesture would force this one to wait out the double-click window.
        .gesture(SpatialTapGesture().onEnded { tap in
            focused = true
            guard let node = hit(tiles, tap.location) else { model.selected = nil; return }
            // Not the second half of a double click that began on the home screen.
            if NSApp.currentEvent?.clickCount == 2, model.selected === node { model.drill(into: node) }
            else { model.selected = node }
        })
        .onContinuousHover { phase in
            let node: FileNode? = if case .active(let p) = phase { hit(tiles, p) } else { nil }
            if model.hovered !== node { model.hovered = node }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.leftArrow) { move(.left, tiles) }
        .onKeyPress(.rightArrow) { move(.right, tiles) }
        .onKeyPress(.upArrow) { move(.up, tiles) }
        .onKeyPress(.downArrow) { move(.down, tiles) }
        .onKeyPress(.return) {
            if let node = highlighted(in: tiles) { model.drill(into: node) }
            return .handled
        }
        .nodeKeys(model) { highlighted(in: tiles) }
        .onAppear { focused = true }
    }

    private func highlighted(in tiles: [MapTile]) -> FileNode? {
        FileNode.standIn(for: model.selected, among: tiles.map(\.node))
    }

    /// The deepest tile wins: children come after their folder.
    private func hit(_ tiles: [MapTile], _ p: CGPoint) -> FileNode? {
        tiles.last { $0.rect.contains(p) }?.node
    }

    /// Move the selection to the nearest tile in `dir`, preferring those level
    /// with it. With nothing selected, picks the largest.
    private func move(_ dir: Move, _ tiles: [MapTile]) -> KeyPress.Result {
        let node = highlighted(in: tiles)
        guard let from = tiles.first(where: { $0.node === node })?.target else {
            model.selected = tiles.first?.node
            return .handled
        }
        // Distance ahead, plus the gap sideways (none while the two overlap:
        // a wide folder header is level with everything under it).
        func score(_ r: CGRect) -> CGFloat {
            let dx = abs(r.midX - from.midX), dy = abs(r.midY - from.midY)
            let gapX = max(0, max(r.minX - from.maxX, from.minX - r.maxX))
            let gapY = max(0, max(r.minY - from.maxY, from.minY - r.maxY))
            switch dir {
            case .left, .right:
                return dx + 0.1 * dy + (r.maxY > from.minY && r.minY < from.maxY ? 0 : 10_000 + gapY)
            case .up, .down:
                return dy + 0.1 * dx + (r.maxX > from.minX && r.minX < from.maxX ? 0 : 10_000 + gapX)
            }
        }
        let next = tiles.filter {
            switch dir {
            case .left: $0.target.midX < from.midX - 1
            case .right: $0.target.midX > from.midX + 1
            case .up: $0.target.midY < from.midY - 1
            case .down: $0.target.midY > from.midY + 1
            }
        }.min { score($0.target) < score($1.target) }
        if let next { model.selected = next.node }
        return .handled
    }
}

/// The base drawing. Equatable so SwiftUI skips redraws unless the layout,
/// selection or marks changed.
private struct MapCanvas: View, Equatable {
    let key: String
    let tiles: [MapTile]
    let spaces: [SpaceTile]
    let selectedID: ObjectIdentifier?
    let markedIDs: Set<ObjectIdentifier>
    let focused: Bool

    static func == (l: MapCanvas, r: MapCanvas) -> Bool {
        l.key == r.key && l.selectedID == r.selectedID && l.markedIDs == r.markedIDs
            && l.focused == r.focused              // selection color follows focus
    }

    var body: some View {
        Canvas { ctx, _ in
            var selection: Path?
            for (space, rect) in spaces {
                var label = ctx
                let path = Path(roundedRect: rect, cornerRadius: min(6, rect.height / 3, rect.width / 3))
                ctx.fill(path, with: .color(Palette.color(space.kind)))
                label.clip(to: path)
                guard rect.width > 54, rect.height > 24 else { continue }
                for (string, size, y) in [(space.name, 11.0, 6.0), (space.size.byteString, 10.0, 21.0)]
                where rect.height > y + 15 {
                    label.draw(Text(string).font(.system(size: size)).foregroundStyle(.secondary),
                               in: CGRect(x: rect.minX + 7, y: rect.minY + y,
                                          width: rect.width - 10, height: 15))
                }
            }
            for tile in tiles {
                let path = draw(tile, in: &ctx)
                if tile.node.id == selectedID { selection = path }
            }
            if let selection {
                ctx.stroke(selection, with: .color(focused ? .accentColor : .secondary),
                           lineWidth: 3)
            }
        }
    }

    private func draw(_ tile: MapTile, in ctx: inout GraphicsContext) -> Path {
        let rect = tile.rect, node = tile.node
        let path = Path(roundedRect: rect, cornerRadius: min(6, rect.height / 3, rect.width / 3))
        let marked = markedIDs.contains(node.id)
        let doomed = marked || node.isWithin(markedIDs)
        // Folder frames and leftovers are pale, what's inside them stronger.
        let strong = tile.nested || (!tile.framed && !node.isDirectory)
        ctx.fill(path, with: .color(Palette.color(tile.hue).opacity(strong ? 0.55 : 0.22)))
        if marked { ctx.stroke(path, with: .color(.red), lineWidth: 2.5) }

        var label = ctx
        label.clip(to: path)
        func text(_ string: String, _ size: CGFloat, _ weight: Font.Weight,
                  _ style: HierarchicalShapeStyle, strike: Bool = false) -> GraphicsContext.ResolvedText {
            label.resolve(Text(string).font(.system(size: size, weight: weight))
                .strikethrough(strike)
                .foregroundStyle(style))
        }
        // Drawing into a one-line box truncates with an ellipsis.
        func line(_ string: GraphicsContext.ResolvedText, x: CGFloat, y: CGFloat, width: CGFloat) {
            if width > 12 { label.draw(string, in: CGRect(x: x, y: y, width: width, height: 15)) }
        }
        if tile.framed {
            let size = text(node.size.byteString, 11, .regular, .secondary)
            var end = rect.maxX - 8
            if rect.width > 130 {
                label.draw(size, at: CGPoint(x: end, y: rect.minY + 11), anchor: .trailing)
                end -= size.measure(in: rect.size).width + 8
            }
            var x = rect.minX + 8
            if marked {
                var trash = label.resolve(Image(systemName: "trash"))
                trash.shading = .color(.red)
                label.draw(trash, at: CGPoint(x: x, y: rect.minY + 11), anchor: .leading)
                x += 18
            }
            line(text(node.name, 12, .semibold, .primary, strike: doomed),
                 x: x, y: rect.minY + 4, width: end - x)
        } else if rect.width > 54, rect.height > 24 {
            line(text(node.isAggregate ? "Other" : node.name, 11, .semibold, .primary, strike: doomed),
                 x: rect.minX + 7, y: rect.minY + 6, width: rect.width - 10)
            if rect.height > 40 {
                line(text(node.size.byteString, 10, .regular, .secondary),
                     x: rect.minX + 7, y: rect.minY + 21, width: rect.width - 10)
            }
        }
        return path
    }
}
