import CoreGraphics
import Foundation

/// All coordinates are in global, top-left-origin display points (the Accessibility convention).
enum LayoutPlanner {
    private static let gutter: CGFloat = 8

    static func display(for frame: CGRect, in displays: [DisplayInfo]) -> DisplayInfo? {
        guard usable(frame) else { return nil }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return displays.compactMap { screen -> (DisplayInfo, CGFloat, Bool)? in
            guard usable(screen.frame) else { return nil }
            let overlap = frame.intersection(screen.frame)
            guard usable(overlap) else { return nil }
            return (screen, overlap.width * overlap.height, screen.frame.contains(center))
        }.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            if a.2 != b.2 { return a.2 }
            return a.0.id < b.0.id
        }.first?.0
    }

    static func capture(_ frame: CGRect, on screen: DisplayInfo) -> Placement {
        let bounds = screen.visible
        guard usable(frame), usable(bounds) else {
            return Placement(displayID: screen.id, unit: .zero)
        }
        let unit = CGRect(
            x: (frame.minX - bounds.minX) / bounds.width,
            y: (frame.minY - bounds.minY) / bounds.height,
            width: frame.width / bounds.width,
            height: frame.height / bounds.height)
        return Placement(displayID: screen.id, unit: unit)
    }

    static func resolve(_ placement: Placement, on displays: [DisplayInfo]) -> CGRect? {
        guard let bounds = displays.first(where: { $0.id == placement.displayID })?.visible,
            usable(bounds), usable(placement.unit)
        else { return nil }
        let unit = placement.unit
        // Round edges, rather than widths, so two saved windows keep their shared divider.
        let width = min(
            bounds.width, max(1, (unit.maxX * bounds.width).rounded() - (unit.minX * bounds.width).rounded()))
        let height = min(
            bounds.height, max(1, (unit.maxY * bounds.height).rounded() - (unit.minY * bounds.height).rounded()))
        let x = min(bounds.maxX - width, max(bounds.minX, bounds.minX + (unit.minX * bounds.width).rounded()))
        let y = min(bounds.maxY - height, max(bounds.minY, bounds.minY + (unit.minY * bounds.height).rounded()))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func tiles(_ rule: TileRule, count: Int, in bounds: CGRect) -> [CGRect] {
        let count = min(4, rule.limit, count)
        guard count > 0, usable(bounds) else { return [] }
        let majorAxis: Axis = bounds.width >= bounds.height ? .horizontal : .vertical
        switch rule.kind {
        case .columns:
            return strips(count, of: bounds, along: .horizontal)
        case .rows:
            return strips(count, of: bounds, along: .vertical)
        case .grid where count == 4:
            return strips(2, of: bounds, along: .vertical).flatMap {
                strips(2, of: $0, along: .horizontal)
            }
        case .grid, .side:
            if count == 1 { return [bounds] }
            let primaryAndSide = strips(
                2, of: bounds, along: majorAxis,
                firstFraction: rule.kind == .side ? 0.6 : 0.5)
            return [primaryAndSide[0]] + strips(count - 1, of: primaryAndSide[1], along: majorAxis.other)
        }
    }

    /// Missing screens never claim a window, including one that used to sit in their slot.
    static func match(
        slots: [Slot], windows: [LiveWindow], previous: [Int: UInt32],
        displays: [DisplayInfo]
    ) -> [Int: UInt32] {
        let targets = slots.map { resolve($0.placement, on: displays) }
        let liveByID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var used = Set<UInt32>()
        var matches = [Int: UInt32]()

        for index in slots.indices where targets[index] != nil {
            if let id = previous[index], liveByID[id]?.app == slots[index].app, used.insert(id).inserted {
                matches[index] = id
            }
        }

        struct Candidate {
            let slot: Int
            let id: UInt32
            let sameScreen: Bool
            let overlap: CGFloat
            let distance: CGFloat
        }
        let available = windows.filter { !used.contains($0.id) && usable($0.frame) }
        let byApp = Dictionary(grouping: available, by: \.app)
        var location = [UInt32: String]()
        for window in available {
            location[window.id] = display(for: window.frame, in: displays)?.id
        }
        var candidates = [Candidate]()
        for index in slots.indices where matches[index] == nil {
            guard let target = targets[index] else { continue }
            let slot = slots[index]
            for window in byApp[slot.app] ?? [] {
                let frame = window.frame
                let area = target.intersection(frame)
                let overlap = usable(area) ? area.width * area.height : 0
                let unionArea = frame.width * frame.height + target.width * target.height - overlap
                // Accounts for size as well as position when two windows share a center.
                let distance =
                    abs(frame.minX - target.minX) + abs(frame.maxX - target.maxX)
                    + abs(frame.minY - target.minY) + abs(frame.maxY - target.maxY)
                candidates.append(
                    Candidate(
                        slot: index, id: window.id,
                        sameScreen: location[window.id] == slot.placement.displayID,
                        overlap: overlap / unionArea, distance: distance))
            }
        }
        candidates.sort { a, b in
            if a.sameScreen != b.sameScreen { return a.sameScreen }
            if a.overlap != b.overlap { return a.overlap > b.overlap }
            if a.distance != b.distance { return a.distance < b.distance }
            if a.slot != b.slot { return a.slot < b.slot }
            return a.id < b.id
        }
        for c in candidates where matches[c.slot] == nil && !used.contains(c.id) {
            matches[c.slot] = c.id
            used.insert(c.id)
        }
        return matches
    }

    /// Reflows one screen. Only combine saved slots that form a rectangular tile group.
    /// This preserves an intentional empty region or a group of floating windows.
    static func reflow(_ rects: [CGRect], occupied: Set<Int>) -> [Int: CGRect] {
        let active = Set(rects.indices.filter { occupied.contains($0) && usable(rects[$0]) })
        var result = Dictionary(uniqueKeysWithValues: active.map { ($0, rects[$0]) })
        if active.isEmpty || active.count == rects.count { return result }
        var groups = rects.indices.compactMap { index -> TileGroup? in
            guard usable(rects[index]) else { return nil }
            return .slot(index, rects[index], active.contains(index))
        }
        while let pair = mergeablePair(in: groups) {
            let a = groups[pair.0]
            let b = groups[pair.1]
            groups.remove(at: pair.1)
            groups[pair.0] = .pair(a.rect.union(b.rect), a.hasWindow || b.hasWindow, a, b)
        }
        for group in groups where group.hasWindow {
            group.place(in: group.rect, into: &result)
        }
        return result
    }

    private static func mergeablePair(in groups: [TileGroup]) -> (Int, Int)? {
        for i in groups.indices {
            for j in (i + 1)..<groups.endIndex {
                let a = groups[i].rect
                let b = groups[j].rect
                guard adjacent(a, b) else { continue }
                let combined = a.union(b)
                let obstructed = groups.indices.contains { k in
                    k != i && k != j && usable(combined.intersection(groups[k].rect))
                }
                if !obstructed { return (i, j) }
            }
        }
        return nil
    }

    private static func adjacent(_ a: CGRect, _ b: CGRect) -> Bool {
        // Permit display rounding and our normal divider; wider blank areas are intentional.
        func isDivider(_ gap: CGFloat) -> Bool { gap >= -1 && gap <= gutter * 2 }
        let sameHeight = abs(a.minY - b.minY) <= 1 && abs(a.maxY - b.maxY) <= 1
        let sameWidth = abs(a.minX - b.minX) <= 1 && abs(a.maxX - b.maxX) <= 1
        return (sameHeight && isDivider(max(a.minX, b.minX) - min(a.maxX, b.maxX)))
            || (sameWidth && isDivider(max(a.minY, b.minY) - min(a.maxY, b.maxY)))
    }

    private indirect enum TileGroup {
        case slot(Int, CGRect, Bool)
        case pair(CGRect, Bool, TileGroup, TileGroup)

        var rect: CGRect {
            switch self {
            case .slot(_, let rect, _), .pair(let rect, _, _, _): return rect
            }
        }
        var hasWindow: Bool {
            switch self {
            case .slot(_, _, let active), .pair(_, let active, _, _): return active
            }
        }

        func place(in target: CGRect, into output: inout [Int: CGRect]) {
            switch self {
            case .slot(let index, _, let active):
                if active { output[index] = target }
            case .pair(let original, _, let first, let second):
                if first.hasWindow && second.hasWindow {
                    for child in [first, second] {
                        let frame = child.rect
                        let x = target.minX + ((frame.minX - original.minX) * target.width / original.width).rounded()
                        let y = target.minY + ((frame.minY - original.minY) * target.height / original.height).rounded()
                        let endX =
                            target.minX + ((frame.maxX - original.minX) * target.width / original.width).rounded()
                        let endY =
                            target.minY + ((frame.maxY - original.minY) * target.height / original.height).rounded()
                        child.place(in: CGRect(x: x, y: y, width: endX - x, height: endY - y), into: &output)
                    }
                } else if first.hasWindow {
                    first.place(in: target, into: &output)
                } else if second.hasWindow {
                    second.place(in: target, into: &output)
                }
            }
        }
    }

    private enum Axis {
        case horizontal, vertical
        var other: Self { self == .horizontal ? .vertical : .horizontal }
    }

    private static func strips(
        _ count: Int, of frame: CGRect, along axis: Axis,
        firstFraction: CGFloat? = nil
    ) -> [CGRect] {
        if count == 1 { return [frame] }
        let length = axis == .horizontal ? frame.width : frame.height
        let gap = min(gutter, length / CGFloat(count * 2))
        let content = length - gap * CGFloat(count - 1)
        return (0..<count).map { index in
            // Round only when strips are at least one display point wide.
            func edge(_ i: Int) -> CGFloat {
                if i == count { return content }
                let fraction = i == 1 ? firstFraction ?? CGFloat(i) / CGFloat(count) : CGFloat(i) / CGFloat(count)
                let value = content * fraction
                return content >= CGFloat(count) ? value.rounded() : value
            }
            let start = edge(index) + CGFloat(index) * gap
            let size = edge(index + 1) - edge(index)
            if axis == .horizontal {
                return CGRect(x: frame.minX + start, y: frame.minY, width: size, height: frame.height)
            }
            return CGRect(x: frame.minX, y: frame.minY + start, width: frame.width, height: size)
        }
    }

    private static func usable(_ rect: CGRect) -> Bool {
        rect.size.width > 0 && rect.size.height > 0 && !rect.isNull && !rect.isInfinite
            && rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
    }
}
