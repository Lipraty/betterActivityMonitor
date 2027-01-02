import Darwin
import Foundation

enum Page: Int, CaseIterable, Sendable {
    case processes, performance, history, startup, users, details, services, settings

    var usesActivityTable: Bool { self != .settings && self != .performance }
    var processList: Bool { self == .processes || self == .details || self == .users }
}

func monotonicSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
}

struct Snapshot: Sendable {
    let time: Double
    let gap: Bool
    let system: SystemSample
    let processes: [ProcessSample]
    let sessions: [String: [String]]
    var history: [HistoryItem]
    let since: Date?
    let historyError: String?
    let sampleMilliseconds: Double
}

/// A single writer owns the old counters and SQLite connection. No timer or UI callback does I/O.
actor Monitor {
    private let historyRetrySeconds: Double
    private lazy var system = SystemSampler()
    private lazy var processes = ProcessSampler()
    private var previousTime: Double?
    private var lastFlush = 0.0
    private var lastHistoryOpenAttempt: Double?
    private var history: HistoryStore?
    private var historyError: String?
    private let historyURL: URL?

    init(historyURL: URL? = nil, historyRetrySeconds: Double = 30.0) {
        self.historyURL = historyURL
        self.historyRetrySeconds = historyRetrySeconds
    }

    private func openHistory() throws -> HistoryStore {
        let url = historyURL ?? URL.applicationSupportDirectory
            .appending(path: "BetterActivityMonitor", directoryHint: .isDirectory).appending(path: "app_history.db")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try HistoryStore(url: url)
    }

    static func elapsed(from previous: Double?, to time: Double, interval: Double) -> Double? {
        guard let previous else { return nil }
        let elapsed = time - previous
        return elapsed > 0 && elapsed <= max(15, interval * 3) ? elapsed : nil
    }

    func sample(page: Page, interval: Double, reset: Bool) throws -> Snapshot {
        let start = monotonicSeconds()
        let elapsed = reset ? nil : Self.elapsed(from: previousTime, to: start, interval: interval)
        if history == nil, lastHistoryOpenAttempt.map({ start - $0 >= historyRetrySeconds }) ?? true {
            lastHistoryOpenAttempt = start
            do {
                history = try openHistory()
                historyError = nil
                lastHistoryOpenAttempt = nil
                lastFlush = start
            } catch {
                historyError = error.localizedDescription
            }
        }
        let rows = try processes.sample(elapsed: elapsed, details: page == .details, record: history?.record)
        let stats = system.sample(elapsed: elapsed, refreshWiFi: page == .performance, refreshThermals: page == .performance)
        previousTime = start
        var items: [HistoryItem] = []
        if let history {
            do {
                if start - lastFlush >= 60 {
                    lastFlush = start
                    try history.flush()
                    historyError = nil
                }
                if page == .history { items = try history.snapshot() }
            } catch { historyError = error.localizedDescription }
        }
        return Snapshot(
            time: start, gap: elapsed == nil, system: stats, processes: rows,
            sessions: page == .users ? processes.loginSessions() : [:], history: items,
            since: history?.since, historyError: historyError, sampleMilliseconds: (monotonicSeconds() - start) * 1000
        )
    }

    func historyItems() throws -> [HistoryItem] { try history?.snapshot() ?? [] }

    func threads(for id: ProcessID) -> Metric<Int32> { processes.threads(for: id) }

    func clearHistory() throws {
        try history?.clear()
        previousTime = nil
    }

    func finish() throws { try history?.flush() }
}

/// Keeps at most a minute at the fastest refresh speed, and no process rows or history records.
@MainActor final class Timeline {
    struct Frame {
        let time: Double
        let sample: SystemSample
        let gap: Bool
    }
    private var frames = [Frame?](repeating: nil, count: 121)
    private var next = 0
    private(set) var count = 0
    private(set) var now = 0.0

    func append(_ snapshot: Snapshot) {
        now = snapshot.time
        frames[next] = Frame(time: now, sample: snapshot.system, gap: snapshot.gap)
        next = (next + 1) % frames.count
        count = min(count + 1, frames.count)
        while count > 0, now - self[0].time > 60 { count -= 1 }
    }

    subscript(index: Int) -> Frame {
        precondition(index >= 0 && index < count)
        return frames[(next + frames.count - count + index) % frames.count]!
    }
}
