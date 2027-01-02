import AppKit

enum Column: String {
    case name, status, pid, parent, user, cpu, memory, disk, network, read, write, cpuTime, power
    case threads, files, nice, architecture, path, source, publisher, domain, impact, gpu

    @MainActor static func all(for page: Page) -> [Self] {
        switch page {
        case .processes, .users:
            [.name, .status, .cpu, .memory, .disk, .network] +
                (page == .processes && Preferences.shared[.gpuColumn] == 1 ? [.gpu] : []) +
                (page == .processes && Preferences.shared[.powerColumn] == 1 ? [.power] : [])
        case .details: [.name, .pid, .status, .user, .cpu, .memory, .threads, .files, .nice, .architecture, .path, .cpuTime, .read, .write, .power, .parent]
        case .history: [.name, .cpuTime, .network, .disk]
        case .startup: [.name, .publisher, .status, .impact, .source]
        case .services: [.name, .pid, .path, .status, .domain, .source]
        default: []
        }
    }

    @MainActor var title: String {
        switch self {
        case .name: tr("Name", "名称")
        case .pid: "PID"
        case .parent: "PPID"
        case .cpu: "CPU"
        case .memory: tr("Memory", "内存")
        case .disk: tr("Disk", "磁盘")
        case .network: tr("Network", "网络")
        case .user: tr("User", "用户")
        case .status: tr("Status", "状态")
        case .threads: tr("Threads", "线程")
        case .files: tr("Open FDs", "文件描述符")
        case .nice: "Nice"
        case .cpuTime: tr("CPU Time", "CPU 时间")
        case .read: tr("Read", "读取")
        case .write: tr("Written", "写入")
        case .power: tr("Power", "功耗")
        case .architecture: tr("Architecture", "架构")
        case .path: tr("Path", "路径")
        case .gpu: "GPU"
        case .impact: tr("Startup Impact", "启动影响")
        case .source: tr("Source", "来源")
        case .publisher: tr("Organization ID", "组织标识")
        case .domain: tr("Domain", "域")
        }
    }

    var numeric: Bool {
        switch self {
        case .pid, .parent, .cpu, .memory, .disk, .network, .read, .write, .power, .gpu, .cpuTime, .threads, .files, .nice: true
        default: false
        }
    }

    func width(_ page: Page) -> CGFloat {
        switch self {
        case .name: page == .details ? 172 : 200
        case .pid, .parent: 58
        case .nice: 50
        case .cpu, .gpu: page == .details ? 60 : 82
        case .memory: page == .details ? 92 : 104
        case .threads: 64
        case .files: 80
        case .architecture: 92
        case .user: 88
        case .disk, .network, .cpuTime: page == .history ? 164 : 120
        case .read, .write: 112
        case .source: 132
        case .publisher: 154
        case .impact: 128
        case .path: page == .services ? 218 : 246
        case .status: page == .details ? 78 : 108
        case .domain, .power: 94
        }
    }
}

enum RowID: Hashable {
    case section(ProcessTier), family(ProcessTier, String), user(uid_t), process(ProcessID)
    case history(String), startup(URL), service(String)
}

struct ProcessGroup {
    let id: RowID
    let name: String
    let children: [ProcessSample]
    let usage: ResourceUsage
    let sessions: String?

    init(id: RowID, name: String, children: [ProcessSample], sessions: String? = nil) {
        self.id = id
        self.name = name
        self.children = children
        self.sessions = sessions
        // A partial sum would silently present an unreadable child's usage as zero.
        func sum<T: AdditiveArithmetic>(_ key: KeyPath<ResourceUsage, Metric<T>>) -> Metric<T> {
            var total: T = .zero
            for child in children {
                let metric = child.usage[keyPath: key]
                guard let value = metric.value else { return .unavailable(metric.availability) }
                total += value
            }
            return .available(total)
        }
        usage = ResourceUsage(cpu: sum(\.cpu).map { min($0, 100) }, memory: sum(\.memory),
                              readRate: sum(\.readRate), writeRate: sum(\.writeRate), power: sum(\.power))
    }
}

