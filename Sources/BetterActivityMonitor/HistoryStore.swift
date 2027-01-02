import Foundation
import SQLite3

/// A caller-supplied per-bundle or per-executable delta, never a command line.
struct UsageDelta: Sendable {
    let key: String
    let name: String
    let path: String?
    let isApp: Bool
    let cpuSeconds: Metric<Double>
    let readBytes: Metric<UInt64>
    let writeBytes: Metric<UInt64>
    let seen: Date
}

/// Totals cover the available observations only. The unavailable counts identify
/// gaps even when a total is available; zero is an observation, not a gap.
/// With no available observations the most recently recorded missing reason is
/// retained. Unrepresentable totals become unavailable rather than wrapping.
struct HistoryItem: Sendable {
    let key: String
    let name: String
    let path: String?
    let isApp: Bool
    let cpuSeconds: Metric<Double>
    let readBytes: Metric<UInt64>
    let writeBytes: Metric<UInt64>
    let seen: Date
    let cpuUnavailableCount: UInt64
    let readUnavailableCount: UInt64
    let writeUnavailableCount: UInt64
}

struct HistoryStoreError: Error, LocalizedError, Sendable {
    let code: Int32
    let message: String

    var errorDescription: String? { "History database error \(code): \(message)" }
}

/// One owner serializes access to one database. Recording only changes memory;
/// the owner schedules flushes and explicitly flushes on shutdown.
final class HistoryStore {
    private let database: HistoryDatabase
    private var entries: [String: HistoryEntry] = [:]
    private var dirtyKeys: Set<String> = []
    private(set) var since: Date

    init(url: URL) throws {
        database = try HistoryDatabase(url: url)
        since = Date()
        try initializeSchema()
        since = try readSince()
        entries = try readEntries()
    }

    func record(_ delta: UsageDelta) {
        if var entry = entries[delta.key] {
            entry.append(delta)
            entries[delta.key] = entry
        } else {
            entries[delta.key] = HistoryEntry(delta)
        }
        dirtyKeys.insert(delta.key)
    }

    /// Writes each changed key once, atomically. Failed writes remain dirty.
    func flush() throws {
        guard !dirtyKeys.isEmpty else { return }
        try database.transaction {
            let statement = try database.prepare("""
                INSERT INTO bam_history_items (
                    item_key, name, path, is_app, seen,
                    cpu_total, cpu_state, cpu_missing,
                    read_total, read_state, read_missing,
                    write_total, write_state, write_missing
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(item_key) DO UPDATE SET
                    name = excluded.name, path = excluded.path,
                    is_app = excluded.is_app, seen = excluded.seen,
                    cpu_total = excluded.cpu_total, cpu_state = excluded.cpu_state,
                    cpu_missing = excluded.cpu_missing,
                    read_total = excluded.read_total, read_state = excluded.read_state,
                    read_missing = excluded.read_missing,
                    write_total = excluded.write_total, write_state = excluded.write_state,
                    write_missing = excluded.write_missing
                """)
            for key in dirtyKeys {
                // A key is dirty only while its in-memory entry exists.
                let entry = entries[key]!
                try statement.bind(entry.key, at: 1)
                try statement.bind(entry.name, at: 2)
                try statement.bind(entry.path, at: 3)
                try statement.bind(Int32(entry.isApp ? 1 : 0), at: 4)
                try statement.bind(entry.seen.timeIntervalSince1970, at: 5)
                try statement.bind(entry.cpu.value, at: 6)
                try statement.bind(entry.cpu.storageState, at: 7)
                try statement.bind(String(entry.cpu.unavailableCount), at: 8)
                try statement.bind(entry.read.value.map { String($0) }, at: 9)
                try statement.bind(entry.read.storageState, at: 10)
                try statement.bind(String(entry.read.unavailableCount), at: 11)
                try statement.bind(entry.write.value.map { String($0) }, at: 12)
                try statement.bind(entry.write.storageState, at: 13)
                try statement.bind(String(entry.write.unavailableCount), at: 14)
                try statement.finish()
                try statement.reset()
            }
        }
        dirtyKeys.removeAll(keepingCapacity: true)
    }

    /// Includes all buffered records without querying the database.
    func snapshot() throws -> [HistoryItem] {
        entries.values.map(\.item)
    }

