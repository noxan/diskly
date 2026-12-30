//
//  SunburstZoom.swift
//  Diskly
//
//  The animation from one folder's sunburst to another's. Holds plain values,
//  never a node: the tree may change under a running zoom.
//

import SwiftUI

enum ArcKey: Hashable {
    case node(ObjectIdentifier), space(ReservedSpace.Kind)
}

/// A place in a folder's chart. `ring` may be outside the three drawn.
struct Slot: Equatable {
    var ring: Int
    var start, end: Double          // turns
}

/// How a segment is drawn.
struct Look: Equatable {
    var start, end: Double
    var inner, outer: CGFloat       // shares of the radius
    var line: CGFloat
    var color: Color.Resolved       // with the ring's opacity
    var alpha = 1.0

    static func opacity(_ ring: Int) -> Float { [1, 0.55, 0.3][min(max(ring, 0), 2)] }

    init(_ slot: Slot, color: Color.Resolved) {
        func boundary(_ b: Int) -> CGFloat {
            b < 0 ? 0 : b < Sunburst.radii.count ? Sunburst.radii[b] : 1
        }
        (start, end) = (slot.start, slot.end)
        (inner, outer) = (boundary(slot.ring), boundary(slot.ring + 1))
        line = slot.ring == 0 ? 1.5 : 2
        self.color = color
    }

    static func mix(_ a: Look, _ b: Look, _ t: Double) -> Look {
        if t <= 0 { return a }
        if t >= 1 { return b }
        func mix<T: BinaryFloatingPoint>(_ x: T, _ y: T) -> T { x + (y - x) * T(t) }
        var look = a
        look.start = mix(a.start, b.start)
        look.end = mix(a.end, b.end)
        look.inner = mix(a.inner, b.inner)
        look.outer = mix(a.outer, b.outer)
        look.line = mix(a.line, b.line)
        look.color.red = mix(a.color.red, b.color.red)
        look.color.green = mix(a.color.green, b.color.green)
        look.color.blue = mix(a.color.blue, b.color.blue)
        look.color.opacity = mix(a.color.opacity, b.color.opacity)
        look.alpha = mix(a.alpha, b.alpha)
        return look
    }
}

/// One segment of a chart.
struct Arc {
    let key: ArcKey
    let slot: Slot
    let look: Look
}

/// Where the inner folder lies in the outer one's chart.
struct Lens {
    let start, span: Double
    let levels: Int                 // its ring + 1

    func outward(_ s: Slot) -> Slot {
        Slot(ring: s.ring + levels, start: start + s.start * span, end: start + s.end * span)
    }

    func inward(_ s: Slot) -> Slot {
        func turn(_ p: Double) -> Double { min(max((p - start) / span, 0), 1) }
        return Slot(ring: s.ring - levels, start: turn(s.start), end: turn(s.end))
    }

    /// `slot` of the outer chart lies inside the inner folder.
    func contains(_ slot: Slot) -> Bool {
        slot.ring >= levels && slot.start >= start - 1e-9 && slot.end <= start + span + 1e-9
    }
}

final class Zoom {
    struct Move {
        let key: ArcKey
        let from, to: Look
        let slot: Slot              // in the new folder's chart
    }

    let moves: [Move]
    private let duration: Double
    private var elapsed = 0.0
    private var last: Date?

    /// `inner` is the deeper of the two folders. No lens: cross-fade.
    init(from current: [Arc], to new: [Arc], lens: Lens?, goingIn: Bool, inner: ArcKey, duration: Double) {
        self.duration = duration
        let segment = (goingIn ? current : new).first { $0.key == inner }?.look.color

        /// The unseen other end of a segment that only one chart has: its place
        /// there, in the colour of the inner folder if it belongs to it.
        /// `inward`: the arc is of the outer chart.
        func away(_ arc: Arc, inward: Bool) -> (slot: Slot, look: Look) {
            var slot = arc.slot, look = arc.look
            if let lens {
                slot = inward ? lens.inward(slot) : lens.outward(slot)
                var color = arc.look.color
                if let segment, !inward || lens.contains(arc.slot) {
                    color = segment
                    color.opacity = Look.opacity(slot.ring)
                }
                look = Look(slot, color: color)
            }
            look.alpha = 0
            return (slot, look)
        }

        var unpaired = Set(new.map(\.key)), paired: [ArcKey: Look] = [:]
        var leaving: [Move] = []
        for arc in current {
            if lens != nil, unpaired.remove(arc.key) != nil {
                paired[arc.key] = arc.look
            } else {
                let end = away(arc, inward: goingIn)
                leaving.append(Move(key: arc.key, from: arc.look, to: end.look, slot: end.slot))
            }
        }
        // The new chart's order last and on top: the final frame is the resting one.
        moves = leaving + new.map { arc in
            Move(key: arc.key, from: paired[arc.key] ?? away(arc, inward: !goingIn).look,
                 to: arc.look, slot: arc.slot)
        }
    }

    func arcs(at t: Double) -> [Arc] {
        let t = min(max(t, 0), 1), eased = t * t * (3 - 2 * t)
        return moves.map { Arc(key: $0.key, slot: $0.slot, look: .mix($0.from, $0.to, eased)) }
    }

    var progress: Double { min(elapsed / duration, 1) }

    /// Progress at `date`. A slow frame (a huge list reloading) counts as a
    /// short one, so that it can't swallow the animation.
    func advance(to date: Date) -> Double {
        if let last { elapsed += min(max(date.timeIntervalSince(last), 0), 1.0 / 30) }
        last = date
        return progress
    }
}