enum TableRow {
    case section(ProcessTier, Int)
    case process(ProcessSample, child: Bool)
    case group(ProcessGroup)
    case history(HistoryItem)
    case startup(LaunchdStartupApp)
    case service(LaunchdJob)

    var id: RowID {
        switch self {
        case .section(let tier, _): .section(tier)
        case .process(let process, _): .process(process.id)
        case .group(let group): group.id
        case .history(let item): .history(item.key)
        case .startup(let app): .startup(app.id)
        case .service(let job): .service(job.id)
        }
    }

    enum Kind { case section, item, child }
    var kind: Kind {
        switch self {
        case .section: .section
        case .process(_, child: true): .child
        default: .item
        }
    }

    var expandable: Bool {
        switch self {
        case .section, .group: true
        default: false
        }
    }

    var process: ProcessSample? {
        if case .process(let item, _) = self { return item }
        return nil
    }

    var usage: ResourceUsage? {
        switch self {
        case .process(let item, _): item.usage
        case .group(let group): group.usage
        default: nil
        }
    }

    var path: String? {
        switch self {
        case .process(let item, _): item.metadata.path.value
        case .group(let group):
            if case .family = group.id, let first = group.children.first {
                first.metadata.bundle ?? first.metadata.path.value
            } else { nil }
        case .history(let item): item.path
        case .startup(let app): app.program
        case .service(let job): job.program
        case .section: nil
        }
    }

    @MainActor var name: String {
        switch self {
        case .section(let tier, _):
            switch tier {
            case .apps: tr("Applications", "应用")
            case .background: tr("Background Processes", "后台进程")
            case .system: tr("System Processes", "系统进程")
            }
        case .process(let item, let child):
            child || item.metadata.tier != .apps ? item.metadata.name : item.metadata.displayName
        case .group(let group): group.name
        case .history(let item): item.name
        case .startup(let app): app.name
        case .service(let job): job.label
        }
    }

    @MainActor var status: String {
        switch self {
        case .process(let item, _):
            switch item.status {
            case SSTOP: tr("Suspended", "已挂起")
            case SZOMB: tr("Zombie", "僵尸进程")
            case SSLEEP: tr("Sleeping", "睡眠中")
            case SRUN: tr("Running", "运行中")
            default: tr("State", "状态") + " \(item.status)"
            }
        case .group(let group):
            if case .user = group.id { group.sessions ?? tr("Current user", "当前用户") } else { "" }
        case .startup(let app):
            if let enabled = app.enabled.value { enabled ? tr("Enabled", "已启用") : tr("Disabled", "已禁用") } else { "—" }
        case .service(let job):
            switch job.state {
            case .running: tr("Running", "运行中")
            case .stopped: tr("Stopped", "已停止")
            case .notLoaded: tr("Not loaded", "未载入")
            case .unknown: tr("Unknown", "未知")
            case .exited(let reason):
                switch reason {
                case .code(let code): tr("Exit", "退出码") + " \(code)"
                case .signal(let signal): tr("Signal", "信号") + " \(signal)"
                case .reported(let text): text
                }
            }
        default: ""
        }
    }

    @MainActor var source: String? {
        let value: LaunchdSource?
        switch self {
        case .startup(let app): value = app.source
        case .service(let job): value = job.source
        default: return nil
        }
        return switch value {
        case .userAgent: tr("User agent", "用户代理")
        case .globalAgent: tr("Global agent", "全局代理")
        case .globalDaemon: tr("Global daemon", "全局守护进程")
        case .appleAgent: tr("System agent", "系统代理")
        case .appleDaemon: tr("System daemon", "系统守护进程")
        case nil: nil
        }
    }

    @MainActor func text(_ column: Column) -> String? {
        switch column {
        case .name: return name
        case .status: return status
        case .user:
            let account = process?.metadata.account
            return Preferences.shared[.fullNames] == 1 ? account?.fullName : account?.name
        case .path: return path
        case .architecture: return process?.metadata.architecture
        case .source: return source
        case .domain: if case .service(let job) = self { return job.domain.specifier }
        case .publisher: if case .startup(let app) = self { return app.publisher }
        default: break
        }
        return nil
    }