    /// Clears persisted and buffered data together; failures leave both intact.
    func clear() throws {
        let newSince = Date()
        try database.transaction {
            try database.execute("DELETE FROM bam_history_items")
            let statement = try database.prepare("UPDATE bam_history_metadata SET since = ? WHERE id = 1")
            try statement.bind(newSince.timeIntervalSince1970, at: 1)
            try statement.finish()
            guard sqlite3_changes(database.handle) == 1 else {
                throw database.corrupt("Missing history tracking metadata")
            }
        }
        entries.removeAll()
        dirtyKeys.removeAll()
        since = newSince
    }

    private func initializeSchema() throws {
        try database.transaction {
            let query = try database.prepare("""
                SELECT count(*) FROM sqlite_master
                WHERE type = 'table' AND name IN ('bam_history_metadata', 'bam_history_items')
                """)
            guard try query.step() else { throw database.corrupt("Cannot inspect history schema") }
            let tableCount = try query.integer(at: 0)
            try query.finish()
            switch tableCount {
            case 0:
                try database.execute("""
                    CREATE TABLE bam_history_metadata (
                        id INTEGER PRIMARY KEY CHECK (id = 1),
                        since REAL NOT NULL
                    )
                    """)
                // SQLite integers are signed; decimal text preserves the full UInt64 range.
                try database.execute("""
                    CREATE TABLE bam_history_items (
                        item_key TEXT PRIMARY KEY NOT NULL,
                        name TEXT NOT NULL,
                        path TEXT,
                        is_app INTEGER NOT NULL CHECK (is_app IN (0, 1)),
                        seen REAL NOT NULL,
                        cpu_total REAL,
                        cpu_state INTEGER NOT NULL,
                        cpu_missing TEXT NOT NULL,
                        read_total TEXT,
                        read_state INTEGER NOT NULL,
                        read_missing TEXT NOT NULL,
                        write_total TEXT,
                        write_state INTEGER NOT NULL,
                        write_missing TEXT NOT NULL
                    ) WITHOUT ROWID
                    """)
                let insert = try database.prepare("INSERT INTO bam_history_metadata (id, since) VALUES (1, ?)")
                try insert.bind(since.timeIntervalSince1970, at: 1)
                try insert.finish()
            case 2:
                break
            default:
                throw database.corrupt("Incomplete history schema")
            }
        }
    }

    private func readSince() throws -> Date {
        let query = try database.prepare("SELECT since FROM bam_history_metadata WHERE id = 1")
        guard try query.step() else { throw database.corrupt("Missing history tracking metadata") }
        let timestamp = try query.real(at: 0)
        try query.finish()
        return Date(timeIntervalSince1970: timestamp)
    }

    private func readEntries() throws -> [String: HistoryEntry] {
        let query = try database.prepare("""
            SELECT item_key, name, path, is_app, seen,
                   cpu_total, cpu_state, cpu_missing,
                   read_total, read_state, read_missing,
                   write_total, write_state, write_missing
            FROM bam_history_items
            """)
        var result: [String: HistoryEntry] = [:]
        while try query.step() {
            let key = try query.text(at: 0)
            let appFlag = try query.integer(at: 3)
            guard appFlag == 0 || appFlag == 1 else { throw database.corrupt("Invalid app flag") }
            let entry = HistoryEntry(
                key: key,
                name: try query.text(at: 1),
                path: try query.optionalText(at: 2),
                isApp: appFlag == 1,
                seen: Date(timeIntervalSince1970: try query.real(at: 4)),
                cpu: try query.aggregate(value: 5, state: 6, count: 7) { try $0.real(at: $1) },
                read: try query.aggregate(value: 8, state: 9, count: 10) { try $0.unsigned(at: $1) },
                write: try query.aggregate(value: 11, state: 12, count: 13) { try $0.unsigned(at: $1) }
            )
            guard result.updateValue(entry, forKey: key) == nil else {
                throw database.corrupt("Duplicate equivalent history keys")
            }
        }
        return result
    }
}

private struct HistoryEntry {
    let key: String
    var name: String
    var path: String?
    var isApp: Bool
    var seen: Date
    var cpu: HistoryAggregate<Double>
    var read: HistoryAggregate<UInt64>
    var write: HistoryAggregate<UInt64>

    init(_ delta: UsageDelta) {
        key = delta.key
        name = delta.name
        path = delta.path
        isApp = delta.isApp
        seen = delta.seen
        cpu = HistoryAggregate(delta.cpuSeconds, combining: addCPU)
        read = HistoryAggregate(delta.readBytes, combining: addBytes)
        write = HistoryAggregate(delta.writeBytes, combining: addBytes)
    }

