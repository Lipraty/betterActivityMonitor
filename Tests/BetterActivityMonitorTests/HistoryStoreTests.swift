import Foundation
import SQLite3
import Testing
@testable import BetterActivityMonitor

@Suite("SQLite usage history")
struct HistoryStoreTests {
    @Test("Multiple ticks, missing observations, and full-width byte totals survive restart")
    func restartAndAccumulate() throws {
        try withTemporaryDatabase { url in
            let firstSeen = Date(timeIntervalSince1970: 1_700_000_000)
            let secondSeen = firstSeen.addingTimeInterval(1)
            let thirdSeen = firstSeen.addingTimeInterval(2)
            let originalSince: Date

            do {
                let store = try HistoryStore(url: url)
                originalSince = store.since
                store.record(UsageDelta(key: "app", name: "First", path: "/Applications/First.app", isApp: true,
                                        cpuSeconds: .available(0), readBytes: .unavailable(.unsupported),
                                        writeBytes: .available(0), seen: firstSeen))
                store.record(UsageDelta(key: "app", name: "Second", path: nil, isApp: true,
                                        cpuSeconds: .unavailable(.temporarilyUnavailable),
                                        readBytes: .available(UInt64.max - 100),
                                        writeBytes: .unavailable(.permissionDenied), seen: secondSeen))
                store.record(UsageDelta(key: "app", name: "Latest", path: "/Applications/Latest.app", isApp: true,
                                        cpuSeconds: .available(1.75), readBytes: .available(100),
                                        writeBytes: .available(7), seen: thirdSeen))
                store.record(UsageDelta(key: "missing", name: "Missing", path: nil, isApp: false,
                                        cpuSeconds: .unavailable(.unsupported),
                                        readBytes: .unavailable(.permissionDenied),
                                        writeBytes: .unavailable(.unsupported), seen: firstSeen))
                store.record(UsageDelta(key: "missing", name: "Missing", path: nil, isApp: false,
                                        cpuSeconds: .unavailable(.temporarilyUnavailable),
                                        readBytes: .unavailable(.notApplicable),
                                        writeBytes: .unavailable(.collectionFailed), seen: secondSeen))
                store.record(UsageDelta(key: "zero", name: "Zero", path: nil, isApp: false,
                                        cpuSeconds: .available(0), readBytes: .available(0),
                                        writeBytes: .available(0), seen: firstSeen))

                let buffered = try store.snapshot()
                let app = try #require(buffered.first { $0.key == "app" })
                #expect(app.cpuSeconds.value == 1.75)
                #expect(app.readBytes.value == UInt64.max)
                #expect(app.writeBytes.value == 7)
                #expect(app.cpuUnavailableCount == 1)
                #expect(app.readUnavailableCount == 1)
                #expect(app.writeUnavailableCount == 1)
                #expect(app.name == "Latest")
                #expect(app.path == "/Applications/Latest.app")
                #expect(app.seen == thirdSeen)
                try store.flush()
                try store.flush()
            }

            do {
                let store = try HistoryStore(url: url)
                #expect(abs(store.since.timeIntervalSince(originalSince)) < 0.000_001)
                let saved = try store.snapshot()
                #expect(saved.count == 3)
                let app = try #require(saved.first { $0.key == "app" })
                #expect(app.cpuSeconds.value == 1.75)
                #expect(app.readBytes.value == UInt64.max)
                #expect(app.writeBytes.value == 7)
                #expect(app.cpuUnavailableCount == 1)
                #expect(app.readUnavailableCount == 1)
                #expect(app.writeUnavailableCount == 1)
                #expect(app.name == "Latest")
                #expect(app.path == "/Applications/Latest.app")
                #expect(app.isApp)
                #expect(app.seen == thirdSeen)

                let missing = try #require(saved.first { $0.key == "missing" })
                #expect(missing.cpuSeconds.value == nil)
                #expect(missing.cpuSeconds.availability == .temporarilyUnavailable)
                #expect(missing.readBytes.value == nil)
                #expect(missing.readBytes.availability == .notApplicable)
                #expect(missing.writeBytes.value == nil)
                #expect(missing.writeBytes.availability == .collectionFailed)
                #expect(missing.cpuUnavailableCount == 2)
                #expect(missing.readUnavailableCount == 2)
                #expect(missing.writeUnavailableCount == 2)
                let zero = try #require(saved.first { $0.key == "zero" })
                #expect(zero.cpuSeconds.value == 0)
                #expect(zero.readBytes.value == 0)
                #expect(zero.writeBytes.value == 0)
                #expect(zero.cpuUnavailableCount == 0)
                #expect(zero.readUnavailableCount == 0)
                #expect(zero.writeUnavailableCount == 0)

                store.record(UsageDelta(key: "app", name: "Older metadata", path: nil, isApp: false,
                                        cpuSeconds: .available(2.25), readBytes: .unavailable(.notApplicable),
                                        writeBytes: .available(5), seen: firstSeen))
                try store.flush()
            }

            let store = try HistoryStore(url: url)
            let saved = try store.snapshot()
            let app = try #require(saved.first { $0.key == "app" })
            #expect(app.cpuSeconds.value == 4)
            #expect(app.readBytes.value == UInt64.max)
            #expect(app.writeBytes.value == 12)
            #expect(app.readUnavailableCount == 2)
            #expect(app.name == "Latest")
            #expect(app.path == "/Applications/Latest.app")
            #expect(app.isApp)
            #expect(app.seen == thirdSeen)
        }
    }

