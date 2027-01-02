import AppKit
import Darwin
import Foundation
import Testing
@testable import BetterActivityMonitor

@Test func processBaselinesAndGuard() throws {
    let sampler = ProcessSampler()
    let first = try #require(sampler.sample(elapsed: nil, details: false).first { $0.id.pid == getpid() })
    #expect(first.usage.cpu.availability == .temporarilyUnavailable)
    #expect(first.usage.readRate.availability == .temporarilyUnavailable)
    #expect(first.usage.memory.value != nil)
    #expect(first.threads.availability == .temporarilyUnavailable)
    #expect(first.files.availability == .temporarilyUnavailable)
    #expect(sampler.threads(for: first.id).value != nil)
    let stale = ProcessID(pid: first.id.pid, startNS: first.id.startNS + 1_000, image: first.id.image)
    #expect(sampler.threads(for: stale).availability == .collectionFailed)
    #expect(!first.metadata.canControl)
    let second = try #require(sampler.sample(elapsed: 1, details: true).first { $0.id.pid == getpid() })
    #expect(first.id == second.id)
    #expect(first.metadata === second.metadata)
    #expect(second.usage.cpu.value != nil)
    #expect(second.files.value != nil)
    #expect(second.threads.value != nil)
    let afterPause = try #require(sampler.sample(elapsed: nil, details: true).first { $0.id.pid == getpid() })
    #expect(afterPause.usage.diskRate.availability == .temporarilyUnavailable)
}

@Test @MainActor func processOutlineUsesVisibleNamesAndRestoresExpansionAfterSearch() {
    let account = Account(50_001)
    func item(_ pid: pid_t, _ bundle: String, _ executable: String) -> ProcessSample {
        let id = ProcessID(pid: pid, startNS: 1, image: nil)
        let metadata = ProcessMetadata(id: id, account: account, command: executable,
            path: .available("/Applications/\(bundle).app/Contents/MacOS/\(executable)"), translated: false)
        let unavailable = Metric<Double>.unavailable(.temporarilyUnavailable)
        let usage = ResourceUsage(cpu: unavailable, memory: .available(100), readRate: unavailable,
                                  writeRate: unavailable, power: unavailable)
        return ProcessSample(metadata: metadata, parent: 1, status: SRUN, nice: 0, usage: usage,
                             cpuTime: unavailable, resident: .available(100), threads: .available(1), files: .available(2))
    }
    let items = [item(101, "Zulu", "agent"), item(102, "Beta", "main"), item(103, "Beta", "helper")]
    var projection = TableProjection()
    func project() -> [TableRow] { projection.processes(items, page: .processes, grouped: true, sessions: [:]) }
    let rows = project()
    #expect(rows.dropFirst().map { $0.name } == ["Beta", "Zulu"])
    #expect(projection.totalCount == 3)
    projection.toggle(.section(.apps))
    projection.query = "Beta"
    let matches = project()
    #expect(matches.map { $0.kind } == [.section, .item, .child, .child])
    #expect(projection.matchedCount == 2)
    projection.query = ""
    #expect(project().map { $0.id } == [.section(.apps)])
}

@Test @MainActor func tableSearchPreservesLocalizedMatchesAndPIDSubstrings() {
    let labels = ["Agent.Browser", "café", "监视器", "a\0b", "helper", "straße"]
    let jobs = labels.enumerated().map { index, label in
        TableRow.service(LaunchdJob(label: label, domain: .system, pid: .available(Int32(8100 + index)),
            lastExit: .unavailable(.notApplicable), state: .running, source: nil,
            program: "/bin/worker", plistURL: nil, canStart: false))
    }
    var projection = TableProjection()
    for query in ["BROWser", ".b", "cafe", "fé", "监视", "b", "strasse", "810", "102", "BIN/W", "system", "absent"] {
        projection.query = query
        let expected = labels.enumerated().compactMap { index, label in
            let matches = label.localizedStandardContains(query) || "/bin/worker".localizedStandardContains(query)
                || String(8100 + index).contains(query) || "system".contains(query)
            return matches ? label : nil
        }
        #expect(projection.rows(jobs).map { $0.name }.sorted() == expected.sorted())
    }
}

