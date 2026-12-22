/// The solver under the collision engine.
///
/// Every pair of windows gets one relation: "a is left of b", "a is above b",
/// and so on. Given the relations, each axis is a small set of ordering
/// constraints (`a.maxX + gap <= b.minX`), which can be solved exactly: work
/// out how far each edge can go if everything in its way shrinks to its
/// minimum, then place windows one at a time as close as possible to where
/// they want to be. Whatever comes out satisfies every constraint at once, so
/// windows can't be cleared off one neighbour and left on top of another.
///
/// Choosing the relations is a local search: start from how the windows
/// already sit, then flip pairs while that disturbs the windows less.

/// How two windows are kept apart. `a` is the lower index of the pair.
enum Relation: UInt8, CaseIterable, Sendable {
    case leftOf, rightOf, above, below
    /// Not kept apart. The last resort when the screen can't hold everything.
    case free

    static let separating: [Relation] = [.leftOf, .rightOf, .above, .below]

    var flipped: Relation {
        switch self {
        case .leftOf: .rightOf
        case .rightOf: .leftOf
        case .above: .below
        case .below: .above
        case .free: .free
        }
    }

    /// Distance between `a` and `b` in this relation; negative when they overlap that way.
    func separation(_ a: Rect, _ b: Rect) -> Double {
        switch self {
        case .leftOf: b.minX - a.maxX
        case .rightOf: a.minX - b.maxX
        case .above: b.minY - a.maxY
        case .below: a.minY - b.maxY
        case .free: 0
        }
    }

    /// The relation that keeps `a` and `b` furthest apart (or, when they
    /// overlap, the one that needs the least movement).
    static func natural(_ a: Rect, _ b: Rect) -> (relation: Relation, separation: Double) {
        var best = (relation: Relation.leftOf, separation: Relation.leftOf.separation(a, b))
        for r in separating.dropFirst() {
            let s = r.separation(a, b)
            if s > best.separation { best = (r, s) }
        }
        return best
    }
}

/// One window as the solver sees it. Index 0 is always the active window.
struct Body {
    /// Where it is now. Moving away from this costs.
    var current: Rect
    /// Where it should go if nothing is in the way.
    var want: Rect
    var minSize: Size
    /// It must stay inside this.
    var bounds: Rect
    /// Can't be moved or resized.
    var isFixed = false
    /// Shift it whole before shrinking it.
    var keepsSize = false
    /// It may grow back to this once everyone else is placed.
    var growTo: Rect?
}

/// What keeps one pair apart: the relation it already has and the gap each
/// relation must leave.
struct PairRule {
    var natural: Relation
    /// Gap for `natural`. Pairs already closer than the setting stay as they are.
    var naturalGap: Double
    /// The pair overlapped before the drag; leave it until the drop.
    var mayOverlap: Bool
    /// Price of giving up on this pair.
    var freeCost: Double
}

struct Separator {
    let bodies: [Body]
    let gap: Double
    /// Indexed by `pair(i, j)`.
    let rules: [PairRule]

    struct Outcome {
        var relations: [Relation]
        var frames: [Rect]
        var cost: Double
    }

    /// Costs from here up mean at least one pair was given up on.
    static let givenUp = 50.0
    static let infeasible = 100_000.0

    var count: Int { bodies.count }

    func pair(_ i: Int, _ j: Int) -> Int { i * count + j }

    // MARK: Search

    /// Best arrangement found from the natural relations and `seeds`.
    func solve(seeds: [[Relation]] = []) -> Outcome {
        var natural = [Relation](repeating: .free, count: count * count)
        forEachPair { i, j in
            let r = rules[pair(i, j)]
            natural[pair(i, j)] = r.mayOverlap ? .free : r.natural
        }
        var best = improve(evaluate(natural))
        for s in seeds where s.count == natural.count {
            let o = improve(evaluate(s))
            if o.cost < best.cost { best = o }
        }
        // Stuck: start again from scratch by slicing the screen up.
        if best.cost >= Self.givenUp {
            for horizontal in [true, false, nil] as [Bool?] {
                let o = improve(evaluate(sliced(firstHorizontal: horizontal)))
                if o.cost < best.cost { best = o }
                if best.cost < Self.givenUp { break }
            }
        }
        return best
    }

    private func forEachPair(_ body: (Int, Int) -> Void) {
        for i in 0..<count { for j in (i + 1)..<max(count, i + 1) { body(i, j) } }
    }

