import AppKit
import SwiftUI
import Testing

@testable import LightScreen

@MainActor
struct PanelLayoutTests {
    @Test(arguments: [
        ["内建屏", "外接左屏 · PHL 275E1(1)", "外接右屏 · PHL 275E1(2)"],
        ["Extremely long external monitor model (1)", "Extremely long external monitor model (2)", "另一台显示器"],
        ["内建屏", "外接左屏", "外接右屏", "Extremely long external monitor model (3)"],
    ])
    func displaySwitcherFitsThePanel(names: [String]) throws {
        _ = NSApplication.shared
        let displays = names.enumerated().map { index, name in
            DisplayInfo(id: String(index), name: name, frame: .zero, visible: .zero, isBuiltin: index == 0)
        }
        let selected = try #require(displays.last)
        let host = NSHostingController(rootView: DisplaySwitcher(displays: displays, selected: selected, select: { _ in }))
        let availableWidth = PanelView.width - 2 * PanelView.inset
        let layout = host.sizeThatFits(in: NSSize(width: availableWidth, height: 64))

        #expect(layout.width > 0 && layout.width <= availableWidth)
    }

    @Test func workspaceThumbnailsLeaveRoomForTheRestoreButton() {
        _ = NSApplication.shared
        let workspace = Workspace(name: "六屏工作区", displayIDs: (1...6).map(String.init), slots: [])
        let host = NSHostingController(rootView: WorkspaceStrip(workspace: workspace))
        let layout = host.sizeThatFits(in: NSSize(width: 200, height: 40))

        #expect(layout.width > 0 && layout.width <= 200)
    }
}
