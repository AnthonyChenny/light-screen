import SwiftUI

struct StackPreview: View {
    @ObservedObject var engine: DeskEngine
    let screen: DisplayInfo
    @PanelState private var expandedMember: UInt32?
    private func title(_ w: LiveWindow) -> String {
        let siblings = engine.windows.filter { $0.app == w.app }.map(\.id).sorted()
        if siblings.count > 1, let i = siblings.firstIndex(of: w.id) {
            return "\(w.name) · 窗口 \(i + 1)"
        }
        return w.name
    }

    var body: some View {
        let cells = engine.previewCells(on: screen)
        let bounds = screen.visible
        let focused =
            engine.boards[screen.id]?.lastFocused
            ?? engine.windows.first(where: { $0.app == engine.frontApp })?.id
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { area in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 9).fill(.quaternary)
                    if cells.isEmpty {
                        Text(engine.trusted ? "此屏没有可平铺的窗口" : "授权后显示窗口布局")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    ForEach(Array(cells.indices.reversed()), id: \.self) { i in
                        let cell = cells[i]
                        let rect = cell.frame.intersection(bounds)
                        if !rect.isNull, let id = cell.members.first,
                            let w = engine.windows.first(where: { $0.id == id })
                        {
                            let sx = area.size.width / max(1, bounds.width)
                            let sy = area.size.height / max(1, bounds.height)
                            let width = max(1, rect.width * sx - 3)
                            let height = max(1, rect.height * sy - 3)
                            let selected = focused.map(cell.members.contains) == true
                            Button {
                                if cell.members.count == 1 {
                                    engine.focusWindow(id)
                                } else {
                                    expandedMember = expandedMember.map(cell.members.contains) == true ? nil : id
                                }
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6).fill(
                                        selected
                                            ? Color.accentColor.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
                                    ApplicationIcon(app: w.app, size: max(1, min(28, width - 1, height - 1)))
                                }.overlay(alignment: .bottomTrailing) {
                                    if cell.members.count > 1 {
                                        Text(width >= 85 ? "共 \(cell.members.count) 个窗口" : "\(cell.members.count)")
                                            .font(.system(size: 9, weight: .medium)).padding(.horizontal, 4).padding(
                                                .vertical, 2
                                            )
                                            .background(.regularMaterial, in: Capsule()).padding(3)
                                    }
                                }.overlay {
                                    RoundedRectangle(cornerRadius: 6).strokeBorder(
                                        selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: 1)
                                }
                            }.buttonStyle(.plain).frame(width: width, height: height)
                                .position(x: (rect.midX - bounds.minX) * sx, y: (rect.midY - bounds.minY) * sy)
                                .accessibilityLabel("\(title(w))，共 \(cell.members.count) 个窗口")
                        }
                    }
                }
            }.aspectRatio(max(0.3, min(4, bounds.width / max(1, bounds.height))), contentMode: .fit)
                .frame(maxWidth: .infinity).frame(height: 132)
            if let expandedMember, let cell = cells.first(where: { $0.members.contains(expandedMember) }),
                cell.members.count > 1
            {
                VStack(spacing: 2) {
                    ForEach(cell.members, id: \.self) { id in
                        if let w = engine.windows.first(where: { $0.id == id }) {
                            Button {
                                engine.focusWindow(id)
                            } label: {
                                HStack {
                                    ApplicationIcon(app: w.app, size: 20)
                                    Text(title(w)).lineLimit(1)
                                    Spacer()
                                    if id == cell.members.first {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    }
                                }.padding(.vertical, 3).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(title(w))
                        }
                    }
                }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }.onChange(of: screen.id) { _, _ in expandedMember = nil }
    }
}