    /// Flip one pair at a time while it helps.
    private func improve(_ start: Outcome) -> Outcome {
        var best = start
        for _ in 0..<4 {
            guard best.cost > 0.001 else { break }
            var improved = false
            for i in 0..<count {
                for j in (i + 1)..<max(count, i + 1) {
                    let k = pair(i, j)
                    // Pairs where nothing was disturbed can't be the problem.
                    if best.cost < Self.givenUp, i != 0,
                       best.frames[i].isClose(to: bodies[i].current), best.frames[j].isClose(to: bodies[j].current) { continue }
                    let was = best.relations[k]
                    for r in Relation.allCases where r != was {
                        if r == .free, best.cost < Self.givenUp { continue }
                        var trial = best.relations
                        trial[k] = r
                        let o = evaluate(trial)
                        if o.cost < best.cost - 1e-6 { best = o; improved = true }
                    }
                }
            }
            if !improved { break }
        }
        return best
    }

    /// Relations from cutting the windows into halves, halves of halves, and
    /// so on by position. Never contradictory and needs the least room.
    private func sliced(firstHorizontal: Bool?) -> [Relation] {
        var out = [Relation](repeating: .free, count: count * count)
        func split(_ items: [Int], _ horizontal: Bool?) {
            guard items.count > 1 else { return }
            let xs = items.map { bodies[$0].want.midX }, ys = items.map { bodies[$0].want.midY }
            let alongX = horizontal ?? ((xs.max()! - xs.min()!) >= (ys.max()! - ys.min()!))
            let sorted = items.sorted {
                let a = bodies[$0].want, b = bodies[$1].want
                return alongX ? (a.midX, $0) < (b.midX, $1) : (a.midY, $0) < (b.midY, $1)
            }
            let low = Array(sorted.prefix(sorted.count / 2)), high = Array(sorted.dropFirst(sorted.count / 2))
            for a in low { for b in high {
                let r: Relation = alongX ? .leftOf : .above
                if a < b { out[pair(a, b)] = r } else { out[pair(b, a)] = r.flipped }
            } }
            split(low, horizontal.map { !$0 })
            split(high, horizontal.map { !$0 })
        }
        split(Array(0..<count), firstHorizontal)
        return out
    }

    // MARK: Evaluation