    @Test("Clear drops committed and buffered history and persists a new start date")
    func clearAndRestart() throws {
        try withTemporaryDatabase { url in
            let clearedSince: Date
            do {
                let store = try HistoryStore(url: url)
                store.record(sample(key: "committed", cpu: 1))
                try store.flush()
                store.record(sample(key: "pending", cpu: 2))
                let before = Date()
                try store.clear()
                let after = Date()
                clearedSince = store.since
                #expect(clearedSince >= before)
                #expect(clearedSince <= after)
                #expect(try store.snapshot().isEmpty)
                try store.flush()
            }
            let store = try HistoryStore(url: url)
            #expect(try store.snapshot().isEmpty)
            #expect(abs(store.since.timeIntervalSince(clearedSince)) < 0.000_001)
            store.record(sample(key: "after-clear", cpu: 3))
            try store.flush()
            let rows = try store.snapshot()
            #expect(rows.count == 1)
            #expect(rows.first?.key == "after-clear")
        }
    }

    @Test("A failed transaction preserves committed rows, buffered deltas, and the start date")
    func failedClearRollsBack() throws {
        try withTemporaryDatabase { url in
            let store = try HistoryStore(url: url)
            let start = store.since
            store.record(sample(key: "committed", cpu: 1))
            try store.flush()
            store.record(sample(key: "pending", cpu: 2))

            var rawConnection: OpaquePointer?
            let status = sqlite3_open_v2(url.path, &rawConnection, SQLITE_OPEN_READWRITE, nil)
            defer { if let rawConnection { _ = sqlite3_close_v2(rawConnection) } }
            try #require(status == SQLITE_OK)
            let connection = try #require(rawConnection)
            try #require(sqlite3_exec(connection, """
                CREATE TRIGGER reject_clear BEFORE UPDATE ON bam_history_metadata
                BEGIN SELECT RAISE(ABORT, 'injected clear failure'); END
                """, nil, nil, nil) == SQLITE_OK)

            #expect(throws: HistoryStoreError.self) { try store.clear() }
            #expect(store.since == start)
            #expect(try store.snapshot().count == 2)
            try #require(sqlite3_exec(connection, "DROP TRIGGER reject_clear", nil, nil, nil) == SQLITE_OK)

            do {
                let fromDisk = try HistoryStore(url: url)
                let rows = try fromDisk.snapshot()
                #expect(rows.count == 1)
                #expect(rows.first?.key == "committed")
                #expect(abs(fromDisk.since.timeIntervalSince(start)) < 0.000_001)
            }
            try store.flush()
            let reopened = try HistoryStore(url: url)
            let rows = try reopened.snapshot()
            #expect(rows.count == 2)
            #expect(rows.contains { $0.key == "committed" && $0.cpuSeconds.value == 1 })
            #expect(rows.contains { $0.key == "pending" && $0.cpuSeconds.value == 2 })
        }
    }

    @Test("A failed batch rolls back every row and remains retryable")
    func failedFlushRollsBackAndCanRetry() throws {
        try withTemporaryDatabase { url in
            let store = try HistoryStore(url: url)
            store.record(sample(key: "first", cpu: 1))
            store.record(sample(key: "second", cpu: 2))

            var rawConnection: OpaquePointer?
            let status = sqlite3_open_v2(url.path, &rawConnection, SQLITE_OPEN_READWRITE, nil)
            defer { if let rawConnection { _ = sqlite3_close_v2(rawConnection) } }
            try #require(status == SQLITE_OK)
            let connection = try #require(rawConnection)
            try #require(sqlite3_exec(connection, """
                CREATE TABLE test_insert_counter (n INTEGER NOT NULL);
                INSERT INTO test_insert_counter VALUES (0);
                CREATE TRIGGER reject_second_insert BEFORE INSERT ON bam_history_items
                BEGIN
                    UPDATE test_insert_counter SET n = n + 1;
                    SELECT CASE WHEN (SELECT n FROM test_insert_counter) = 2
                        THEN RAISE(ABORT, 'injected batch failure') END;
                END;
                """, nil, nil, nil) == SQLITE_OK)

            #expect(throws: HistoryStoreError.self) { try store.flush() }
            #expect(try store.snapshot().count == 2)
            do {
                let fromDisk = try HistoryStore(url: url)
                #expect(try fromDisk.snapshot().isEmpty)
            }
            try #require(sqlite3_exec(connection, """
                DROP TRIGGER reject_second_insert;
                DROP TABLE test_insert_counter;
                """, nil, nil, nil) == SQLITE_OK)
            try store.flush()
            let reopened = try HistoryStore(url: url)
            let rows = try reopened.snapshot()
            #expect(rows.count == 2)
            #expect(rows.contains { $0.key == "first" && $0.cpuSeconds.value == 1 })
            #expect(rows.contains { $0.key == "second" && $0.cpuSeconds.value == 2 })
        }
    }

    @Test("Unrepresentable totals remain unavailable across a restart")
    func overflowDoesNotWrapOrBecomeZero() throws {
        try withTemporaryDatabase { url in
            do {
                let store = try HistoryStore(url: url)
                let seen = Date(timeIntervalSince1970: 1_700_000_000)
                store.record(UsageDelta(key: "overflow", name: "Overflow", path: nil, isApp: false,
                                        cpuSeconds: .available(Double.greatestFiniteMagnitude),
                                        readBytes: .available(UInt64.max), writeBytes: .available(0), seen: seen))
                store.record(UsageDelta(key: "overflow", name: "Overflow", path: nil, isApp: false,
                                        cpuSeconds: .available(Double.greatestFiniteMagnitude),
                                        readBytes: .available(1), writeBytes: .available(0), seen: seen))
                try store.flush()
            }
            let store = try HistoryStore(url: url)
            let rows = try store.snapshot()
            let row = try #require(rows.first)
            #expect(row.cpuSeconds.value == nil)
            #expect(row.cpuSeconds.availability == .collectionFailed)
            #expect(row.readBytes.value == nil)
            #expect(row.readBytes.availability == .collectionFailed)
            #expect(row.cpuUnavailableCount == 0)
            #expect(row.readUnavailableCount == 0)
            #expect(row.writeBytes.value == 0)
        }
    }

    @Test("Database enables WAL mode and Monitor retries initialization after transient failure")
    func walModeAndMonitorRetry() async throws {
        try withTemporaryDatabase { url in
            _ = try HistoryStore(url: url)
            var raw: OpaquePointer?
            try #require(sqlite3_open_v2(url.path, &raw, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
            defer { if let raw { _ = sqlite3_close_v2(raw) } }
            var stmt: OpaquePointer?
            try #require(sqlite3_prepare_v2(raw, "PRAGMA journal_mode", -1, &stmt, nil) == SQLITE_OK)
            defer { if let stmt { _ = sqlite3_finalize(stmt) } }
            try #require(sqlite3_step(stmt) == SQLITE_ROW)
            let mode = String(cString: sqlite3_column_text(stmt, 0)).lowercased()
            #expect(mode == "wal")
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BetterActivityMonitor-RetryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Place a regular file where the database parent directory would be created to force an initial open error.
        let blocker = root.appendingPathComponent("blocked")
        try Data("x".utf8).write(to: blocker)
        let dbURL = blocker.appendingPathComponent("history.db")
        let monitor = Monitor(historyURL: dbURL, historyRetrySeconds: 0)

        let first = try await monitor.sample(page: .processes, interval: 1, reset: true)
        #expect(first.historyError != nil)
        #expect(first.since == nil)

        try FileManager.default.removeItem(at: blocker)
        let second = try await monitor.sample(page: .processes, interval: 1, reset: false)
        #expect(second.historyError == nil)
        #expect(second.since != nil)
    }
}

private func sample(key: String, cpu: Double) -> UsageDelta {
    UsageDelta(key: key, name: key, path: nil, isApp: true,
               cpuSeconds: .available(cpu), readBytes: .available(0), writeBytes: .available(0),
               seen: Date(timeIntervalSince1970: 1_700_000_000))
}

private func withTemporaryDatabase(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("BetterActivityMonitor-HistoryTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory.appendingPathComponent("history.sqlite"))
}