    init(key: String, name: String, path: String?, isApp: Bool, seen: Date,
         cpu: HistoryAggregate<Double>, read: HistoryAggregate<UInt64>, write: HistoryAggregate<UInt64>) {
        self.key = key
        self.name = name
        self.path = path
        self.isApp = isApp
        self.seen = seen
        self.cpu = cpu
        self.read = read
        self.write = write
    }

    mutating func append(_ delta: UsageDelta) {
        if delta.seen >= seen {
            name = delta.name
            path = delta.path
            isApp = delta.isApp
            seen = delta.seen
        }
        cpu.append(delta.cpuSeconds, combining: addCPU)
        read.append(delta.readBytes, combining: addBytes)
        write.append(delta.writeBytes, combining: addBytes)
    }

    var item: HistoryItem {
        HistoryItem(key: key, name: name, path: path, isApp: isApp,
                    cpuSeconds: cpu.metric, readBytes: read.metric, writeBytes: write.metric,
                    seen: seen, cpuUnavailableCount: cpu.unavailableCount,
                    readUnavailableCount: read.unavailableCount,
                    writeUnavailableCount: write.unavailableCount)
    }
}

private func addCPU(_ previous: Double?, _ next: Double) -> Double? {
    let sum = (previous ?? 0) + next
    return sum.isFinite ? sum : nil
}

private func addBytes(_ previous: UInt64?, _ next: UInt64) -> UInt64? {
    let (sum, overflow) = (previous ?? 0).addingReportingOverflow(next)
    return overflow ? nil : sum
}

private struct HistoryAggregate<Value: Sendable> {
    enum State {
        case value(Value)
        case missing(MetricAvailability)
        case overflow
    }

    var state: State
    var unavailableCount: UInt64

    init(_ sample: Metric<Value>, combining: (Value?, Value) -> Value?) {
        if let value = sample.value {
            state = combining(nil, value).map(State.value) ?? .overflow
            unavailableCount = 0
        } else {
            state = .missing(sample.availability)
            unavailableCount = 1
        }
    }

    init(state: State, unavailableCount: UInt64) {
        self.state = state
        self.unavailableCount = unavailableCount
    }

    mutating func append(_ sample: Metric<Value>, combining: (Value?, Value) -> Value?) {
        if let value = sample.value {
            switch state {
            case .value(let previous):
                state = combining(previous, value).map(State.value) ?? .overflow
            case .missing:
                state = combining(nil, value).map(State.value) ?? .overflow
            case .overflow:
                break
            }
        } else {
            unavailableCount += 1
            if case .missing = state { state = .missing(sample.availability) }
        }
    }

    var value: Value? {
        if case .value(let value) = state { return value }
        return nil
    }

    var metric: Metric<Value> {
        switch state {
        case .value(let value): .available(value)
        case .missing(let reason): .unavailable(reason)
        case .overflow: .unavailable(.collectionFailed)
        }
    }

    // These explicit codes are part of the on-disk format.
    var storageState: Int32 {
        switch state {
        case .value: 0
        case .missing(.unsupported): 1
        case .missing(.permissionDenied): 2
        case .missing(.temporarilyUnavailable): 3
        case .missing(.notApplicable): 4
        case .missing(.collectionFailed): 5
        case .overflow: 6
        case .missing(.available): preconditionFailure("Available is not a missing metric")
        }
    }
}

private final class HistoryDatabase {
    let handle: OpaquePointer

    init(url: URL) throws {
        guard url.isFileURL else {
            throw HistoryStoreError(code: SQLITE_MISUSE, message: "History database URL must be a file URL")
        }
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard result == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open history database"
            if let connection { _ = sqlite3_close_v2(connection) }
            throw HistoryStoreError(code: result, message: message)
        }
        handle = connection
        _ = sqlite3_busy_timeout(connection, 2_000)
        _ = sqlite3_exec(connection, "PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;", nil, nil, nil)
    }

    deinit { _ = sqlite3_close_v2(handle) }

    func error(_ code: Int32) -> HistoryStoreError {
        HistoryStoreError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }

    func corrupt(_ message: String) -> HistoryStoreError {
        HistoryStoreError(code: SQLITE_CORRUPT, message: message)
    }

    func prepare(_ sql: String) throws -> HistoryStatement {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            if let statement { _ = sqlite3_finalize(statement) }
            throw error(result)
        }
        return HistoryStatement(database: self, handle: statement)
    }

    func execute(_ sql: String) throws {
        let statement = try prepare(sql)
        try statement.finish()
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            let original = error
            if sqlite3_get_autocommit(handle) == 0 {
                do {
                    try execute("ROLLBACK")
                } catch {
                    throw HistoryStoreError(code: sqlite3_errcode(handle),
                                            message: "\(original); rollback failed: \(error)")
                }
            }
            throw original
        }
    }
}