    func number(_ column: Column) -> Double? {
        switch column {
        case .pid:
            if case .service(let job) = self { return job.pid.value.map(Double.init) }
            return process.map { Double($0.id.pid) }
        case .parent: return process.map { Double($0.parent) }
        case .cpu: return usage?.cpu.value
        case .memory: return usage?.memory.value.map(Double.init)
        case .disk:
            if case .history(let item) = self { return item.diskBytes.value.map(Double.init) }
            return usage?.diskRate.value
        case .threads: return process?.threads.value.map(Double.init)
        case .files: return process?.files.value.map(Double.init)
        case .nice: return process.map { Double($0.nice) }
        case .power: return usage?.power.value
        case .cpuTime:
            if case .history(let item) = self { return item.cpuSeconds.value }
            return process?.cpuTime.value
        case .read:
            if case .history(let item) = self { return item.readBytes.value.map(Double.init) }
            return usage?.readRate.value
        case .write:
            if case .history(let item) = self { return item.writeBytes.value.map(Double.init) }
            return usage?.writeRate.value
        default: break
        }
        return nil
    }
}

private struct RowSearch {
    private let query: String
    private let digits: Bool
    private enum ASCIIField { case compare, noMatch, localized }
    private let asciiField: ASCIIField

    init(_ query: String) {
        self.query = query
        digits = query.utf8.allSatisfy { (48...57).contains($0) }
        let language = query.isEmpty ? nil : Locale.current.language.languageCode?.identifier
        if language != "en" && language != "zh" {
            asciiField = .localized
        } else if Self.printableASCII(query) {
            asciiField = .compare
        } else if query.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            // A CJK ideograph cannot match a field containing only ASCII.
            asciiField = .noMatch
        } else {
            asciiField = .localized
        }
    }

    private static func printableASCII(_ text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { bytes in
            bytes.allSatisfy { (32...126).contains($0) }
        } == true
    }

    private func contains(_ text: String) -> Bool {
        // Keep Foundation's localized matching for diacritics, embedded NULs and other locales.
        if asciiField != .localized && Self.printableASCII(text) {
            guard asciiField == .compare else { return false }
            return text.withCString { haystack in query.withCString { strcasestr(haystack, $0) != nil } }
        }
        return text.localizedStandardContains(query)
    }

    private func matchesPID(_ pid: pid_t) -> Bool {
        digits && contains(String(pid))
    }

    @MainActor func matches(_ row: TableRow) -> Bool {
        if contains(row.name) || row.path.map(contains) == true { return true }
        switch row {
        case .process(let item, _):
            let account = item.metadata.account
            return matchesPID(item.id.pid) || contains(account.name) || contains(account.fullName)
        case .service(let job): return job.pid.value.map(matchesPID) == true || job.domain.specifier.contains(query)
        case .startup(let app): return contains(app.label)
        default: return false
        }
    }
}

extension HistoryItem {
    var diskBytes: Metric<UInt64> {
        readBytes.flatMap { read in
            writeBytes.flatMap { written in
                let (total, overflow) = read.addingReportingOverflow(written)
                return overflow ? .unavailable(.collectionFailed) : .available(total)
            }
        }
    }
}

@MainActor struct TableProjection {
    var column: Column = .name
    var ascending = true
    private struct Outline {
        var groupsOpen = false
        var exceptions = Set<RowID>()
    }
    private var outline = Outline()
    private var beforeSearch: Outline?
    private(set) var matchedCount = 0
    private(set) var totalCount = 0
    var query = "" {
        didSet {
            // Expose matching children without losing the user's normal outline.
            if !query.isEmpty && oldValue.isEmpty {
                beforeSearch = outline
                expandAll(true)
            } else if query.isEmpty, let beforeSearch {
                outline = beforeSearch
                self.beforeSearch = nil
            }
        }
    }

    func expanded(_ id: RowID) -> Bool {
        if case .section = id { return !outline.exceptions.contains(id) }
        return outline.groupsOpen != outline.exceptions.contains(id)
    }

    mutating func toggle(_ id: RowID) {
        if !outline.exceptions.insert(id).inserted { outline.exceptions.remove(id) }
    }

    mutating func expandAll(_ expand: Bool) {
        outline = Outline(groupsOpen: expand)
    }