@Test @MainActor func revisitingServicesKeepsColumnWidthsButResetsSearchAndSelection() throws {
    _ = NSApplication.shared
    let pane = DetailPane()
    pane.view.frame = NSRect(x: 0, y: 0, width: 960, height: 560)
    pane.present(.services)
    func list() throws -> NSTableView {
        let scroll = try #require(pane.table.subviews.compactMap { $0 as? NSScrollView }.first)
        return try #require(scroll.documentView as? NSTableView)
    }
    func service(_ name: String) -> TableRow {
        .service(LaunchdJob(label: name, domain: .system, pid: .unavailable(.notApplicable),
                           lastExit: .unavailable(.notApplicable), state: .stopped, source: nil,
                           program: nil, plistURL: nil, canStart: false))
    }
    let old = service("old")
    pane.table.update(records: [old])
    pane.table.search = "old"
    pane.table.select(old.id)
    #expect(pane.table.selected?.id == old.id)
    let path = NSUserInterfaceItemIdentifier(Column.path.rawValue)
    let column = try #require(try list().tableColumn(withIdentifier: path))
    column.width = 285

    pane.present(.details)
    pane.present(.services)
    #expect(try list().tableColumn(withIdentifier: path)?.width == 285)
    #expect(pane.table.search.isEmpty)
    #expect(pane.table.selected == nil)
    pane.table.search = "new"
    pane.table.update(records: [old, service("new")])
    #expect(pane.table.rows.map { $0.name } == ["new"])
    #expect(pane.table.selected == nil)
}

@Test @MainActor func tableValuesFollowColumnsAndExposeUpdatedReadings() throws {
    _ = NSApplication.shared
    let pane = DetailPane()
    let window = NSWindow(contentViewController: pane)
    window.setContentSize(NSSize(width: 960, height: 400))
    pane.present(.services)
    let scroll = try #require(pane.table.subviews.compactMap { $0 as? NSScrollView }.first)
    let list = try #require(scroll.documentView as? NSTableView)
    func display(_ pid: Metric<Int32>) {
        let jobs = (0..<40).map { i in
            TableRow.service(LaunchdJob(label: "example.\(i)", domain: .system, pid: pid,
                                        lastExit: .unavailable(.notApplicable), state: .running, source: nil,
                                        program: "/bin/example", plistURL: nil, canStart: false))
        }
        pane.table.update(records: jobs)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
    }
    display(.unavailable(.permissionDenied))
    #expect(list.visibleRect.minY + scroll.contentView.contentInsets.top <= list.rect(ofRow: 0).minY)
    let id = NSUserInterfaceItemIdentifier(Column.pid.rawValue)
    let index = list.column(withIdentifier: id)
    let before = try #require(list.view(atColumn: index, row: 0, makeIfNecessary: false))
    #expect(before.accessibilityValue() as? String == "—")
    #expect(before.accessibilityHelp() == MetricAvailability.permissionDenied.explanation)
    list.tableColumns[index].width = 96
    list.moveColumn(index, toColumn: 3)
    display(.available(1234))
    let after = try #require(list.view(atColumn: 3, row: 0, makeIfNecessary: false))
    #expect(list.convert(after.bounds, from: after) == list.frameOfCell(atColumn: 3, row: 0))
    #expect(after.accessibilityLabel() == "PID")
    #expect(after.accessibilityValue() as? String == "1234")
    #expect(after.toolTip == nil)
}

@Test @MainActor func serviceRowsDrawNewValuesBeforeAccessibilityRequests() throws {
    _ = NSApplication.shared
    let pane = DetailPane()
    let window = NSWindow(contentViewController: pane)
    window.setContentSize(NSSize(width: 960, height: 400))
    pane.present(.services)
    let scroll = try #require(pane.table.subviews.compactMap { $0 as? NSScrollView }.first)
    let list = try #require(scroll.documentView as? NSTableView)
    let index = list.column(withIdentifier: .init(Column.pid.rawValue))

    func render(_ pid: Int32) throws -> Data {
        let job = LaunchdJob(label: "example.agent", domain: .system, pid: .available(pid),
                             lastExit: .unavailable(.notApplicable), state: .running, source: nil,
                             program: nil, plistURL: nil, canStart: false)
        pane.table.update(records: [.service(job)])
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let rect = list.frameOfCell(atColumn: index, row: 0)
        let image = try #require(list.bitmapImageRepForCachingDisplay(in: rect))
        list.cacheDisplay(in: rect, to: image)
        return try #require(image.representation(using: .png, properties: [:]))
    }

    let first = try render(1)
    let second = try render(8822)
    #expect(first != second)
    let row = try #require(list.rowView(atRow: 0, makeIfNecessary: false))
    let values = try #require(row.accessibilityChildren()).compactMap { ($0 as? NSView)?.accessibilityValue() as? String }
    #expect(values.contains("example.agent"))
    #expect(values.contains("8822"))
    let pid = try #require(list.view(atColumn: index, row: 0, makeIfNecessary: false))
    _ = try render(345)
    #expect(pid.accessibilityValue() as? String == "345")
}

