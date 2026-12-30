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

    /// The rings stay inside their canvas, with room for strokes.
    static func radius(in size: CGSize) -> CGFloat { max(0, min(size.width, size.height) / 2 - 6) }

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

/// The three lines in the hole.
private struct CentreInfo: View {
    let headline, name: String
    let detail: String?
    var secondary = AnyShapeStyle(.secondary)
    let diameter: CGFloat

    var body: some View {
        VStack(spacing: 2) {
            Text(headline).font(.title.weight(.bold)).monospacedDigit()
            Text(name).foregroundStyle(secondary)
                .lineLimit(2).multilineTextAlignment(.center)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(secondary)
            }
        }
        .minimumScaleFactor(0.5)
        .frame(width: diameter * 0.8)
    }
}

// MARK: - Home

/// A disk before its scan, the whole ring a button. Placed and sized like the
/// scan's chart, so that starting one moves nothing.
struct DiskRing: View {
    let disk: DiskVolume
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let space = DiskSpace(capacity: disk.total, used: disk.used)
        let name = "Scan \(disk.name)"
        GeometryReader { geo in
            let radius = Sunburst.radius(in: geo.size)
            Button(action: action) {
                ZStack {
                    SunburstCanvas(key: "\(disk.url)|\(space.capacity)|\(space.used)", slices: [],
                                   reserved: space.unscanned.reserved, markedIDs: [])
                        .equatable()
                    DiskCentre(disk: disk, diameter: radius * Sunburst.radii[0] * 2,
                               hovering: hovering)
                }
                .contentShape(Circle())
            }
            .buttonStyle(RingStyle())
            // By distance: a hover area is the square.
            .onContinuousHover { phase in
                if case .active(let p) = phase {
                    hovering = hypot(p.x - geo.size.width / 2, p.y - geo.size.height / 2) < radius
                } else { hovering = false }
            }
            .help(name)
            .accessibilityLabel(name)
            .accessibilityValue("\(space.used.byteString) used, \(space.free.byteString) free, "
                                + "\(space.capacity.byteString) total")
        }
        .padding(20)
    }
}

private struct DiskCentre: View {
    @Environment(\.ringPressed) private var pressed
    let disk: DiskVolume
    let diameter: CGFloat
    let hovering: Bool

    var body: some View {
        ZStack {
            Circle().fill(Color.accentColor)
                .brightness(pressed ? -0.12 : hovering ? 0.08 : 0)
                .frame(width: diameter * 0.92, height: diameter * 0.92)
            CentreInfo(headline: "Scan", name: disk.name,
                       detail: "\(disk.used.byteString) of \(disk.total.byteString)",
                       secondary: AnyShapeStyle(.white.opacity(0.85)), diameter: diameter)
                .foregroundStyle(.white)
        }
    }
}

/// No chrome, and the press is the centre's to show.
private struct RingStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.ringPressed, configuration.isPressed)
    }
}

extension EnvironmentValues {
    @Entry fileprivate var ringPressed = false
}

// MARK: - Chart

private struct SunburstChart: View {
    let model: AppModel
    let folder: FileNode
    let focusList: () -> Void

    @State private var cache = SliceCache()
    @State private var clearing: Task<Void, Never>?
    @State private var overCentre = false

    var body: some View {
        let (key, slices) = cache.slices(folder, model)
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = Sunburst.radius(in: geo.size)
            let hovered = slices.first { $0.node === model.hovered }

            ZStack {
                ZStack {
                    SunburstCanvas(key: key, slices: slices,
                                   reserved: model.parts(of: folder).reserved,
                                   markedIDs: Set(model.marked.keys))
                        .equatable()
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
                    if !NSApp.isRepeatClick, let slice = hit(slices, tap.location, center, radius) {
                        click(slice)
                    }
                })
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hover(hit(slices, p, center, radius)?.node) }
                    else { hover(nil) }
                }
                .contextMenu {
                    if let target = model.hovered { nodeContextMenu(model, target) }
                }
                .accessibilityElement()
                .accessibilityLabel(summary)
                centre(diameter: radius * Sunburst.radii[0] * 2)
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
    @ViewBuilder private func centre(diameter: CGFloat) -> some View {
        let info = CentreInfo(
            headline: model.sizeText(folder), name: folder.title,
            detail: folder === model.root ? model.disk.map { "of \($0.capacity.byteString)" } : nil,
            diameter: diameter)

        if let parent = model.breadcrumbs.dropLast().last {
            let up = "Up to \(parent.name)"
            Button {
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
        } else {
            // Already in the chart's summary.
            info.allowsHitTesting(false).accessibilityHidden(true)
        }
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
    private func click(_ slice: Slice) {
        if slice.node.canOpen { model.drill(into: slice.node) }
        else if slice.ring == 0 { model.selected = slice.node }
        else { model.showInEnclosingFolder(slice.node) }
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
        var turn = atan2(p.x - center.x, center.y - p.y) / (2 * .pi)
        if turn < 0 { turn += 1 }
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
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = Sunburst.radius(in: size)
            let background = GraphicsContext.Shading.color(Color(nsColor: .windowBackgroundColor))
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
            }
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