    // Derive each sort key once and move indexes, not full process samples,
    // through the sort. Missing measurements stay last in both directions.
    private struct SortKey {
        let name: String
        let pid: pid_t
        let number: Double?
        let text: String?
    }

    private func ordered(_ items: [TableRow]) -> [TableRow] {
        guard items.count > 1 else { return items }
        let column = column, ascending = ascending
        let keys = items.map { row in
            let process = row.process
            // A single-helper app displays the bundle name, not the helper executable.
            let name: String
            if let metadata = process?.metadata, metadata.name == row.name { name = metadata.sortName }
            else { name = row.name.lowercased() }
            return SortKey(name: name, pid: process?.id.pid ?? 0,
                           number: column.numeric ? row.number(column) : nil,
                           text: column.numeric || column == .name ? nil : row.text(column))
        }
        // Capture only immutable keys and options to avoid a main-actor check per comparison.
        let order = keys.indices.sorted { @Sendable i, j in
            func less<T: Comparable>(_ a: T?, _ b: T?) -> Bool? {
                if a == b { return nil }
                guard let a else { return false }
                guard let b else { return true }
                return ascending ? a < b : a > b
            }
            let lhs = keys[i], rhs = keys[j]
            if column.numeric {
                if let answer = less(lhs.number, rhs.number) { return answer }
            } else if column != .name, let answer = less(lhs.text, rhs.text) { return answer }
            if lhs.name != rhs.name { return column == .name && !ascending ? lhs.name > rhs.name : lhs.name < rhs.name }
            return lhs.pid < rhs.pid
        }
        return order.map { items[$0] }
    }

    mutating func rows(_ items: [TableRow]) -> [TableRow] {
        totalCount = items.count
        let search = RowSearch(query)
        let result = ordered(query.isEmpty ? items : items.filter { search.matches($0) })
        matchedCount = result.count
        return result
    }

    mutating func processes(_ samples: [ProcessSample], page: Page, grouped: Bool, sessions: [String: [String]]) -> [TableRow] {
        let search = RowSearch(query)
        var visible = [TableRow]()
        func append(_ items: [TableRow]) {
            for row in ordered(items) {
                visible.append(row)
                if case .group(let group) = row, expanded(row.id) {
                    let children = group.children.map { TableRow.process($0, child: true) }
                    visible.append(contentsOf: ordered(children))
                }
            }
        }
        if page == .users {
            let accounts = Dictionary(grouping: samples, by: { $0.metadata.account.uid })
            totalCount = 0
            matchedCount = 0
            var users = [TableRow]()
            for (uid, items) in accounts {
                guard let user = items.first?.metadata.account else { continue }
                let session = sessions[user.name]?.joined(separator: ", ")
                guard session != nil || uid == geteuid() else { continue }
                totalCount += 1
                let matches = query.isEmpty ? items : items.filter { search.matches(.process($0, child: true)) }
                guard !matches.isEmpty else { continue }
                matchedCount += 1
                let name = Preferences.shared[.fullNames] == 1 ? user.fullName : user.name
                users.append(.group(ProcessGroup(id: .user(uid), name: name, children: matches, sessions: session)))
            }
            append(users)
        } else {
            let details = page == .details
            let filtered = query.isEmpty ? samples : samples.filter {
                search.matches(.process($0, child: details))
            }
            totalCount = samples.count
            matchedCount = filtered.count
            if !grouped {
                return ordered(filtered.map { .process($0, child: details) })
            }
            visible.reserveCapacity(filtered.count)
            let tiers = Dictionary(grouping: filtered, by: { $0.metadata.tier })
            for tier in ProcessTier.allCases {
                guard let items = tiers[tier] else { continue }
                visible.append(.section(tier, items.count))
                guard expanded(.section(tier)) else { continue }
                let families = Dictionary(grouping: items, by: { $0.metadata.groupKey })
                append(families.map { key, children in
                    if children.count == 1 { return .process(children[0], child: false) }
                    return .group(ProcessGroup(id: .family(tier, key), name: children[0].metadata.displayName, children: children))
                })
            }
        }
        return visible
    }
}