@Test @MainActor func pageActionsTrackTheVisiblePageAndOverflowMenu() throws {
    _ = NSApplication.shared
    let controller = MonitorWindow(saveFrame: false)
    let window = try #require(controller.window)
    window.setContentSize(NSSize(width: 980, height: 740))
    for (page, count) in [(Page.processes, 1), (.performance, 0), (.startup, 2), (.users, 1), (.services, 3), (.details, 1)] {
        controller.navigate(to: page)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let group = try #require(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "PageCommands" })
        let stack = try #require(group.view as? NSStackView)
        let buttons = stack.arrangedSubviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
        let menu = try #require(group.menuFormRepresentation?.submenu).items.filter { !$0.isHidden }
        #expect(group.isHidden == (count == 0))
        #expect(buttons.count == count)
        #expect(buttons.allSatisfy { $0.isEnabled == (page == .users) })
        #expect(buttons.map(\.action) == menu.map(\.action))
        #expect(buttons.map(\.isEnabled) == menu.map(\.isEnabled))
        if count > 0 { #expect(stack.frame.width < CGFloat(count + 1) * 32) }
    }
}

@Test func rejectsReusedPIDBeforeControllingOwnedChild() throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["30"]
    try child.run()
    defer {
        if child.isRunning { child.terminate() }
        child.waitUntilExit()
    }
    let rows = try ProcessSampler().sample(elapsed: nil, details: false)
    let id = try #require(rows.first { $0.id.pid == child.processIdentifier }?.id)
    let stale = ProcessID(pid: id.pid, startNS: id.startNS + 1000, image: id.image)
    #expect(throws: ProcessControlError.stale(id.pid)) {
        try ProcessControl.perform(.terminate, targets: [stale])
    }
    let newImage = ProcessID(pid: id.pid, startNS: id.startNS, image: UUID())
    #expect(throws: ProcessControlError.stale(id.pid)) { try ProcessControl.verify(newImage) }
    #expect(child.isRunning)
    try ProcessControl.perform(.terminate, targets: [id])
    child.waitUntilExit()
    #expect(child.terminationStatus == SIGTERM)
}

@Test func samplingClockRejectsSleepAndBackwardsTime() {
    #expect(Monitor.elapsed(from: 1, to: 2, interval: 1) == 1)
    #expect(Monitor.elapsed(from: nil, to: 2, interval: 1) == nil)
    #expect(Monitor.elapsed(from: 2, to: 1, interval: 1) == nil)
    #expect(Monitor.elapsed(from: 1, to: 17, interval: 4) == nil)
}

@Test func recordingPolicyStopsHiddenTimersAndRespectsLowPower() {
    for speed in Speed.allCases {
        #expect(speed.samplingInterval(visible: false, background: false, lowPower: false) == nil)
        #expect(speed.samplingInterval(visible: true, background: false, lowPower: false) == speed.interval)
        let paused = speed == .paused
        #expect(speed.samplingInterval(visible: true, background: true, lowPower: true) == (paused ? nil : 4))
        #expect(speed.samplingInterval(visible: false, background: true, lowPower: false) == (paused ? nil : 5))
    }
}

@Test func countersDoNotWrapOrLoseZero() {
    var raw = rusage_info_v6()
    raw.ri_user_time = 3
    raw.ri_system_time = 5
    raw.ri_diskio_bytesread = 100
    raw.ri_energy_nj = UInt64.max - 7
    let old = ProcessCounters(raw)
    raw.ri_user_time += 2
    raw.ri_system_time += 9
    raw.ri_diskio_bytesread = 1
    raw.ri_energy_nj = UInt64.max
    let next = ProcessCounters(raw)
    #expect(next.delta(\.cpuTicks, since: old).value == 11)
    #expect(next.delta(\.nanojoules, since: old).value == 7)
    #expect(next.delta(\.read, since: old).availability == .temporarilyUnavailable)
    #expect(next.delta(\.written, since: old).value == 0)
    #expect(next.delta(\.written, since: nil).availability == .temporarilyUnavailable)
}