    func evaluate(_ relations: [Relation]) -> Outcome {
        var x: [Link] = [], y: [Link] = []
        var cost = 0.0
        forEachPair { i, j in
            let k = pair(i, j)
            let r = relations[k], rule = rules[k]
            let g = r == rule.natural ? rule.naturalGap : gap
            switch r {
            case .leftOf: x.append(Link(low: i, high: j, gap: g))
            case .rightOf: x.append(Link(low: j, high: i, gap: g))
            case .above: y.append(Link(low: i, high: j, gap: g))
            case .below: y.append(Link(low: j, high: i, gap: g))
            case .free: if !rule.mayOverlap { cost += rule.freeCost }
            }
        }
        let xs = place(bodies.map { Span(body: $0, horizontal: true) }, links: x)
        let ys = place(bodies.map { Span(body: $0, horizontal: false) }, links: y)
        cost += xs.violation + ys.violation

        var frames: [Rect] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            let h = xs.placed[i], v = ys.placed[i]
            frames.append(Rect(x: h.0, y: v.0, width: h.1 - h.0, height: v.1 - v.0))
        }
        for i in 0..<count { cost += disturbance(bodies[i], frames[i]) * (i == 0 ? 3 : 1) }
        return Outcome(relations: relations, frames: frames, cost: cost)
    }

    /// How much a window was shrunk and moved, roughly 0 (untouched) to 1.6.
    private func disturbance(_ b: Body, _ f: Rect) -> Double {
        let c = b.current
        guard c.area > 0 else { return 0 }
        let kept = min(f.width, c.width) * min(f.height, c.height) / c.area
        func shift(_ a: Double, _ b: Double) -> Double { a * b <= 0 ? 0 : min(abs(a), abs(b)) }
        let moved = shift(f.minX - c.minX, f.maxX - c.maxX) / max(1, b.bounds.width)
            + shift(f.minY - c.minY, f.maxY - c.maxY) / max(1, b.bounds.height)
        return max(0, 1 - kept) + 0.6 * moved
    }

    // MARK: One axis

    /// `low` ends at least `gap` before `high` begins.
    struct Link { var low: Int, high: Int, gap: Double }

    struct Span {
        var want: (Double, Double)
        var minLength: Double
        var bounds: (Double, Double)
        var isFixed: Bool
        var keepsSize: Bool
        var grow: (Double, Double)?

        init(body b: Body, horizontal h: Bool) {
            want = h ? (b.want.minX, b.want.maxX) : (b.want.minY, b.want.maxY)
            minLength = h ? b.minSize.width : b.minSize.height
            bounds = h ? (b.bounds.minX, b.bounds.maxX) : (b.bounds.minY, b.bounds.maxY)
            isFixed = b.isFixed
            keepsSize = b.keepsSize
            grow = b.growTo.map { h ? ($0.minX, $0.maxX) : ($0.minY, $0.maxY) }
        }
    }

    /// How far each edge can go: `a` is the low edge, `b` the high one.
    private struct Limits {
        var aMin: [Double], aMax: [Double], bMin: [Double], bMax: [Double]
        /// Total amount by which windows don't fit.
        var violation = 0.0
    }

    private func limits(_ s: [Span], _ links: [Link], pins: [(Double, Double)?]) -> Limits {
        let n = s.count
        var l = Limits(aMin: [], aMax: [], bMin: [], bMax: [])
        for i in 0..<n {
            if let p = pins[i] {
                l.aMin.append(p.0); l.aMax.append(p.0); l.bMin.append(p.1); l.bMax.append(p.1)
            } else {
                l.aMin.append(s[i].bounds.0); l.bMin.append(s[i].bounds.0 + s[i].minLength)
                l.bMax.append(s[i].bounds.1); l.aMax.append(s[i].bounds.1 - s[i].minLength)
            }
        }
        var changed = true, rounds = 0
        while changed && rounds <= n {
            changed = false
            rounds += 1
            for k in links {
                let lo = l.bMin[k.low] + k.gap
                if pins[k.high] == nil, lo > l.aMin[k.high] + 1e-9 {
                    l.aMin[k.high] = lo
                    l.bMin[k.high] = lo + s[k.high].minLength
                    changed = true
                }
                let hi = l.aMax[k.high] - k.gap
                if pins[k.low] == nil, hi < l.bMax[k.low] - 1e-9 {
                    l.bMax[k.low] = hi
                    l.aMax[k.low] = hi - s[k.low].minLength
                    changed = true
                }
            }
        }
        if changed { l.violation = Self.infeasible; return l } // contradictory (a before b before a)
        for i in 0..<n where pins[i] == nil { l.violation += max(0, l.aMin[i] - l.aMax[i]) }
        for k in links where pins[k.low] != nil && pins[k.high] != nil {
            l.violation += max(0, pins[k.low]!.1 + k.gap - pins[k.high]!.0)
        }
        return l
    }

    /// Solve one axis. If it can't be done, returns the wanted positions and
    /// how badly it failed.
    private func place(_ s: [Span], links: [Link]) -> (placed: [(Double, Double)], violation: Double) {
        let n = s.count
        var pins = [(Double, Double)?](repeating: nil, count: n)
        for i in 0..<n where s[i].isFixed { pins[i] = s[i].want }
        var l = limits(s, links, pins: pins)
        if l.violation > 0.01 { return (s.map(\.want), Self.infeasible + l.violation) }

        // Closest to the active window first, so shoves travel outwards.
        for i in order where pins[i] == nil {
            pins[i] = nearest(s[i], l, i)
            l = limits(s, links, pins: pins)
        }
        // Windows we shrank earlier get their size back where there's room now.
        for i in 0..<n {
            guard let g = s[i].grow, let p = pins[i], !s[i].isFixed else { continue }
            pins[i] = nil
            let free = limits(s, links, pins: pins)
            pins[i] = (max(min(p.0, g.0), min(p.0, free.aMin[i])), min(max(p.1, g.1), max(p.1, free.bMax[i])))
        }
        return (pins.map { $0! }, 0)
    }

    private func nearest(_ s: Span, _ l: Limits, _ i: Int) -> (Double, Double) {
        if s.keepsSize {
            let length = min(s.want.1 - s.want.0, l.bMax[i] - l.aMin[i])
            let a = min(max(s.want.0, l.aMin[i]), l.bMax[i] - length)
            return (a, a + length)
        }
        let a = min(max(s.want.0, l.aMin[i]), l.aMax[i])
        let b = min(max(s.want.1, a + s.minLength), l.bMax[i])
        return (a, b)
    }

    /// Placement order: the active window, then by distance from it.
    private let order: [Int]

    init(bodies: [Body], gap: Double, rules: [PairRule]) {
        self.bodies = bodies
        self.gap = gap
        self.rules = rules
        let active = bodies[0].want
        let distance = bodies.map { Relation.natural(active, $0.want).separation }
        order = [0] + (1..<max(1, bodies.count)).sorted { (distance[$0], $0) < (distance[$1], $1) }
    }
}