private final class HistoryStatement {
    private let database: HistoryDatabase
    private let handle: OpaquePointer

    init(database: HistoryDatabase, handle: OpaquePointer) {
        self.database = database
        self.handle = handle
    }

    deinit { _ = sqlite3_finalize(handle) }

    func bind(_ value: String?, at index: Int32) throws {
        let result: Int32
        if let value {
            result = value.withCString { text in
                sqlite3_bind_text64(handle, index, text, UInt64(value.utf8.count),
                                    unsafeBitCast(-1, to: sqlite3_destructor_type.self), UInt8(SQLITE_UTF8))
            }
        } else {
            result = sqlite3_bind_null(handle, index)
        }
        guard result == SQLITE_OK else { throw database.error(result) }
    }

    func bind(_ value: Int32, at index: Int32) throws {
        let result = sqlite3_bind_int(handle, index, value)
        guard result == SQLITE_OK else { throw database.error(result) }
    }

    func bind(_ value: Double?, at index: Int32) throws {
        let result = value.map { sqlite3_bind_double(handle, index, $0) } ?? sqlite3_bind_null(handle, index)
        guard result == SQLITE_OK else { throw database.error(result) }
    }

    func step() throws -> Bool {
        let result = sqlite3_step(handle)
        switch result {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw database.error(result)
        }
    }

    func finish() throws {
        guard try !step() else { throw database.corrupt("Unexpected history query result") }
    }

    func reset() throws {
        let result = sqlite3_reset(handle)
        guard result == SQLITE_OK else { throw database.error(result) }
        let cleared = sqlite3_clear_bindings(handle)
        guard cleared == SQLITE_OK else { throw database.error(cleared) }
    }

    func integer(at index: Int32) throws -> Int64 {
        guard sqlite3_column_type(handle, index) == SQLITE_INTEGER else {
            throw database.corrupt("Invalid integer in history database")
        }
        return sqlite3_column_int64(handle, index)
    }

    func real(at index: Int32) throws -> Double {
        let type = sqlite3_column_type(handle, index)
        guard type == SQLITE_FLOAT || type == SQLITE_INTEGER else {
            throw database.corrupt("Invalid number in history database")
        }
        let value = sqlite3_column_double(handle, index)
        guard value.isFinite else { throw database.corrupt("Non-finite number in history database") }
        return value
    }

    func text(at index: Int32) throws -> String {
        guard sqlite3_column_type(handle, index) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(handle, index) else {
            throw database.corrupt("Invalid text in history database")
        }
        let bytes = UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(handle, index)))
        guard let value = String(bytes: bytes, encoding: .utf8) else {
            throw database.corrupt("Invalid UTF-8 in history database")
        }
        return value
    }

    func optionalText(at index: Int32) throws -> String? {
        if sqlite3_column_type(handle, index) == SQLITE_NULL { return nil }
        return try text(at: index)
    }

    func unsigned(at index: Int32) throws -> UInt64 {
        guard let value = UInt64(try text(at: index)) else {
            throw database.corrupt("Invalid unsigned total in history database")
        }
        return value
    }

    func aggregate<Value: Sendable>(value valueIndex: Int32, state stateIndex: Int32, count countIndex: Int32,
                                    read: (HistoryStatement, Int32) throws -> Value) throws -> HistoryAggregate<Value> {
        let stateCode = try integer(at: stateIndex)
        let count = try unsigned(at: countIndex)
        let state: HistoryAggregate<Value>.State
        switch stateCode {
        case 0:
            state = .value(try read(self, valueIndex))
        case 1...5:
            guard sqlite3_column_type(handle, valueIndex) == SQLITE_NULL, count > 0 else {
                throw database.corrupt("Invalid missing history total")
            }
            let reason: MetricAvailability
            switch stateCode {
            case 1: reason = .unsupported
            case 2: reason = .permissionDenied
            case 3: reason = .temporarilyUnavailable
            case 4: reason = .notApplicable
            default: reason = .collectionFailed
            }
            state = .missing(reason)
        case 6:
            guard sqlite3_column_type(handle, valueIndex) == SQLITE_NULL else {
                throw database.corrupt("Invalid overflowing history total")
            }
            state = .overflow
        default:
            throw database.corrupt("Invalid history metric state")
        }
        return HistoryAggregate(state: state, unavailableCount: count)
    }
}
