import AppKit
import Testing
@testable import BetterActivityMonitor

@Test @MainActor func navigationToggleLinesUpWithTheSelectedRow() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let controller = MonitorWindow(historyURL: directory.appending(path: "test.db"), saveFrame: false)
    controller.navigate(to: .processes)
    let window = try #require(controller.window)
    let toggle = controller.navigationToggle
    let button = try #require(toggle.subviews.first as? NSButton)
    func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }

    func iconTrailing() throws -> CGFloat {
        window.layoutIfNeeded()
        let configuration = try #require(button.symbolConfiguration)
        let image = try #require(button.image?.withSymbolConfiguration(configuration))
        return button.convert(button.bounds, to: nil).midX + image.alignmentRect.width / 2
    }
    func rowTrailing() throws -> CGFloat {
        let row = try #require(descendants(controller.sidebar.view).compactMap { $0 as? NavigationRow }.first { $0.isSelected })
        return row.convert(row.bounds, to: nil).insetBy(dx: NavigationRow.selectionInset, dy: 0).maxX
    }

    #expect(toggle.alignsToSidebar)
    #expect(abs(try iconTrailing() - rowTrailing()) <= 3)
    #expect(button.target === controller && button.action == #selector(MonitorWindow.toggleNavigation))
    #expect(button.accessibilityLabel()?.isEmpty == false)

    controller.split.splitViewItems[0].isCollapsed = true
    controller.syncNavigation()
    #expect(!toggle.alignsToSidebar)
    controller.split.splitViewItems[0].isCollapsed = false
    controller.syncNavigation()
    #expect(toggle.alignsToSidebar)
    #expect(abs(try iconTrailing() - rowTrailing()) <= 3)
}
