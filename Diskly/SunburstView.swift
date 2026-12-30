//
//  SunburstView.swift
//  Diskly
//
//  Three rings of the current folder, with a list that is the keyboard and
//  VoiceOver path.
//

import SwiftUI
import AppKit   // NSApp: click count

struct SunburstView: View {
    let model: AppModel
    @FocusState private var listFocused: Bool

    var body: some View {
        if let folder = model.current {
            HStack(spacing: 0) {
                SunburstChart(model: model, folder: folder) { listFocused = true }
                    .padding(20)
                Legend(model: model, folder: folder, focused: $listFocused)
                    .overlay { HoverPanel(model: model, folder: folder) }
                    .frame(width: 320)
            }
            .onDisappear { model.hovered = nil }
        }
    }
}

// MARK: - Geometry

struct Slice {
    let node: FileNode
    let ring: Int               // 0 = innermost
    let start, end: Double      // turns, clockwise from the top
    let hue: Int?
}

enum Sunburst {
    /// Outer radius of the hole and of each ring, as a share of the radius.
    static let radii: [CGFloat] = [0.34, 0.61, 0.85, 1]
    static let smallest = 0.5 / 360

    /// The rings stay inside their canvas, with room for strokes.
    static func radius(in size: CGSize) -> CGFloat { max(0, min(size.width, size.height) / 2 - 6) }

    static func slices(of folder: FileNode, _ model: AppModel, found: Double) -> [Slice] {
        var out: [Slice] = []
        let hues = model.hues(folder)
        func add(_ node: FileNode, _ ring: Int, _ start: Double, _ span: Double, _ hue: Int?) {
            eachSpan(of: node, start, span, model) { child, at, share in
                guard share >= smallest else { return }
                let hue = ring == 0 ? hues[child.id] : hue
                out.append(Slice(node: child, ring: ring, start: at, end: at + share, hue: hue))
                if ring < 2, child.isDirectory { add(child, ring + 1, at, share, hue) }
            }
        }
        add(folder, 0, 0, found, nil)
        return out
    }

    /// The children of `node`, each with its part of `span` turns from `start`.
    private static func eachSpan(of node: FileNode, _ start: Double, _ span: Double, _ model: AppModel,
                                 _ body: (FileNode, Double, Double) -> Void) {
        let children = model.shown(node)
        // A folder still being scanned holds bytes not yet in any child.
        let total = Double(max(node.size, children.reduce(Int64(0)) { $0 + $1.size }))
        guard total > 0 else { return }
        var at = start
        for child in children {
            let share = Double(child.size) / total * span
            body(child, at, share)
            at += share
        }
    }

    /// Where `node`, any number of levels below `folder`, lies in its chart,
    /// however thin. Nil if it isn't below or takes no room.
    static func slot(of node: FileNode, in folder: FileNode, _ model: AppModel) -> Slot? {
        var at = folder, ring = -1, start = 0.0, span = model.parts(of: folder).found
        while at !== node {
            let shown = model.shown(at)
            guard let next = shown.first(where: { $0 === node })
                    ?? FileNode.standIn(for: node, among: shown) else { return nil }
            var found: (start: Double, span: Double)?
            eachSpan(of: at, start, span, model) { child, from, share in
                if child === next { found = (from, share) }
            }
            guard let found else { return nil }
            (start, span) = found
            at = next
            ring += 1
        }
        return span > 0 ? Slot(ring: ring, start: start, end: start + span) : nil
    }

    /// The segments of a chart at rest, in drawing order.
    static func arcs(_ slices: [Slice], _ reserved: [(space: ReservedSpace, from: Double, to: Double)],
                     marked: Set<ObjectIdentifier>, _ environment: EnvironmentValues) -> [Arc] {
        func arc(_ key: ArcKey, _ slot: Slot, _ color: Color) -> Arc {
            Arc(key: key, slot: slot, look: Look(slot, color: color.resolve(in: environment)))
        }
        return reserved.map {
            arc(.space($0.space.kind), Slot(ring: 0, start: $0.from, end: $0.to),
                Palette.color($0.space.kind))
        } + slices.map {
            let color = $0.node.isWithin(marked) ? Color.red : Palette.color($0.hue)
            return arc(.node($0.node.id), Slot(ring: $0.ring, start: $0.start, end: $0.end),
                       color.opacity(Double(Look.opacity($0.ring))))
        }
    }

