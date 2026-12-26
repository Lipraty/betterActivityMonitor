import AppKit

@main enum Application {
    @MainActor static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.first == "--benchmark" {
            let count = arguments.dropFirst().first.flatMap(Int.init) ?? 50
            guard (1...10_000).contains(count) else {
                print("Usage: BetterActivityMonitor --benchmark [1...10000]")
                exit(2)
            }
            do { try benchmark(count: count) } catch { print(error.localizedDescription); exit(1) }
            return
        }
        let application = NSApplication.shared
        let delegate = ApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }

    /// Exercise the production fast path, including history accumulation, without touching the user's database.
    private static func benchmark(count: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try HistoryStore(url: directory.appending(path: "benchmark.db"))
        let system = SystemSampler()
        let processes = ProcessSampler()
        var previous: Double?
        var timings: [Double] = []
        var rowCount = 0
        for tick in 0..<(count + 5) {
            try autoreleasepool {
                let start = monotonicSeconds()
                let elapsed = previous.map { start - $0 }
                let rows = try processes.sample(elapsed: elapsed, details: false, record: history.record)
                _ = system.sample(elapsed: elapsed)
                previous = start
                rowCount = rows.count
                if tick >= 5 { timings.append((monotonicSeconds() - start) * 1000) }
            }
            usleep(10_000)
        }
        timings.sort()
        let footprint = processUsage(getpid()).value.map { Format.bytes($0.ri_phys_footprint) } ?? "—"
        print("\(rowCount) processes, \(count) samples · p50 \(Format.decimal(timings[count / 2])) ms · p95 \(Format.decimal(timings[count * 95 / 100])) ms · footprint \(footprint)")
    }
}

@MainActor private final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    private var controller: MonitorWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = MonitorWindow()
        controller?.start()
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        Task {
            do { try await controller.stop() }
            catch { NSAlert(error: error).runModal() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
