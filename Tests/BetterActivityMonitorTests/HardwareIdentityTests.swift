import AppKit
import Foundation
import Testing
@testable import BetterActivityMonitor

private func clusters(_ types: String...) -> [Int: String] {
    Dictionary(uniqueKeysWithValues: types.joined().enumerated().map { ($0.offset, String($0.element)) })
}

@Test func superCoresAreTheFastestClusterNotTheLetterP() {
    let tiers = CoreTier.resolve(clusters: clusters("MMMMMM", "MMMMMM", "PPPPPP"),
                                 levels: [("Super", 6), ("Performance", 12)])
    #expect(tiers == [CoreTier(name: "Super", cores: Array(12..<18)), CoreTier(name: "Performance", cores: Array(0..<12))])
}

@Test func performanceAndEfficiencyCoresKeepTheirNames() {
    let tiers = CoreTier.resolve(clusters: clusters("EEEE", "PPPP"), levels: [("Performance", 4), ("Efficiency", 4)])
    #expect(tiers == [CoreTier(name: "Performance", cores: [4, 5, 6, 7]), CoreTier(name: "Efficiency", cores: [0, 1, 2, 3])])
}

@Test func threeTiersResolveFastestFirst() {
    let tiers = CoreTier.resolve(clusters: clusters("EE", "MMM", "P"),
                                 levels: [("Super", 1), ("Performance", 3), ("Efficiency", 2)])
    #expect(tiers.map(\.name) == ["Super", "Performance", "Efficiency"])
    #expect(tiers.map(\.cores) == [[5], [2, 3, 4], [0, 1]])
}

@Test func ambiguousTopologyIsNeverLabelled() {
    #expect(CoreTier.resolve(clusters: [:], levels: []).isEmpty)
    #expect(CoreTier.resolve(clusters: clusters("PPPP"), levels: [("Performance", 4)]).isEmpty)
    #expect(CoreTier.resolve(clusters: clusters("EEPP"), levels: [("Performance", 3), ("Efficiency", 1)]).isEmpty)
    #expect(CoreTier.resolve(clusters: clusters("EEXX"), levels: [("Performance", 2), ("Efficiency", 2)]).isEmpty)
    #expect(CoreTier.resolve(clusters: [0: "E", 2: "P"], levels: [("Performance", 1), ("Efficiency", 1)]).isEmpty)
}

@Test(arguments: [[6, 12], [4, 6], [8, 2], [12, 4], [4, 4], [18], [1]])
func coreGridFitsEveryTier(counts: [Int]) {
    for size in [CGSize(width: 518, height: 265), CGSize(width: 480, height: 150), CGSize(width: 1400, height: 900)] {
        let columns = CoreTier.columns(for: counts, in: size)
        #expect((1...(counts.max() ?? 1)).contains(columns))
    }
    #expect(CoreTier.columns(for: [6, 12], in: CGSize(width: 518, height: 265)) == 6)
    #expect(CoreTier.columns(for: [], in: .zero) == 1)
}

@Test func liveTiersCoverEveryCoreOrNone() {
    let cpu = SystemSampler().sample(elapsed: nil).cpu
    let covered = cpu.coreTiers.flatMap(\.cores).sorted()
    #expect(covered.isEmpty || covered == Array(cpu.corePercents.indices))
}

@Test @MainActor func cpuGraphMenuSwitchesBetweenOverallAndPerCore() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let preferences = Preferences.shared
    let saved = (preferences[.logicalCores], preferences[.showKernel])
    defer { (preferences[.logicalCores], preferences[.showKernel]) = saved }
    preferences[.logicalCores] = 0
    preferences[.showKernel] = 1

    let snapshot = try await Monitor(historyURL: directory.appending(path: "test.db")).sample(page: .performance, interval: 1, reset: true)
    let timeline = Timeline()
    timeline.append(snapshot)
    let split = PerformanceSplit(timeline: timeline)
    #expect(split.graphMenu() == nil)
    split.update(snapshot)

    let menu = try #require(split.graphMenu())
    let graphs = try #require(menu.items.first?.submenu)
    #expect(graphs.items.map(\.state) == [.on, .off])
    #expect(menu.items[1].isEnabled && menu.items[1].state == .on)
    graphs.performActionForItem(at: 1)
    #expect(preferences[.logicalCores] == 1)

    let perCore = try #require(split.graphMenu())
    #expect(perCore.items.first?.submenu?.items.map(\.state) == [.off, .on])
    #expect(!perCore.items[1].isEnabled)

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 690), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = split
    window.layoutIfNeeded()
    func menuOwner(_ x: CGFloat, _ y: CGFloat) throws -> NSView? {
        let point = NSPoint(x: split.bounds.width * x, y: split.bounds.height * y)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        return sequence(first: try #require(split.hitTest(point))) { $0 === split ? nil : $0.superview }.first { $0.menu(for: event) != nil }
    }
    for y in [0.1, 0.35, 0.6, 0.8, 0.95] { #expect(try menuOwner(0.6, y) is PerformanceView) }
    #expect(try menuOwner(0.08, 0.5) == nil)
}

@Test @MainActor func interfacesShowTheirServiceNameBeforeTheDeviceName() {
    let unavailable = Metric<Double>.unavailable(.temporarilyUnavailable)
    let live = SystemSampler().sample(elapsed: nil)
    func title(_ id: String, _ name: String?) -> String {
        let interface = InterfaceSample(id: id, name: name, addresses: .unavailable(.notApplicable),
                                        receiveBytesPerSecond: unavailable, sendBytesPerSecond: unavailable)
        let sample = SystemSample(cpu: live.cpu, memory: live.memory, disks: [], interfaces: [interface], gpu: live.gpu,
                                  diskReadBytesPerSecond: unavailable, diskWriteBytesPerSecond: unavailable,
                                  networkReceiveBytesPerSecond: unavailable, networkSendBytesPerSecond: unavailable)
        return ResourceTarget.network(id).title(in: sample)
    }
    #expect(title("en0", "Wi-Fi") == "Wi-Fi (en0)")
    #expect(title("en3", "Ethernet Adapter (en3)") == "Ethernet Adapter (en3)")
    #expect(title("utun4", "Office VPN") == "Office VPN (utun4)")
    #expect(title("utun5", nil) == tr("Tunnel", "隧道") + " (utun5)")
    #expect(title("anpi0", nil) == Resource.network.title + " (anpi0)")
}