    /// From what is on screen (`current`) to the chart of `new`. With
    /// `reduceMotion` or unrelated folders it only cross-fades.
    static func zoom(from current: [Arc], of old: FileNode, to arcs: [Arc], of new: FileNode,
                     _ model: AppModel, reduceMotion: Bool) -> Zoom {
        var lens: Lens?, goingIn = true
        if !reduceMotion {
            var slot = slot(of: new, in: old, model)
            if slot == nil {
                slot = self.slot(of: old, in: new, model)
                goingIn = false
            }
            lens = slot.map { Lens(start: $0.start, span: $0.end - $0.start, levels: $0.ring + 1) }
        }
        return Zoom(from: current, to: arcs, lens: lens, goingIn: goingIn,
                    inner: .node((goingIn ? new : old).id), duration: reduceMotion ? 0.15 : 0.3)
    }

    static func draw(_ arcs: [Arc], in context: GraphicsContext, size: CGSize) {
        var ctx = context
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = radius(in: size)
        let background = GraphicsContext.Shading.color(Color(nsColor: .windowBackgroundColor))
        for look in arcs.map(\.look)
        where look.alpha > 0 && look.outer > look.inner && look.end > look.start {
            let path = path(inner: look.inner, outer: look.outer, from: look.start, to: look.end,
                            center: center, radius: radius)
            ctx.opacity = look.alpha
            ctx.fill(path, with: .color(Color(look.color)))
            ctx.stroke(path, with: background, lineWidth: look.line)
        }
    }

    static func path(_ slice: Slice, center: CGPoint, radius: CGFloat) -> Path {
        path(inner: radii[slice.ring], outer: radii[slice.ring + 1], from: slice.start, to: slice.end,
             center: center, radius: radius)
    }

    /// `inner` and `outer` are shares of the radius, `from` and `to` turns.
    static func path(inner: CGFloat, outer: CGFloat, from start: Double, to end: Double,
                     center: CGPoint, radius: CGFloat) -> Path {
        let inner = radius * inner, outer = radius * outer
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
    private var folder: FileNode?
    private var version = 0
    var zoom: Zoom?

    func slices(_ folder: FileNode, _ model: AppModel, reduceMotion: Bool,
                _ environment: EnvironmentValues) -> (key: String, slices: [Slice]) {
        let k = "\(folder.id)|\(model.version)"
        if k != key {
            let new = Sunburst.slices(of: folder, model, found: model.parts(of: folder).found)
            // After a change to the tree the old nodes may be gone: don't touch them.
            if version != model.version || model.isScanning {
                zoom = nil
            } else if let old = self.folder, old !== folder {
                let marked = Set(model.marked.keys)
                func arcs(_ slices: [Slice], _ folder: FileNode) -> [Arc] {
                    Sunburst.arcs(slices, model.parts(of: folder).reserved, marked: marked, environment)
                }
                let current = zoom.map { $0.arcs(at: $0.progress).filter { $0.look.alpha > 0 } }
                zoom = Sunburst.zoom(from: current ?? arcs(slices, old), of: old,
                                     to: arcs(new, folder), of: folder,
                                     model, reduceMotion: reduceMotion)
            }
            slices = new
            key = k
            self.folder = folder
            version = model.version
        }
        return (key, slices)
    }
}

// MARK: - Chart

private struct SunburstChart: View {
    let model: AppModel
    let folder: FileNode
    let focusList: () -> Void

    @State private var cache = SliceCache()
    @State private var clearing: Task<Void, Never>?
    @State private var overCentre = false
    @State private var zoomsEnded = 0      // only to redraw when one ends
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let (key, slices) = cache.slices(folder, model, reduceMotion: reduceMotion, environment)
        let zoom = cache.zoom
        let _ = zoomsEnded
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = Sunburst.radius(in: geo.size)
            let hovered = zoom == nil ? slices.first { $0.node === model.hovered } : nil

