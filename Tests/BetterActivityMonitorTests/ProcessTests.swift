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
    raw.ri_diskio_bytesread = 100
    let old = ProcessCounters(raw)
    raw.ri_diskio_bytesread = 1
    let next = ProcessCounters(raw)
    #expect(next.delta(\.read, since: old).availability == .temporarilyUnavailable)
    #expect(next.delta(\.written, since: old).value == 0)
    #expect(next.delta(\.written, since: nil).availability == .temporarilyUnavailable)
}

@Test func processStartNanosecondsGuardsNegativesAndOverflow() {
    #expect(processStartNanoseconds(sec: 1_700_000_000, usec: 123_456) == 1_700_000_000_123_456_000)
    #expect(processStartNanoseconds(sec: -1, usec: 0) == 0)
    #expect(processStartNanoseconds(sec: 10, usec: -5) == 0)
    #expect(processStartNanoseconds(sec: Int64.max, usec: 0) == 0)
}

@Test @MainActor func groupTotalsIgnoreWarmupChildButPreservePermissionDenied() {
    let account = Account(50_002)
    func sample(_ pid: pid_t, cpu: Metric<Double>, mem: Metric<UInt64>) -> ProcessSample {
        let id = ProcessID(pid: pid, startNS: 1, image: nil)
        let meta = ProcessMetadata(id: id, account: account, command: "worker",
                                   path: .available("/Applications/App.app/Contents/MacOS/worker"), translated: false)
        let usage = ResourceUsage(cpu: cpu, memory: mem, readRate: .available(0), writeRate: .available(0), power: .available(0))
        return ProcessSample(metadata: meta, parent: 1, status: SRUN, nice: 0, usage: usage,
                             cpuTime: .available(1), resident: mem, threads: .available(1), files: .available(1))
    }

    let warming = ProcessGroup(id: .family(.apps, "app"), name: "App", children: [
        sample(1, cpu: .available(12.5), mem: .available(100)),
        sample(2, cpu: .unavailable(.temporarilyUnavailable), mem: .available(50)),
    ])
    #expect(warming.usage.cpu.value == 12.5)
    #expect(warming.usage.memory.value == 150)

    let allWarming = ProcessGroup(id: .family(.apps, "app"), name: "App", children: [
        sample(1, cpu: .unavailable(.temporarilyUnavailable), mem: .available(100)),
    ])
    #expect(allWarming.usage.cpu.availability == .temporarilyUnavailable)

    let protected = ProcessGroup(id: .family(.apps, "app"), name: "App", children: [
        sample(1, cpu: .available(12.5), mem: .available(100)),
        sample(2, cpu: .unavailable(.permissionDenied), mem: .unavailable(.permissionDenied)),
    ])
    #expect(protected.usage.cpu.availability == .permissionDenied)
    #expect(protected.usage.memory.availability == .permissionDenied)
}

@Test @MainActor func formattingSupportsTiBAndPerCoreCPUScale() {
    #expect(Format.size(-10) == "0 B")
    #expect(Format.size(1_099_511_627_776 * 1.5) == "1.5 TiB")
    let prefs = Preferences.shared
    let saved = prefs[.cpuPerCore]
    defer { prefs[.cpuPerCore] = saved }
    prefs[.cpuPerCore] = 0
    #expect(Format.processCPU(10.0, cores: 30) == "10.0%")
    prefs[.cpuPerCore] = 1
    #expect(Format.processCPU(10.0, cores: 30) == "300.0%")
}
