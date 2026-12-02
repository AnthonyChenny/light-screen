import Foundation

extension TileRule {
    static func recommended(for screen: DisplayInfo) -> TileRule {
        if screen.visible.height > screen.visible.width { return TileRule(kind: .rows, limit: 2) }
        return screen.isBuiltin ? TileRule(kind: .columns, limit: 2) : TileRule(kind: .side, limit: 3)
    }
}

/// Members are ordered front to back. Normalized frames allow remembered dividers to survive resizing.
struct TileCell: Equatable {
    var members: [UInt32]
    var frame: CGRect
}

struct ScreenTiles: Equatable {
    var cells: [TileCell] = []
    var lastFocused: UInt32?
    var ids: [UInt32] { cells.flatMap(\.members) }

    func index(of id: UInt32) -> Int? { cells.firstIndex { $0.members.contains(id) } }

    func index(at point: CGPoint) -> Int? {
        if let hit = cells.firstIndex(where: { $0.frame.contains(point) }) { return hit }
        return cells.indices.min { a, b in
            let lhs = cells[a].frame
            let rhs = cells[b].frame
            return hypot(lhs.midX - point.x, lhs.midY - point.y)
                < hypot(rhs.midX - point.x, rhs.midY - point.y)
        }
    }

    mutating func promote(_ id: UInt32) {
        guard let i = index(of: id) else { return }
        cells[i].members.removeAll { $0 == id }
        cells[i].members.insert(id, at: 0)
        lastFocused = id
    }

    mutating func add(_ id: UInt32, rule: TileRule, bounds: CGRect, to target: Int? = nil) {
        guard index(of: id) == nil else { return }
        if let target, cells.indices.contains(target) {
            cells[target].members.insert(id, at: 0)
        } else if cells.count < rule.limit {
            cells.append(TileCell(members: [id], frame: bounds))
            retile(rule: rule, bounds: bounds)
        } else {
            let target = lastFocused.flatMap(index(of:)) ?? cells.count - 1
            cells[target].members.insert(id, at: 0)
        }
        lastFocused = id
    }

    mutating func remove(_ ids: Set<UInt32>, rule: TileRule, bounds: CGRect) {
        let count = cells.count
        for i in cells.indices { cells[i].members.removeAll { ids.contains($0) } }
        cells.removeAll { $0.members.isEmpty }
        if count != cells.count { retile(rule: rule, bounds: bounds) }
        if let lastFocused, ids.contains(lastFocused) { self.lastFocused = nil }
    }

    mutating func retile(rule: TileRule, bounds: CGRect) {
        let frames = LayoutPlanner.tiles(rule, count: cells.count, in: bounds)
        for (i, frame) in frames.enumerated() { cells[i].frame = frame }
    }

    // Solve shared edges together, keeping a divider at its preferred coordinate whenever possible.
    // Each window and each gutter imposes a minimum distance between two ordered edges.
    static func fitting(_ frames: [CGRect], minima: [CGSize], in bounds: CGRect) -> [CGRect]? {
        guard frames.count == minima.count else { return nil }
        func axis(
            _ start: KeyPath<CGRect, CGFloat>, _ end: KeyPath<CGRect, CGFloat>,
            _ length: KeyPath<CGSize, CGFloat>
        ) -> [CGFloat: CGFloat]? {
            let lo = bounds[keyPath: start]
            let hi = bounds[keyPath: end]
            let edges = Array(Set(frames.flatMap { [$0[keyPath: start], $0[keyPath: end]] } + [lo, hi]))
                .sorted()
            guard edges.first == lo, edges.last == hi else { return nil }
            var links = [(Int, Int, CGFloat)]()
            for (i, frame) in frames.enumerated() {
                guard let a = edges.firstIndex(of: frame[keyPath: start]),
                    let b = edges.firstIndex(of: frame[keyPath: end]), b > a
                else { return nil }
                links.append((a, b, max(1, minima[i][keyPath: length])))
            }
            for i in 1..<edges.count {
                let distance = edges[i] - edges[i - 1]
                links.append((i - 1, i, min(distance, 8)))
            }
            var latest = Array(repeating: hi, count: edges.count)
            for i in edges.indices.reversed() {
                for (a, b, gap) in links where a == i { latest[a] = min(latest[a], latest[b] - gap) }
            }
            guard latest[0] >= lo - 0.5 else { return nil }
            var positions = [CGFloat]()
            for i in edges.indices {
                let earliest = links.filter { $0.1 == i }.map { positions[$0.0] + $0.2 }.max() ?? lo
                guard earliest <= latest[i] + 0.5 else { return nil }
                positions.append(max(earliest, min(edges[i], latest[i])))
            }
            return Dictionary(uniqueKeysWithValues: zip(edges, positions))
        }
        guard let x = axis(\.minX, \.maxX, \.width), let y = axis(\.minY, \.maxY, \.height) else {
            return nil
        }
        return frames.map { rect in
            CGRect(
                x: x[rect.minX]!, y: y[rect.minY]!, width: x[rect.maxX]! - x[rect.minX]!,
                height: y[rect.maxY]! - y[rect.minY]!)
        }
    }

    mutating func fit(minima: [UInt32: CGSize], rule: TileRule, bounds: CGRect, front: UInt32?) {
        while !cells.isEmpty {
            let sizes = cells.map { cell in
                cell.members.compactMap { minima[$0] }.reduce(.zero as CGSize) {
                    CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height))
                }
            }
            if let frames = Self.fitting(cells.map(\.frame), minima: sizes, in: bounds) {
                for i in cells.indices { cells[i].frame = frames[i] }
                return
            }
            guard cells.count > 1 else {
                cells[0].frame = bounds
                return
            }
            let i =
                cells.indices.first {
                    sizes[$0].width > cells[$0].frame.width || sizes[$0].height > cells[$0].frame.height
                } ?? 0
            let moving = cells.remove(at: i)
            let neighbor = index(at: CGPoint(x: moving.frame.midX, y: moving.frame.midY)) ?? 0
            cells[neighbor].members.append(contentsOf: moving.members)
            retile(rule: rule, bounds: bounds)
            if let front { promote(front) }
        }
    }
}

struct SizeNotice: Identifiable, Equatable {
    let id: UInt32
    let app: String
    let name: String
    let displayID: String
}

struct DragPreview: Equatable {
    let displayID: String
    let frame: CGRect
}