            ZStack {
                ZStack {
                    if let zoom {
                        TimelineView(.animation) { timeline in
                            let t = zoom.advance(to: timeline.date)
                            let arcs = zoom.arcs(at: t)
                            Canvas { ctx, size in Sunburst.draw(arcs, in: ctx, size: size) }
                                .onChange(of: t >= 1) { _, done in
                                    guard done, cache.zoom === zoom else { return }
                                    cache.zoom = nil
                                    zoomsEnded += 1
                                }
                        }
                        .id(ObjectIdentifier(zoom))
                    } else {
                        SunburstCanvas(key: key, slices: slices,
                                       reserved: model.parts(of: folder).reserved,
                                       markedIDs: Set(model.marked.keys))
                            .equatable()
                    }
                    // Hover is one overlaid shape; the canvas does not redraw.
                    if let hovered {
                        Sunburst.path(hovered, center: center, radius: radius)
                            .fill(.white.opacity(0.22))
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Circle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    focusList()
                    // The second click of a double must not open a second level.
                    if !NSApp.isRepeatClick,
                       let slice = target(slices, tap.location, center, radius) {
                        click(slice, in: slices)
                    }
                })
                .onContinuousHover { phase in
                    // Nothing holds still under the pointer during a zoom.
                    if case .active(let p) = phase, cache.zoom == nil { hover(hit(slices, p, center, radius)?.node) }
                    else { hover(nil) }
                }
                .contextMenu {
                    if let target = model.hovered { nodeContextMenu(model, target) }
                }
                .accessibilityElement()
                .accessibilityLabel(summary)
                centre(diameter: radius * Sunburst.radii[0] * 2)
                    .animation(model.isScanning ? nil : .easeInOut(duration: reduceMotion ? 0.15 : 0.3),
                               value: folder.id)
            }
            // By distance, not on the button: a hover area there is its square,
            // which would take the ring's hover at the corners.
            .onContinuousHover { phase in
                if case .active(let p) = phase {
                    overCentre = !model.path.isEmpty
                        && hypot(p.x - center.x, p.y - center.y) < radius * Sunburst.radii[0]
                } else { overCentre = false }
            }
        }
        .onChange(of: folder.id) { overCentre = false }
    }

    /// The current folder. Below the top level it is also the way up.
    private func centre(diameter: CGFloat) -> some View {
        let text = VStack(spacing: 2) {
            Text(model.sizeText(folder)).font(.title.weight(.bold)).monospacedDigit()
            Text(folder.title).foregroundStyle(.secondary)
                .lineLimit(2).multilineTextAlignment(.center)
            if folder === model.root, let disk = model.disk {
                Text("of \(disk.capacity.byteString)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .minimumScaleFactor(0.5)
        .frame(width: diameter * 0.8)
        let info = ZStack {
            text.id(folder.id)
                .transition(.modifier(active: TextSwap(shown: 0), identity: TextSwap(shown: 1)))
        }
        let parent = model.breadcrumbs.dropLast().last
        let up = "Up to \(parent?.name ?? "")"
        // One button on every level, so that it takes clicks during a zoom.
        return Button {
            overCentre = false
            model.goUp()
            model.selected = nil
            focusList()
        } label: {
            // Over the text, taking no room: name and size never move.
            info.overlay(alignment: .top) {
                // Opacity, not `if`: that would drop the alignment guide.
                Image(systemName: "arrow.up").font(.title.weight(.bold))
                    .alignmentGuide(.top) { $0[.bottom] + 2 }
                    .opacity(overCentre ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(up)
        .accessibilityLabel(up)
        // At the top there is no way up, and the chart's summary has the text.
        .focusable(parent != nil, interactions: .activate)
        .allowsHitTesting(parent != nil)
        .accessibilityHidden(parent == nil)
    }

    /// Leaving a segment counts a moment later, so that the side panel doesn't
    /// flicker over gaps and slivers.
    private func hover(_ node: FileNode?) {
        if let node {
            clearing?.cancel()
            clearing = nil
            if model.hovered !== node { model.hovered = node }
        } else if model.hovered != nil, clearing == nil {
            clearing = Task {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                model.hovered = nil
                clearing = nil
            }
        }
    }

    /// A folder opens. A file in the inner ring is selected in the list; a
    /// deeper one is shown in its own folder.
    private func click(_ slice: Slice, in slices: [Slice]) {
        if slice.node.canOpen { model.drill(into: slice.node) }
        // By the current chart: `slice` may come from a folder above.
        else if slices.contains(where: { $0.node === slice.node && $0.ring == 0 }) {
            model.selected = slice.node
        } else { model.showInEnclosingFolder(slice.node) }
    }

    /// What a click at `p` means. During a zoom that is the segment seen there.
    private func target(_ slices: [Slice], _ p: CGPoint, _ center: CGPoint,
                        _ radius: CGFloat) -> Slice? {
        if let zoom = cache.zoom {
            let r = distance(p, center) / radius, turn = turn(p, center)
            let seen = zoom.arcs(at: zoom.progress).last {
                let l = $0.look
                return l.alpha > 0 && r >= l.inner && r < l.outer && turn >= l.start && turn < l.end
            }
            if case .node(let id) = seen?.key {
                if let slice = slices.first(where: { $0.node.id == id }) { return slice }
                for above in model.breadcrumbs.reversed() {
                    let found = model.parts(of: above).found
                    if let slice = Sunburst.slices(of: above, model, found: found)
                        .first(where: { $0.node.id == id }) { return slice }
                }
            }
        }
        return hit(slices, p, center, radius)
    }

    private func turn(_ p: CGPoint, _ center: CGPoint) -> Double {
        let turn = atan2(p.x - center.x, center.y - p.y) / (2 * .pi)
        return turn < 0 ? turn + 1 : turn
    }

    private var summary: String {
        let largest = folder.sortedChildren.prefix(3)
            .map { "\($0.name), \($0.size.byteString)" }.joined(separator: "; ")
        return "Sunburst chart of \(folder.name), \(model.sizeText(folder)). "
            + "Largest: \(largest). The list beside it has every item."
            + model.reserved(for: folder).map { " \($0.name): \($0.size.byteString)." }.joined()
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private func hit(_ slices: [Slice], _ p: CGPoint, _ center: CGPoint,
                     _ radius: CGFloat) -> Slice? {
        let r = distance(p, center) / radius
        guard let ring = (0..<3).first(where: {
            r >= Sunburst.radii[$0] && r < Sunburst.radii[$0 + 1]
        }) else { return nil }
        let turn = turn(p, center)
        return slices.first { $0.ring == ring && turn >= $0.start && turn < $0.end }
    }
}

extension NSApplication {
    /// The second or a later click of a double. Only mouse events count clicks.
    var isRepeatClick: Bool {
        guard let event = currentEvent,
              event.type == .leftMouseDown || event.type == .leftMouseUp else { return false }
        return event.clickCount > 1
    }
}

/// The old text is gone before the new one comes: both at once are unreadable.
private struct TextSwap: ViewModifier, Animatable {
    var shown: Double
    var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    func body(content: Content) -> some View { content.opacity(max(0, shown * 2 - 1)) }
}

/// The rings. Equatable so hovering never redraws them.
private struct SunburstCanvas: View, Equatable {
    let key: String
    let slices: [Slice]
    let reserved: [(space: ReservedSpace, from: Double, to: Double)]     // inner ring
    let markedIDs: Set<ObjectIdentifier>

    static func == (l: SunburstCanvas, r: SunburstCanvas) -> Bool {
        l.key == r.key && l.markedIDs == r.markedIDs
    }

    var body: some View {
        Canvas { ctx, size in
            Sunburst.draw(Sunburst.arcs(slices, reserved, marked: markedIDs, ctx.environment),
                          in: ctx, size: size)
        }
    }
}

// MARK: - Legend

private struct Legend: View {
    let model: AppModel
    let folder: FileNode
    let focused: FocusState<Bool>.Binding

    var body: some View {
        let _ = model.version
        let rows = model.listed(folder)
        let hues = model.hues(folder)
        let highlighted = FileNode.standIn(for: model.selected, among: rows)
        let reserved = model.reserved(for: folder)
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List(selection: Binding(
                    get: { highlighted?.id },
                    set: { id in model.selected = rows.first { $0.id == id } }
                )) {
                    ForEach(rows) { node in
                        Button { click(node) } label: {
                            NodeRow(node: node, marked: model.isDoomed(node)) {
                                if node.isSharedOnly {
                                    Circle().strokeBorder(.secondary, lineWidth: 1.5).frame(width: 9, height: 9)
                                } else {
                                    LegendDot(color: Palette.color(hues[node.id]))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowSeparator(.hidden)
                    }
                }
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: FileNode.ID.self) { ids in
                    if let node = rows.first(where: { ids.contains($0.id) }) {
                        nodeContextMenu(model, node)
                    }
                }
                .focused(focused)
                // The last input wins: keys act on the hovered item until an arrow.
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { _ in
                    model.hovered = nil
                    return .ignored
                }
                .onKeyPress(.return) {
                    if let highlighted { model.drill(into: highlighted) }
                    return .handled
                }
                .onKeyPress(.leftArrow) { model.goUp(); return .handled }
                .onKeyPress(.rightArrow) {
                    if let highlighted { model.drill(into: highlighted) }
                    return .handled
                }
                .nodeKeys(model) { model.hovered ?? highlighted }
                .accessibilityLabel("Contents of \(folder.name)\(model.isOrdered(folder) ? "" : ", largest first")")
                .onAppear { focused.wrappedValue = true }
                .onChange(of: folder.id) { focused.wrappedValue = true }
                // A file picked in the chart may be far down.
                .onChange(of: highlighted?.id) { _, id in if let id { proxy.scrollTo(id) } }
            }
            if !reserved.isEmpty {
                Divider()
                ReservedRows(spaces: reserved).padding(.horizontal, 18).padding(.vertical, 10)
            }
        }
    }

    private func click(_ node: FileNode) {
        focused.wrappedValue = true
        if NSApp.isRepeatClick { return }
        if node.canOpen { model.drill(into: node) } else { model.selected = node }
    }
}

// MARK: - Hover

/// What is under the pointer, laid over the list, which stays as it is.
private struct HoverPanel: View {
    let model: AppModel
    let folder: FileNode

    private static let rowHeight: CGFloat = 24

    var body: some View {
        let _ = model.version       // sizes grow during a scan
        if let node = model.hovered {
            // The hue the chart paints its contents in.
            let top = FileNode.standIn(for: node, among: model.shown(folder))
            let color = Palette.color(top.flatMap { model.hues(folder)[$0.id] })
            VStack(alignment: .leading, spacing: 2) {
                Text(node.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(model.sizeText(node)).font(.title2.weight(.bold)).monospacedDigit()
                if node.isDirectory {
                    GeometryReader { geo in
                        rows(model.shown(node), fit: Int(geo.size.height / Self.rowHeight), color: color)
                    }
                    .padding(.top, 8)
                } else {
                    Text("in \(node.parent?.name ?? "")").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Only as many rows as fit: a folder can hold 100k items.
    private func rows(_ items: [FileNode], fit: Int, color: Color) -> some View {
        let room = max(1, min(40, fit))
        let count = items.count <= room ? items.count : room - 1
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(items.prefix(count)) { item in
                NodeRow(node: item, marked: model.isDoomed(item)) { LegendDot(color: color) }
                    .frame(height: Self.rowHeight)
            }
            if count < items.count {
                Text("and \((items.count - count).formatted()) more").foregroundStyle(.secondary)
                    .frame(height: Self.rowHeight)
            }
        }
    }
}
