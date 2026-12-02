import AppKit
import SwiftUI

final class DesktopOverlays {
    private var highlight: NSPanel?
    private var prompt: NSPanel?
    private var hint: NSPanel?
    private var lastHint: String?
    private var lastPreview: DragPreview?
    private var lastNotice: SizeNotice?
    private func panel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return panel
    }
    private func native(_ frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - frame.maxY, width: frame.width,
            height: frame.height)
    }
    func update(engine: DeskEngine) {
        let preview = engine.trusted ? engine.dragPreview : nil
        if lastPreview != preview {
            lastPreview = preview
            if let preview {
                let p = highlight ?? panel()
                highlight = p
                p.ignoresMouseEvents = true
                p.hasShadow = false
                p.contentView = NSHostingView(
                    rootView: RoundedRectangle(cornerRadius: 12)
                        .fill(Color.accentColor.opacity(0.15))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12).strokeBorder(
                                Color.accentColor.opacity(0.85), lineWidth: 3)
                        })
                p.setFrame(native(preview.frame.insetBy(dx: 2, dy: 2)), display: true)
                p.orderFrontRegardless()
            } else {
                highlight?.orderOut(nil)
            }
        }
        let hintText = engine.trusted ? engine.dividerHint : nil
        if lastHint != hintText {
            lastHint = hintText
            if let hintText {
                let p = hint ?? panel()
                hint = p
                p.ignoresMouseEvents = true
                let host = NSHostingView(
                    rootView: Text(hintText).padding(10).background(.regularMaterial, in: Capsule()))
                p.contentView = host
                let mouse = NSEvent.mouseLocation
                let size = host.fittingSize
                let screen = NSScreen.screens.first { $0.frame.contains(mouse) }?.visibleFrame ?? .zero
                p.setFrame(
                    CGRect(
                        x: max(screen.minX, min(mouse.x + 12, screen.maxX - size.width)),
                        y: max(screen.minY, mouse.y - size.height - 8),
                        width: size.width, height: size.height), display: true)
                p.orderFrontRegardless()
            } else {
                hint?.orderOut(nil)
            }
        }
        let notice = engine.trusted ? engine.sizeNotices.first : nil
        guard lastNotice != notice else { return }
        lastNotice = notice
        guard let notice, let s = engine.displays.first(where: { $0.id == notice.displayID }) else {
            prompt?.orderOut(nil)
            return
        }
        let p = prompt ?? panel()
        prompt = p
        let host = NSHostingView(
            rootView: SizeNoticeView(
                notice: notice,
                resolve: { [weak engine] single, mute in
                    engine?.resolveNotice(notice, single: single, mute: mute)
                }))
        p.contentView = host
        let bounds = native(s.visible)
        let size = host.fittingSize
        p.setFrame(
            CGRect(
                x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 18, width: size.width,
                height: size.height), display: true)
        p.hasShadow = true
        p.orderFrontRegardless()
    }
}

private struct SizeNoticeView: View {
    let notice: SizeNotice
    let resolve: (Bool, Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("轻屏", systemImage: "rectangle.split.2x1.fill").font(.caption).foregroundStyle(
                    .secondary)
                Spacer()
                Button {
                    resolve(false, false)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }.buttonStyle(.plain).accessibilityLabel("关闭")
            }
            HStack {
                ApplicationIcon(app: notice.app, size: 36)
                VStack(alignment: .leading) {
                    Text(notice.name + " 需要更多空间").font(.headline)
                    Text("当前分栏放不下这个窗口，已暂时浮动。").font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("保持浮动") { resolve(false, false) }
                Button("此屏临时改为单格") { resolve(true, false) }.buttonStyle(.borderedProminent)
            }
            Button("此 App 不再提示") { resolve(false, true) }.buttonStyle(.plain).font(.caption)
                .foregroundStyle(.secondary)
        }.padding(16).frame(width: 355, alignment: .leading).background(
            .regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
